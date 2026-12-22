// SPDX-License-Identifier: AGPL-3.0-only
// Low-latency hardware decoder: Annex-B access units -> VTDecompressionSession -> IOSurface 4:2:0 bi-planar frames.
// Threading: the VideoToolbox output handler must never flush or invalidate the session (deadlock).
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

package final class VideoDecoder {
    static let keyframeRequestInterval: Double = 0.2
    /// Keyframe requests without a delivered picture for this long, after video has played, mean the
    /// decoder isn't recovering on its own. An IDR round trip is about 0.5 s, but on a lossy link the
    /// replacement IDR can be lost several times over, and a freeze is cheaper than a reconnect.
    package static let stallTimeout: Double = 8

    private let sink: FrameSink
    private let onNeedKeyframe: () -> Void
    private let onFirstFrame: () -> Void
    private let onStall: () -> Void
    /// HostClock ticks for the keyframe rate limit and stall detection.
    private let clock: () -> UInt64

    // MARK: Decode-side state (decodeLock)
    private let decodeLock = NSLock()
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var hevc = false
    private var parameterSets: [UInt8: [UInt8]] = [:]
    private var parametersChanged = false
    private var dimensions = CMVideoDimensions(width: 0, height: 0)
    private var pixelFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    private var waitingForIDR = true
    private var frameIndex: Int64 = 0
    /// Transport loss seen but not yet attached to a queued frame (config-only or dropped unit): the next
    /// queued frame carries the discontinuity.
    private var lossDiscontinuityPending = false

    // MARK: Shared state (stateLock): touched by the output handler
    private let stateLock = NSLock()
    private var epoch: UInt64 = 0
    private var recoveryRequested = false
    /// Set with recoveryRequested when the error was kVTInvalidSessionErr: flushing is not enough, rebuild the session.
    private var sessionInvalidated = false
    private var pendingDiscontinuity = true
    private var sequence: UInt64 = 0
    private var lastKeyframeRequest: UInt64 = 0
    /// First keyframe request since the last delivered picture (0: none).
    private var unansweredKeyframeSince: UInt64 = 0
    /// One report per outage; the next delivered picture re-arms it.
    private var stallReported = false
    /// Reported but not yet handed to onStall, which runs outside the locks.
    private var stallPending = false
    /// Read the next delivered frame's colour tags (set per format change).
    private var colourPending = true
    private var colourTags = ColourTags.untagged
    /// Frames delivered; every 15th publishes decode time and source rate.
    private var decodedCount: UInt64 = 0
    private var decodeMs = PercentileWindow(capacity: 120)
    private var arrivals = PercentileWindow(capacity: 64)

    /// `onStall` is called once per stall, on the thread that requested the keyframe.
    package init(sink: FrameSink, onNeedKeyframe: @escaping () -> Void, onFirstFrame: @escaping () -> Void,
         onStall: @escaping () -> Void = {}, clock: @escaping () -> UInt64 = HostClock.now) {
        self.sink = sink
        self.onNeedKeyframe = onNeedKeyframe
        self.onFirstFrame = onFirstFrame
        self.onStall = onStall
        self.clock = clock
    }

    /// The last reference can drop inside an output callback (it holds a temporary strong ref), and waiting
    /// for frames there never returns. Finish the session on a GCD worker instead; late output finds self gone.
    deinit {
        guard let session else { return }
        nonisolated(unsafe) let finishing = session
        DispatchQueue.global(qos: .utility).async {
            VTDecompressionSessionWaitForAsynchronousFrames(finishing)
            VTDecompressionSessionInvalidate(finishing)
        }
    }

    // MARK: Public API

    /// Any thread; serialised internally. Returns as soon as the frame is queued in VideoToolbox.
    package func decode(_ unit: EncodedVideoUnit) {
        decodeLock.lock()
        let wantKeyframe = unit.data.withUnsafeBytes { decodeLocked(unit, bytes: $0) }
        decodeLock.unlock()
        if wantKeyframe { requestKeyframe() }
    }

    /// Completes a finite offline replay before its caller reads the decoded frames.
    package func drain() {
        decodeLock.withLock {
            if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) }
        }
    }

    // MARK: Decode path

    /// Returns true when the caller should call requestKeyframe() (outside the lock).
    /// `bytes` is `unit.data`, borrowed for this call only.
    private func decodeLocked(_ unit: EncodedVideoUnit, bytes: UnsafeRawBufferPointer, retryingLostSession: Bool = false) -> Bool {
        let unitIsHEVC = unit.codec != .h264
        if unitIsHEVC != hevc {
            hevc = unitIsHEVC
            parameterSets.removeAll()
            format = nil
            destroySessionLocked()
            beginRecoveryLocked()
        }

        let nals = VideoAnnexB.split(bytes, hevc: hevc)
        var payload: [VideoAnnexB.NAL] = []
        var hasVCL = false, hasIDR = false
        for nal in nals {
            let type = nal.type
            if VideoAnnexB.isParameterSet(type, hevc: hevc) {
                let parameterSet = Array(bytes[nal.range])
                if parameterSets[type] != parameterSet {
                    parameterSets[type] = parameterSet
                    parametersChanged = true
                }
            } else if VideoAnnexB.isDiscardable(type, hevc: hevc) {
                continue
            } else {
                payload.append(nal)
                if VideoAnnexB.isVCL(type, hevc: hevc) {
                    hasVCL = true
                    if VideoAnnexB.isIDR(type, hevc: hevc) { hasIDR = true }
                }
            }
        }

        var wantKeyframe = false

        // Transport loss is not a decoder reset: the console's recovery frames reference older pictures that
        // must survive, so keep decoding and only flag this unit's output frame as a discontinuity.
        if unit.framesLost > 0 || unit.recovered {
            lossDiscontinuityPending = true
        }

        stateLock.lock()
        let handlerError = recoveryRequested
        let sessionLost = sessionInvalidated
        recoveryRequested = false
        sessionInvalidated = false
        stateLock.unlock()
        if handlerError {
            if sessionLost {
                destroySessionLocked()
            } else if let session {
                VTDecompressionSessionWaitForAsynchronousFrames(session)  // flush
            }
            beginRecoveryLocked()
            // A unit that is itself an IDR already recovers; don't ask the console for another.
            if !hasIDR { wantKeyframe = requestKeyframeIfAllowed() }
        }

        if parametersChanged, rebuildFormatLocked() {
            parametersChanged = false
        }

        guard hasVCL else { return wantKeyframe }  // config-only unit

        guard format != nil else { return requestKeyframeIfAllowed() || wantKeyframe }
        if waitingForIDR {
            guard hasIDR else { return requestKeyframeIfAllowed() || wantKeyframe }
            waitingForIDR = false
        }
        if session == nil && !createSessionLocked() {
            waitingForIDR = true
            return requestKeyframeIfAllowed() || wantKeyframe
        }
        switch submitLocked(
            bytes: bytes, nals: payload, arrival: unit.arrivalHostTime,
            discontinuity: lossDiscontinuityPending)
        {
        case .queued:
            lossDiscontinuityPending = false
            return wantKeyframe
        case .failed:
            return requestKeyframeIfAllowed() || wantKeyframe
        case .sessionLost:
            // An IDR can start a new session at once instead of waiting a keyframe round trip; retry only once.
            guard hasIDR, !retryingLostSession else { return requestKeyframeIfAllowed() || wantKeyframe }
            return decodeLocked(unit, bytes: bytes, retryingLostSession: true) || wantKeyframe
        case .recoveryPending:
            // An error callback landed after the check above: redo this unit through the recovery path.
            return decodeLocked(unit, bytes: bytes, retryingLostSession: retryingLostSession) || wantKeyframe
        }
    }

    /// Flushes in-flight output (epoch bump), waits for IDR, flags the next delivered frame.
    private func beginRecoveryLocked() {
        waitingForIDR = true
        stateLock.lock()
        epoch &+= 1
        pendingDiscontinuity = true
        stateLock.unlock()
    }

    private func requestKeyframeIfAllowed() -> Bool {
        let now = clock()
        stateLock.lock(); defer { stateLock.unlock() }
        return claimKeyframeRequestStateLocked(now: now)
    }

    /// Rate limiter for onNeedKeyframe; caller holds stateLock and calls requestKeyframe() after unlocking.
    private func claimKeyframeRequestStateLocked(now: UInt64) -> Bool {
        if lastKeyframeRequest != 0 && HostClock.seconds(now &- lastKeyframeRequest) < Self.keyframeRequestInterval {
            return false
        }
        lastKeyframeRequest = now
        noteUnansweredKeyframeStateLocked(now: now)
        return true
    }

    /// Before the first picture the coordinator's first-frame timeout covers a decoder that never starts.
    private func noteUnansweredKeyframeStateLocked(now: UInt64) {
        guard sequence > 0 else { return }
        if unansweredKeyframeSince == 0 {
            unansweredKeyframeSince = now
        } else if !stallReported, HostClock.seconds(now &- unansweredKeyframeSince) >= Self.stallTimeout {
            stallReported = true
            stallPending = true
        }
    }

    /// Outside both locks.
    private func requestKeyframe() {
        onNeedKeyframe()
        let stalled = stateLock.withLock {
            defer { stallPending = false }
            return stallPending
        }
        if stalled { onStall() }
    }

    /// Returns false while the parameter-set collection is still incomplete.
    private func rebuildFormatLocked() -> Bool {
        let order = VideoAnnexB.parameterSetTypes(hevc: hevc)
        let sets = order.compactMap { parameterSets[$0] }
        guard sets.count == order.count else { return false }
        guard let newFormat = VideoAnnexB.makeFormatDescription(parameterSets: sets, hevc: hevc) else {
            return true  // unusable set: keep the old format, wait for the next config
        }
        if let format, CMFormatDescriptionEqual(format, otherFormatDescription: newFormat) { return true }

        let newDimensions = CMVideoFormatDescriptionGetDimensions(newFormat)
        let depth = VideoAnnexB.lumaBitDepth(sps: sets[hevc ? 1 : 0], hevc: hevc)
        let tenBit = depth.map { $0 > 8 } ?? false
        // CoreMedia parses video_full_range_flag from the SPS VUI into this extension (absent = video range).
        let fullRange = (CMFormatDescriptionGetExtension(newFormat, extensionKey: kCMFormatDescriptionExtension_FullRangeVideo) as? Bool) ?? false
        let newPixelFormat =
            switch (tenBit, fullRange) {
            case (false, false): kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            case (false, true): kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            case (true, false): kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            case (true, true): kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
            }
        let resized = format != nil
            && (newDimensions.width != dimensions.width || newDimensions.height != dimensions.height)

        // Drain the old session before replacing it; never reuse it across a parameter-set change.
        destroySessionLocked()
        format = newFormat
        dimensions = newDimensions
        pixelFormat = newPixelFormat
        beginRecoveryLocked()
        stateLock.lock(); colourPending = true; stateLock.unlock()
        if resized { sink.reset() }
        return true
    }

    private func createSessionLocked() -> Bool {
        guard let format else { return false }
        let decoderSpecification: [CFString: Any] = [
            kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true
        ]
        let imageAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferWidthKey: Int(dimensions.width),
            kCVPixelBufferHeightKey: Int(dimensions.height),
        ]
        var newSession: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault, formatDescription: format,
            decoderSpecification: decoderSpecification as CFDictionary,
            imageBufferAttributes: imageAttributes as CFDictionary,
            outputCallback: nil, decompressionSessionOut: &newSession)
        guard status == noErr, let newSession else { return false }
        VTSessionSetProperty(newSession, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = newSession
        return true
    }

    private func destroySessionLocked() {
        guard let session else { return }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        VTDecompressionSessionInvalidate(session)
        self.session = nil
    }

    private enum SubmitResult { case queued, failed, sessionLost, recoveryPending }

    private func submitLocked(
        bytes: UnsafeRawBufferPointer, nals: [VideoAnnexB.NAL], arrival: UInt64,
        discontinuity: Bool
    ) -> SubmitResult {
        guard let session, let format else { return .failed }
        let total = nals.reduce(0) { $0 + 4 + $1.range.count }
        var block: CMBlockBuffer?
        guard
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: total, blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil, offsetToData: 0, dataLength: total, flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &block) == noErr, let block
        else { return .failed }
        var dataPointer: UnsafeMutablePointer<Int8>?
        guard
            CMBlockBufferGetDataPointer(
                block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil,
                dataPointerOut: &dataPointer) == noErr, let dataPointer
        else { return .failed }
        let sampleBytes = UnsafeMutableRawBufferPointer(start: dataPointer, count: total)
        var offset = 0
        for nal in nals {
            sampleBytes.storeBytes(of: UInt32(nal.range.count).bigEndian, toByteOffset: offset, as: UInt32.self)
            let nalBytes = UnsafeRawBufferPointer(rebasing: bytes[nal.range])
            UnsafeMutableRawBufferPointer(rebasing: sampleBytes[(offset + 4)...]).copyMemory(from: nalBytes)
            offset += 4 + nal.range.count
        }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: frameIndex, timescale: 1000),
            decodeTimeStamp: .invalid)
        frameIndex += 1
        var size = total
        var sample: CMSampleBuffer?
        guard
            CMSampleBufferCreateReady(
                allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
            let sample
        else { return .failed }

        let ticket = FrameTicket(arrival: arrival, submitted: HostClock.now(), discontinuity: discontinuity)
        // Read the epoch and the error flag in one critical section, so a frame predicted from a reference
        // that just failed is never tagged with the post-error epoch.
        stateLock.lock()
        if recoveryRequested { stateLock.unlock(); return .recoveryPending }
        ticket.epoch = epoch
        stateLock.unlock()

        var infoFlags = VTDecodeInfoFlags()
        // No _EnableTemporalProcessing: frames are emitted in decode order, never held for reordering.
        let status = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression],  // not ._1xRealTimePlayback: it permits a slower low-power decode mode
            infoFlagsOut: &infoFlags
        ) { [weak self] status, flags, imageBuffer, _, _ in
            self?.handleOutput(ticket: ticket, status: status, flags: flags, imageBuffer: imageBuffer)
        }
        guard status == noErr else {
            stateLock.lock(); ticket.done = true; stateLock.unlock()
            if status == kVTInvalidSessionErr {
                // System invalidated the session (sleep, GPU reset).
                VTDecompressionSessionInvalidate(session)
                self.session = nil
                beginRecoveryLocked()
                return .sessionLost
            }
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            beginRecoveryLocked()
            return .failed
        }
        return .queued
    }

    // MARK: Output (VideoToolbox thread)

    private func handleOutput(ticket: FrameTicket, status: OSStatus, flags: VTDecodeInfoFlags, imageBuffer: CVImageBuffer?) {
        let now = HostClock.now()
        stateLock.lock()
        if ticket.done { stateLock.unlock(); return }
        ticket.done = true

        if status != noErr {
            // Discard everything still in flight from this epoch; decode() flushes and waits for an IDR.
            var wantKeyframe = false
            if ticket.epoch == epoch {
                epoch &+= 1
                recoveryRequested = true
                if status == kVTInvalidSessionErr { sessionInvalidated = true }
                pendingDiscontinuity = true
                wantKeyframe = claimKeyframeRequestStateLocked(now: clock())
            }
            stateLock.unlock()
            if wantKeyframe { requestKeyframe() }
            return
        }
        guard let pixelBuffer = imageBuffer, !flags.contains(.frameDropped), ticket.epoch == epoch else {
            // A loss-flagged frame that produced no image: the next delivered frame takes the flag.
            if ticket.discontinuity && ticket.epoch == epoch { pendingDiscontinuity = true }
            stateLock.unlock()
            return
        }

        let discontinuity = pendingDiscontinuity || ticket.discontinuity
        pendingDiscontinuity = false
        unansweredKeyframeSince = 0
        stallReported = false
        let seq = sequence
        sequence += 1
        decodedCount += 1
        if colourPending {
            colourTags = ColourTags.read(pixelBuffer)
            colourPending = false
        }
        let tags = colourTags
        decodeMs.add(HostClock.milliseconds(from: ticket.submitted, to: now))
        arrivals.add(HostClock.seconds(ticket.arrival))
        var publish: (decodeMs: Double, sourceFPS: Double)?
        if decodedCount % 15 == 0 {
            publish = (decodeMs.percentile(0.5), arrivals.rate())
        }
        stateLock.unlock()

        if let publish {
            Telemetry.shared.update {
                $0.decodeMsP50 = publish.decodeMs; $0.sourceFPS = publish.sourceFPS
            }
        }
        Diagnostics.shared.mark(.arrival, sequence: seq, at: ticket.arrival)
        Diagnostics.shared.mark(.decoded, sequence: seq, at: now)
        sink.submit(
            DecodedFrame(
                pixelBuffer: pixelBuffer, sequence: seq, arrivalHostTime: ticket.arrival,
                decodedHostTime: now, discontinuity: discontinuity, colourTags: tags))
        if seq == 0 { onFirstFrame() }
    }

    // MARK: Helpers

    private final class FrameTicket {
        let arrival: UInt64
        let submitted: UInt64
        /// Transport loss before this unit: flag its output frame (not whichever frame is delivered next).
        let discontinuity: Bool
        var epoch: UInt64 = 0
        var done = false  // guarded by stateLock
        init(arrival: UInt64, submitted: UInt64, discontinuity: Bool) {
            self.arrival = arrival; self.submitted = submitted; self.discontinuity = discontinuity
        }
    }
}
