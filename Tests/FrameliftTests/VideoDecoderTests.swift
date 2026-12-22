// SPDX-License-Identifier: AGPL-3.0-only
import CoreMedia
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import Benchmarks
@testable import RemotePlay

@Suite(.enabled(if: TestStream.hardwareCodecsAvailable, "Needs the hardware video encoder and decoder"))
struct VideoDecoderTests {
    @Test func decodesAStreamInOrderAndFlagsOnlyTheFirstFrame() throws {
        let units = try TestStream.encode(.h264, frames: 8)
        let sink = CollectingSink()
        let keyframes = Counter(), firstFrames = Counter()
        let decoder = VideoDecoder(sink: sink, onNeedKeyframe: keyframes.increment, onFirstFrame: firstFrames.increment)

        for data in units { decoder.decode(TestStream.unit(data, .h264)) }
        decoder.drain()

        #expect(sink.frames.map(\.sequence) == Array(0..<8))
        #expect(sink.frames.map(\.discontinuity) == [true] + Array(repeating: false, count: 7))
        #expect(keyframes.value == 0)
        #expect(firstFrames.value == 1)
    }

    @Test func picturesBeforeTheFirstIDRAreSkippedWithOneRateLimitedKeyframeRequest() throws {
        let units = try TestStream.encode(.h264, frames: 6)
        let sink = CollectingSink()
        let keyframes = Counter()
        let decoder = VideoDecoder(sink: sink, onNeedKeyframe: keyframes.increment, onFirstFrame: {})

        for data in units[1...] { decoder.decode(TestStream.unit(data, .h264)) }
        decoder.drain()
        #expect(sink.frames.isEmpty)
        #expect(keyframes.value == 1)

        for data in units { decoder.decode(TestStream.unit(data, .h264)) }
        decoder.drain()
        #expect(sink.frames.count == units.count)
        #expect(sink.frames.first?.discontinuity == true)
    }

    @Test func transportLossKeepsDecodingAndFlagsTheFrameThatFollowsIt() throws {
        let units = try TestStream.encode(.h264, frames: 5)
        let sink = CollectingSink()
        let keyframes = Counter()
        let decoder = VideoDecoder(sink: sink, onNeedKeyframe: keyframes.increment, onFirstFrame: {})

        for (index, data) in units.enumerated() {
            decoder.decode(TestStream.unit(data, .h264, framesLost: index == 3 ? 1 : 0))
        }
        decoder.drain()

        #expect(sink.frames.map(\.discontinuity) == [true, false, false, true, false])
        #expect(keyframes.value == 0)
    }

    @Test func codecSwitchWaitsForAnIDRInTheNewCodec() throws {
        let h264 = try TestStream.encode(.h264, frames: 2)
        let hevc = try TestStream.encode(.hevc, frames: 3)
        let sink = CollectingSink()
        let keyframes = Counter()
        let decoder = VideoDecoder(sink: sink, onNeedKeyframe: keyframes.increment, onFirstFrame: {})

        for data in h264 { decoder.decode(TestStream.unit(data, .h264)) }
        decoder.decode(TestStream.unit(hevc[1], .hevc))
        decoder.drain()
        #expect(sink.frames.count == 2)
        #expect(keyframes.value == 1)

        for data in hevc { decoder.decode(TestStream.unit(data, .hevc)) }
        decoder.drain()
        #expect(sink.frames.count == 5)
        #expect(sink.frames.map(\.discontinuity) == [true, false, true, false, false])
    }

    @Test func keyframeRequestsWithoutAPictureAfterPlaybackReportOneStallPerOutage() throws {
        let h264 = try TestStream.encode(.h264, frames: 2)
        let hevc = try TestStream.encode(.hevc, frames: 2)
        let clock = TestClock()
        let stalls = Counter()
        let decoder = VideoDecoder(sink: CollectingSink(), onNeedKeyframe: {}, onFirstFrame: {}, onStall: stalls.increment, clock: clock.now)

        // Units every 0.5 s: the first asks for a keyframe, the last is the one that reaches the stall timeout.
        let unitsToStall = Int(VideoDecoder.stallTimeout / 0.5) + 1

        for data in h264 { decoder.decode(TestStream.unit(data, .h264)) }
        decoder.drain()
        // A picture of the other codec without its parameter sets: every unit asks for a keyframe, nothing decodes.
        for _ in 0..<unitsToStall + 4 {
            clock.advance(seconds: 0.5)
            decoder.decode(TestStream.unit(hevc[1], .hevc))
        }
        #expect(stalls.value == 1)

        for data in hevc { decoder.decode(TestStream.unit(data, .hevc)) }
        decoder.drain()
        for _ in 0..<unitsToStall - 1 {
            clock.advance(seconds: 0.5)
            decoder.decode(TestStream.unit(h264[1], .h264))
        }
        #expect(stalls.value == 1)
        clock.advance(seconds: 0.5)
        decoder.decode(TestStream.unit(h264[1], .h264))
        #expect(stalls.value == 2)
    }

    /// On a lossy link the replacement IDR can take seconds; the picture freezes, but the session stays.
    @Test func keyframeRequestsUnansweredForFiveSecondsAreNotAStall() throws {
        let h264 = try TestStream.encode(.h264, frames: 2)
        let hevc = try TestStream.encode(.hevc, frames: 2)
        let clock = TestClock()
        let stalls = Counter()
        let decoder = VideoDecoder(sink: CollectingSink(), onNeedKeyframe: {}, onFirstFrame: {}, onStall: stalls.increment, clock: clock.now)

        for data in h264 { decoder.decode(TestStream.unit(data, .h264)) }
        decoder.drain()
        for _ in 0..<11 {
            clock.advance(seconds: 0.5)
            decoder.decode(TestStream.unit(hevc[1], .hevc))
        }
        #expect(stalls.value == 0)
    }

    @Test func waitingForTheFirstPictureIsNotAStall() throws {
        let hevc = try TestStream.encode(.hevc, frames: 2)
        let clock = TestClock()
        let stalls = Counter()
        let decoder = VideoDecoder(sink: CollectingSink(), onNeedKeyframe: {}, onFirstFrame: {}, onStall: stalls.increment, clock: clock.now)

        for _ in 0..<20 {
            clock.advance(seconds: 0.5)
            decoder.decode(TestStream.unit(hevc[1], .hevc))
        }
        #expect(stalls.value == 0)
    }

    /// The decoder's last owner can go away while a frame is still decoding; the output callback then
    /// releases the last reference on VideoToolbox's own thread.
    @Test func releasingTheDecoderFromItsOutputCallbackDoesNotHang() throws {
        let units = try TestStream.encode(.h264, frames: 1)
        let submitting = DispatchSemaphore(value: 0), referenceDropped = DispatchSemaphore(value: 0)
        let decoderGone = DispatchSemaphore(value: 0)
        let sink = CollectingSink(hold: (submitting, referenceDropped))
        var decoder: VideoDecoder? = VideoDecoder(
            sink: sink, onNeedKeyframe: {},
            onFirstFrame: { [probe = DeinitProbe(decoderGone)] in _ = probe })

        decoder?.decode(TestStream.unit(units[0], .h264))
        #expect(submitting.wait(timeout: .now() + 5) == .success)
        decoder = nil
        referenceDropped.signal()

        #expect(decoderGone.wait(timeout: .now() + 5) == .success)
    }
}

struct VideoAnnexBTests {
    @Test func splitHandlesThreeAndFourByteStartCodesAndTrailingZeros() {
        let stream: [UInt8] = [0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 0, 1, 0x65, 4, 5, 0, 0]
        let nals = stream.withUnsafeBytes { VideoAnnexB.split($0, hevc: false) }
        #expect(nals.map(\.type) == [7, 8, 5])
        #expect(nals.map(\.range) == [4..<7, 10..<12, 17..<20])
    }

    @Test(.enabled(if: TestStream.hardwareCodecsAvailable)) func randomAndMutatedStreamsNeverTrap() throws {
        var random = SplitMix64(state: 0x6d6f74696f6e)
        let real = try TestStream.encode(.hevc, frames: 2) + TestStream.encode(.h264, frames: 2)
        for round in 0..<4000 {
            var bytes: [UInt8]
            if round % 2 == 0 {
                bytes = (0..<Int(random.next() % 512)).map { _ in UInt8(truncatingIfNeeded: random.next() % 4 == 0 ? 0 : random.next()) }
            } else {
                bytes = [UInt8](real[round % real.count].prefix(4096))
                for _ in 0..<8 where !bytes.isEmpty {
                    bytes[Int(random.next() % UInt64(bytes.count))] = UInt8(truncatingIfNeeded: random.next())
                }
                bytes.removeLast(Int(random.next() % UInt64(bytes.count + 1)))
            }
            for hevc in [false, true] {
                for nal in bytes.withUnsafeBytes({ VideoAnnexB.split($0, hevc: hevc) }) {
                    #expect(nal.range.lowerBound >= 0 && nal.range.upperBound <= bytes.count)
                    _ = VideoAnnexB.lumaBitDepth(sps: Array(bytes[nal.range]), hevc: hevc)
                }
            }
        }
    }

    @Test(.enabled(if: TestStream.hardwareCodecsAvailable), arguments: [(VideoCodecKind.h264, false, 8), (.hevc, false, 8), (.hevc, true, 10)])
    func lumaBitDepthMatchesTheEncoder(codec: VideoCodecKind, tenBit: Bool, depth: Int) throws {
        let hevc = codec == .hevc
        let idr = try #require(TestStream.encode(codec, frames: 1, tenBit: tenBit).first)
        let bytes = [UInt8](idr)
        let nals = bytes.withUnsafeBytes { VideoAnnexB.split($0, hevc: hevc) }
        let sps = try #require(nals.first { $0.type == (hevc ? 33 : 7) })
        #expect(VideoAnnexB.lumaBitDepth(sps: Array(bytes[sps.range]), hevc: hevc) == depth)
    }
}

/// Small hardware-encoded streams shaped like the PS5's: Annex-B, parameter sets before the IDR, no reordering.
enum TestStream {
    struct EncoderError: Error { var status: OSStatus }

    /// Virtual machines, such as CI runners, may have no hardware video codecs.
    static let hardwareCodecsAvailable =
        VTIsHardwareDecodeSupported(kCMVideoCodecType_H264) && VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)

    static func unit(_ data: Data, _ codec: VideoCodecKind, framesLost: Int32 = 0) -> EncodedVideoUnit {
        EncodedVideoUnit(data: data, codec: codec, framesLost: framesLost, recovered: false, arrivalHostTime: HostClock.now())
    }

    static func encode(_ codec: VideoCodecKind, frames: Int, tenBit: Bool = false) throws -> [Data] {
        let width = 640, height = 360
        var created: VTCompressionSession?
        let specification = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height),
            codecType: codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
            encoderSpecification: specification, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let session = created else { throw EncoderError(status: status) }
        defer { VTCompressionSessionInvalidate(session) }
        let profile = switch (codec, tenBit) {
        case (.h264, _): kVTProfileLevel_H264_High_AutoLevel
        case (.hevc, false): kVTProfileLevel_HEVC_Main_AutoLevel
        case (.hevc, true): kVTProfileLevel_HEVC_Main10_AutoLevel
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: profile)

        let output = EncoderOutput()
        let format = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        for index in 0..<frames {
            let picture = try frame(width: width, height: height, format: format, shift: index * 8)
            let keyframe: CFDictionary? = index == 0 ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
            let status = VTCompressionSessionEncodeFrame(
                session, imageBuffer: picture, presentationTimeStamp: CMTime(value: CMTimeValue(index), timescale: 30),
                duration: .invalid, frameProperties: keyframe, infoFlagsOut: nil
            ) { status, _, sample in output.append(status, sample) }
            guard status == noErr else { throw EncoderError(status: status) }
        }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        let samples = try output.samples()
        guard samples.count == frames else { throw EncoderError(status: -1) }
        return try samples.map { try SyntheticClipEncoder.annexB($0, hevc: codec == .hevc).0 }
    }

    /// A diagonal ramp that moves with `shift`, so every frame carries real picture data.
    private static func frame(width: Int, height: Int, format: OSType, shift: Int) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        let status = CVPixelBufferCreate(nil, width, height, format, attributes, &created)
        guard status == kCVReturnSuccess, let buffer = created else { throw EncoderError(status: status) }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0..<CVPixelBufferGetPlaneCount(buffer) {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { continue }
            let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let rows = CVPixelBufferGetHeightOfPlane(buffer, plane)
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            for row in 0..<rows {
                for column in 0..<rowBytes {
                    bytes[row * rowBytes + column] = plane == 0 ? UInt8(truncatingIfNeeded: row + column + shift) : 0x80
                }
            }
        }
        return buffer
    }

    private final class EncoderOutput: @unchecked Sendable {
        private let lock = NSLock()
        private var collected: [CMSampleBuffer] = []
        private var failure: OSStatus = noErr

        func append(_ status: OSStatus, _ sample: CMSampleBuffer?) {
            lock.withLock {
                if status != noErr { failure = status }
                if let sample { collected.append(sample) }
            }
        }

        func samples() throws -> [CMSampleBuffer] {
            try lock.withLock {
                guard failure == noErr else { throw EncoderError(status: failure) }
                return collected
            }
        }
    }
}

private final class CollectingSink: FrameSink, @unchecked Sendable {
    private let lock = NSLock()
    private let hold: (entered: DispatchSemaphore, release: DispatchSemaphore)?
    private var collected: [DecodedFrame] = []

    /// With `hold`, submit signals `entered` and then blocks until `release`.
    init(hold: (entered: DispatchSemaphore, release: DispatchSemaphore)? = nil) { self.hold = hold }

    var frames: [DecodedFrame] { lock.withLock { collected } }

    func submit(_ frame: DecodedFrame) {
        if let hold { hold.entered.signal(); _ = hold.release.wait(timeout: .now() + 5) }
        lock.withLock { collected.append(frame) }
    }

    func reset() {}
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

/// HostClock ticks that move only when the test says so.
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var ticks = HostClock.ticks(seconds: 100)
    func now() -> UInt64 { lock.withLock { ticks } }
    func advance(seconds: Double) { lock.withLock { ticks += HostClock.ticks(seconds: seconds) } }
}

private final class DeinitProbe: @unchecked Sendable {
    private let signal: DispatchSemaphore
    init(_ signal: DispatchSemaphore) { self.signal = signal }
    deinit { signal.signal() }
}
