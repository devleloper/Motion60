// SPDX-License-Identifier: AGPL-3.0-only
// "Apple ML interpolation": VideoToolbox low-latency frame interpolation (one mid frame per pair).
import CoreMedia
import CoreVideo
import Foundation
import RemotePlay
import VideoToolbox

/// VTFrameProcessor + VTLowLatencyFrameInterpolation. One request in flight at a
/// time; a request while busy fails immediately (the pacer shows the real frame instead).
package final class AppleLLFIInterpolator: FrameInterpolating, @unchecked Sendable {
    package var kind: InterpolatorKind { .appleML }
    package var isBusy: Bool { lock.withLock { session?.busy == true } }

    package static var isSupported: Bool { VTLowLatencyFrameInterpolationConfiguration.isSupported }

    private final class Session {
        let processor: VTFrameProcessor
        let pool: CVPixelBufferPool
        var busy = false
        var ptsCounter: Int64 = 0

        private let setupQueue: DispatchQueue

        init(processor: VTFrameProcessor, pool: CVPixelBufferPool, setupQueue: DispatchQueue) {
            self.processor = processor
            self.pool = pool
            self.setupQueue = setupQueue
        }

        deinit {
            // The last reference can go away on VideoToolbox's own callback queue.
            setupQueue.async { [processor] in processor.endSession() }
        }

        func makeParameters(previous: CVPixelBuffer, current: CVPixelBuffer)
            -> (VTLowLatencyFrameInterpolationParameters, CVPixelBuffer)?
        {
            var mid: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &mid)
            guard let mid else { return nil }
            CVBufferPropagateAttachments(current, mid)
            ptsCounter += 2
            let t = ptsCounter
            guard let src = VTFrameProcessorFrame(buffer: current, presentationTimeStamp: CMTime(value: t, timescale: 60)),
                let prev = VTFrameProcessorFrame(buffer: previous, presentationTimeStamp: CMTime(value: t - 2, timescale: 60)),
                let dst = VTFrameProcessorFrame(buffer: mid, presentationTimeStamp: CMTime(value: t - 1, timescale: 60))
            else { return nil }
            guard
                let params = VTLowLatencyFrameInterpolationParameters(
                    sourceFrame: src, previousFrame: prev, interpolationPhase: [0.5], destinationFrames: [dst])
            else { return nil }
            return (params, mid)
        }

        func warmUp(with source: CVPixelBuffer, count: Int) {
            for _ in 0..<count {
                guard let (params, _) = makeParameters(previous: source, current: source) else { return }
                let done = DispatchSemaphore(value: 0)
                processor.process(parameters: params) { _, _ in done.signal() }
                if done.wait(timeout: .now() + 5) == .timedOut { return }
            }
        }
    }

    private let lock = NSLock()
    private let setupQueue = DispatchQueue(label: "framelift.vt-interp.setup", qos: .userInitiated)
    private var session: Session?
    private var configuredSize: (Int, Int)?
    private var preparingSize: (Int, Int)?
    private var rejectedSize: (Int, Int)?
    private var retryAfter: Double = 0
    private let keepWarm: Bool
    private var warmSession: Session?
    /// Host time (s) of the last real request and the smoothed spacing between requests.
    private var lastRequest: Double = 0
    private var requestInterval: Double = 0
    /// Last warm request's duration (s): it is skipped when it would still run at the next real one.
    private var warmDuration: Double = 0.012
    private var generation = 0

    package init(keepWarm: Bool = true) {
        self.keepWarm = keepWarm
    }

    package func isReady(for buffer: CVPixelBuffer) -> Bool {
        lock.withLock { session != nil && isReadyLocked(buffer) }
    }

    package func failed(width: Int, height: Int) -> Bool {
        lock.withLock {
            guard let rejectedSize else { return false }
            return rejectedSize == (width, height)
        }
    }

    package func prepare(width: Int, height: Int) {
        lock.lock()
        if let s = configuredSize, s == (width, height) {
            if preparingSize != nil { generation += 1; preparingSize = nil }
            lock.unlock()
            return
        }
        if let rejectedSize, rejectedSize == (width, height), HostClock.seconds(HostClock.now()) < retryAfter {
            lock.unlock()
            return
        }
        if let s = preparingSize, s == (width, height) { lock.unlock(); return }
        rejectedSize = nil
        preparingSize = (width, height)
        generation += 1
        let gen = generation
        lock.unlock()
        setupQueue.async { [weak self] in self?.configure(width: width, height: height, generation: gen) }
    }

    private func configure(width: Int, height: Int, generation gen: Int) {
        // A failed configuration must not leave this size in "preparing" forever.
        defer {
            lock.withLock {
                if gen == generation, preparingSize != nil {
                    preparingSize = nil
                    rejectedSize = (width, height)
                    retryAfter = HostClock.seconds(HostClock.now()) + 8
                }
            }
        }
        guard Self.isSupported,
            let config = VTLowLatencyFrameInterpolationConfiguration(
                frameWidth: width, frameHeight: height, numberOfInterpolatedFrames: 1)
        else {
            NSLog("[render] VT LLFI unsupported for %dx%d", width, height)
            return
        }
        guard let primary = makeSession(config, bufferCount: 6) else { return }
        var warm: Session?
        if let source = Self.blankSource(config, width: width, height: height) {
            primary.warmUp(with: source, count: 2)
            if keepWarm, let secondary = makeSession(config, bufferCount: 2) {
                secondary.warmUp(with: source, count: 1)
                warm = secondary
            }
        }

        lock.withLock {
            guard gen == generation else { return }
            session = primary
            warmSession = warm
            configuredSize = (width, height)
            preparingSize = nil
        }
    }

    private func makeSession(_ config: VTLowLatencyFrameInterpolationConfiguration, bufferCount: Int) -> Session? {
        let processor = VTFrameProcessor()
        do {
            try processor.startSession(configuration: config)
        } catch {
            NSLog("[render] VT LLFI startSession failed: %@", "\(error)")
            return nil
        }
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(
            nil, [kCVPixelBufferPoolMinimumBufferCountKey as String: bufferCount] as CFDictionary,
            config.destinationPixelBufferAttributes as CFDictionary, &pool)
        guard let pool else {
            processor.endSession()
            return nil
        }
        return Session(processor: processor, pool: pool, setupQueue: setupQueue)
    }

    private static func blankSource(_ config: VTLowLatencyFrameInterpolationConfiguration, width: Int, height: Int) -> CVPixelBuffer? {
        var attrs = config.sourcePixelBufferAttributes
        attrs[kCVPixelBufferWidthKey as String] = width
        attrs[kCVPixelBufferHeightKey as String] = height
        attrs[kCVPixelBufferPixelFormatTypeKey as String] = PixelFormats.videoRange420
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, PixelFormats.videoRange420, attrs as CFDictionary, &buffer)
        return buffer
    }

    /// Throw-away request on the last pair on the warm session, right after a real one finishes;
    /// skipped when it would still be running when the next real request is due.
    private func warm(previous: CVPixelBuffer, current: CVPixelBuffer, after primary: Session) {
        let now = HostClock.seconds(HostClock.now())
        lock.lock()
        let nextDue = lastRequest + requestInterval
        guard session === primary, !primary.busy, requestInterval > 0, now + warmDuration + 0.002 < nextDue,
            let warmSession, !warmSession.busy,
            let (params, _) = warmSession.makeParameters(previous: previous, current: current)
        else {
            lock.unlock()
            return
        }
        warmSession.busy = true
        lock.unlock()
        // The request holds its session, so Session.deinit (endSession) never runs mid-request.
        warmSession.processor.process(parameters: params) { [weak self, warmSession] _, _ in
            guard let self else { return }
            let took = HostClock.seconds(HostClock.now()) - now
            self.lock.withLock {
                warmSession.busy = false
                self.warmDuration += (min(took, 0.03) - self.warmDuration) * 0.2
            }
        }
    }

    package func interpolate(previous: CVPixelBuffer, current: CVPixelBuffer, completion: @escaping (InterpolationResult) -> Void) {
        let start = HostClock.now()
        lock.lock()
        guard let session, !session.busy, isReadyLocked(current), isReadyLocked(previous) else {
            let failure: InterpolationFailure = session?.busy == true ? .busy : .notReady
            lock.unlock()
            completion(.failed(failure))
            return
        }
        guard let (params, mid) = session.makeParameters(previous: previous, current: current) else {
            lock.unlock()
            completion(.failed(.noResources))
            return
        }
        session.busy = true
        let requestTime = HostClock.seconds(start)
        if lastRequest > 0 {
            let interval = requestTime - lastRequest
            if interval > 0.005 && interval < 0.1 {
                requestInterval = requestInterval == 0 ? interval : requestInterval + (interval - requestInterval) * 0.1
            }
        }
        lastRequest = requestTime
        lock.unlock()
        // The request holds its session, so Session.deinit (endSession) never runs mid-request.
        session.processor.process(parameters: params) { [weak self, session] _, error in
            self?.lock.withLock { session.busy = false }
            let ms = HostClock.milliseconds(from: start, to: HostClock.now())
            if let error {
                completion(.failed(.error("\(error)"), wallMs: ms))
            } else {
                completion(InterpolationResult(frame: mid, wallMs: ms))
                self?.warm(previous: previous, current: current, after: session)
            }
        }
    }

    /// Only 8-bit video range: VideoToolbox's interpolator refuses full range and 10 bits.
    package func accepts(_ buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferGetPixelFormatType(buffer) == PixelFormats.videoRange420
    }

    private func isReadyLocked(_ buffer: CVPixelBuffer) -> Bool {
        guard accepts(buffer), let s = configuredSize else { return false }
        return s.0 == CVPixelBufferGetWidth(buffer) && s.1 == CVPixelBufferGetHeight(buffer)
    }

    package func reset() {
        lock.withLock {
            session?.ptsCounter = 0
            warmSession?.ptsCounter = 0
        }
    }
}
