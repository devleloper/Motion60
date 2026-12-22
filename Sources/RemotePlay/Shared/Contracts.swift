// SPDX-License-Identifier: AGPL-3.0-only
// Shared contracts between modules: RemotePlaySession -> VideoDecoder -> FrameSink, audio, controller I/O.
import CoreMedia
import CoreVideo
import Foundation

// MARK: - Time

package enum HostClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// mach_absolute_time ticks (same clock as CVDisplayLink / CADisplayLink host times).
    package static func now() -> UInt64 { mach_absolute_time() }

    package static func seconds(_ ticks: UInt64) -> Double {
        Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }

    package static func ticks(seconds: Double) -> UInt64 {
        UInt64(seconds * 1e9 * Double(timebase.denom) / Double(timebase.numer))
    }

    package static func milliseconds(from start: UInt64, to end: UInt64) -> Double {
        end >= start ? seconds(end - start) * 1000 : -seconds(start - end) * 1000
    }
}

// MARK: - Video

package struct EncodedVideoUnit: Sendable {
    /// Annex-B bytes (start codes included). Either a complete access unit or codec config (SPS/PPS[/VPS]).
    package var data: Data
    var codec: VideoCodecKind
    /// Frames the transport reported lost before this unit (> 0 => discontinuity).
    var framesLost: Int32
    var recovered: Bool
    /// HostClock ticks at network arrival.
    var arrivalHostTime: UInt64

    package init(data: Data, codec: VideoCodecKind, framesLost: Int32, recovered: Bool, arrivalHostTime: UInt64) {
        self.data = data
        self.codec = codec
        self.framesLost = framesLost
        self.recovered = recovered
        self.arrivalHostTime = arrivalHostTime
    }
}

package struct PCMChunk: Sendable {
    var samples: [Int16]
    var channels: UInt32
    var sampleRate: UInt32
    var firstSample: UInt64 = 0
    var arrivalHostTime: UInt64 = 0
    var discontinuity: Bool = false
}

/// The decoded stream's colour description. Strings are the CVImageBuffer attachment values
/// (kCVImageBufferYCbCrMatrix_*, ...); nil = attachment absent.
package struct ColourTags: Equatable, Sendable {
    package var matrix: String?
    package var primaries: String?
    var transfer: String?
    package var fullRange: Bool
    /// kCVImageBufferChromaLocation_* of the 4:2:0 chroma samples.
    package var chromaLocation: String? = nil

    static let untagged = ColourTags(matrix: nil, primaries: nil, transfer: nil, fullRange: false)

    static func read(_ buffer: CVPixelBuffer) -> ColourTags {
        func tag(_ key: CFString) -> String? {
            CVBufferCopyAttachment(buffer, key, nil) as? String
        }
        let format = CVPixelBufferGetPixelFormatType(buffer)
        return ColourTags(
            matrix: tag(kCVImageBufferYCbCrMatrixKey),
            primaries: tag(kCVImageBufferColorPrimariesKey),
            transfer: tag(kCVImageBufferTransferFunctionKey),
            fullRange: format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
            chromaLocation: tag(kCVImageBufferChromaLocationTopFieldKey))
    }

    package var summary: String {
        "matrix=\(matrix ?? "none") primaries=\(primaries ?? "none") transfer=\(transfer ?? "none") range=\(fullRange ? "full" : "video") chroma=\(chromaLocation ?? "none")"
    }
}

package struct DecodedFrame: @unchecked Sendable {
    /// IOSurface-backed, Metal-compatible '420v' (kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) or 'x420' for 10-bit.
    package var pixelBuffer: CVPixelBuffer
    package var sequence: UInt64
    /// HostClock ticks when the encoded unit arrived from the network.
    package var arrivalHostTime: UInt64
    /// HostClock ticks when decode finished.
    package var decodedHostTime: UInt64
    /// True after loss, IDR recovery or decoder reset: never interpolate across it.
    package var discontinuity: Bool
    package var colourTags: ColourTags = .untagged
}

package protocol FrameSink: AnyObject {
    /// Called from the decoder's output queue. Must return quickly.
    func submit(_ frame: DecodedFrame)
    /// Drop history (session restart, resolution change).
    func reset()
}

// MARK: - Input

package struct ControllerSnapshot: Equatable, Sendable {
    package struct Buttons: OptionSet, Sendable {
        package let rawValue: UInt32
        package init(rawValue: UInt32) { self.rawValue = rawValue }
        package static let cross = Buttons(rawValue: 1 << 0), circle = Buttons(rawValue: 1 << 1)
        package static let square = Buttons(rawValue: 1 << 2), triangle = Buttons(rawValue: 1 << 3)
        package static let left = Buttons(rawValue: 1 << 4), right = Buttons(rawValue: 1 << 5)
        package static let up = Buttons(rawValue: 1 << 6), down = Buttons(rawValue: 1 << 7)
        package static let l1 = Buttons(rawValue: 1 << 8), r1 = Buttons(rawValue: 1 << 9)
        package static let l3 = Buttons(rawValue: 1 << 10), r3 = Buttons(rawValue: 1 << 11)
        package static let options = Buttons(rawValue: 1 << 12), share = Buttons(rawValue: 1 << 13)
        package static let touchpad = Buttons(rawValue: 1 << 14), ps = Buttons(rawValue: 1 << 15)
    }
    package struct Touch: Equatable, Sendable {
        var id: Int8
        var x: UInt16  // 0...1919
        var y: UInt16  // 0...1079

        package init(id: Int8 = -1, x: UInt16 = 0, y: UInt16 = 0) {
            self.id = id
            self.x = x
            self.y = y
        }
    }
    package var buttons: Buttons = []
    /// -32768...32767, +y = down (chiaki convention).
    package var leftX: Int16 = 0, leftY: Int16 = 0, rightX: Int16 = 0, rightY: Int16 = 0
    package var l2: UInt8 = 0, r2: UInt8 = 0
    package var touches: [Touch] = [Touch(), Touch()]
    package var motionValid = false
    /// rad/s and g, SDL axis convention.
    package var gyro: SIMD3<Float> = .zero
    package var accel: SIMD3<Float> = SIMD3(0, 1, 0)
    package var motionTimestampUs: UInt64 = 0

    package init() {}
}

package protocol ControllerSink: AnyObject {
    func send(_ state: ControllerSnapshot)
}

package enum ControllerEffectIntensity: Int32, Codable, CaseIterable, Sendable {
    case off = 0, strong = 1, medium = 2, weak = 3

    package var scale: Float {
        switch self {
        case .off: 0
        case .strong: 1
        case .medium: 0.5
        case .weak: 0.33
        }
    }

    /// What reaches the pad when both the console and the user limit an effect.
    package func limited(by other: Self) -> Self { other.scale < scale ? other : self }
}

package enum ControllerFeedbackEvent: Sendable {
    case rumble(left: UInt8, right: UInt8)
    case triggers(typeLeft: UInt8, left: [UInt8], typeRight: UInt8, right: [UInt8])
    /// Stereo S16 @ 3 kHz.
    case haptics([Int16])
    case motionReset
    case hapticIntensity(ControllerEffectIntensity)
    case triggerIntensity(ControllerEffectIntensity)
}

// MARK: - Telemetry

/// The upscaler actually used for a frame, after capability checks and fallbacks.
package enum UpscaleMethod: String, Sendable {
    case bilinear, lanczos, sharp, metalFX, appleML

    package var label: String {
        switch self {
        case .bilinear: "1:1"
        case .lanczos: "Lanczos"
        case .sharp: "Sharp"
        case .metalFX: "MetalFX"
        case .appleML: "Apple ML"
        }
    }
}

/// Lock-protected counters for the HUD and the debug log.
package final class Telemetry: @unchecked Sendable {
    package struct Snapshot: Sendable {
        var sourceFPS: Double = 0
        package var measuredAt: Double = 0
        package var inputWidth = 0, inputHeight = 0, outputWidth = 0, outputHeight = 0
        package var visible: Bool? = nil
        package var submittedFPS = 0.0
        /// The screen's nominal refresh rate.
        package var panelHz = 0.0
        package var encodedScale: UpscaleMethod = .bilinear
        package var gapP95Ms: Double?
        package var displayedFPS: Double = 0
        package var generatedFPS: Double = 0
        /// Display-link callbacks per second: the panel rate, or 60 with 60 Hz pacing on a 120 Hz panel.
        package var linkHz: Double = 0
        var decodeMsP50: Double = 0
        package var interpolateMsP50: Double = 0
        package var interpolateMsP99: Double = 0
        package var arrivalToPresentMsP50: Double = 0
        package var droppedFrames: UInt64 = 0
        package var repeatedFrames: UInt64 = 0
        package var fallbackFrames: UInt64 = 0
        package var packetsLost: UInt64 = 0
        package var bitrateKbps: Double = 0
        package var interpolationBackend: String = "off"
    }

    package static let shared = Telemetry()
    private let lock = NSLock()
    private var value = Snapshot()

    package func update(_ body: (inout Snapshot) -> Void) {
        lock.lock(); defer { lock.unlock() }
        body(&value)
    }

    package var snapshot: Snapshot {
        lock.lock(); defer { lock.unlock() }
        return value
    }
}

/// Fixed-size sample window with percentiles (not thread-safe; callers lock).
package struct PercentileWindow {
    private var values: [Double] = []
    private var next = 0
    package let capacity: Int

    package init(capacity: Int) { self.capacity = capacity }

    package mutating func add(_ value: Double) {
        if values.count < capacity { values.append(value) } else { values[next] = value }
        next = (next + 1) % capacity
    }

    package var count: Int { values.count }
    package var mean: Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }

    package func percentile(_ p: Double) -> Double { values.sorted().nearestRankPercentile(p) }

    /// Events per second, for a window of event times in seconds.
    package func rate() -> Double {
        guard values.count >= 2 else { return 0 }
        let oldest = values.count < capacity ? values[0] : values[next]
        let newest = values[(next + capacity - 1) % capacity]
        guard newest > oldest else { return 0 }
        return Double(values.count - 1) / (newest - oldest)
    }
}

extension Array where Element == Double {
    /// Nearest-rank percentile (`p` in 0...1) of values sorted ascending; 0 when empty.
    package func nearestRankPercentile(_ p: Double) -> Double {
        guard !isEmpty else { return 0 }
        let rank = Int((p * Double(count)).rounded(.up))
        return self[Swift.min(Swift.max(rank - 1, 0), count - 1)]
    }
}

/// GPU-only execution times (gpuEndTime - gpuStartTime) of the present command buffers, for
/// the stats line. Wall time includes queueing; this does not, so a rise here
/// means the GPU itself got slower (clocks/thermal), a rise only in wall time means waiting.
package final class GPUTiming: @unchecked Sendable {
    package static let shared = GPUTiming()
    private let lock = NSLock()
    private var present = PercentileWindow(capacity: 120)

    package func addPresent(gpuMs ms: Double) {
        guard ms > 0, ms < 1000 else { return }
        lock.lock(); present.add(ms); lock.unlock()
    }

    /// GPU time of recent present command buffers (ms): p50, p95.
    package func percentiles() -> (p50: Double, p95: Double) {
        lock.lock(); defer { lock.unlock() }
        return (present.percentile(0.5), present.percentile(0.95))
    }

    /// "gpu present=p50/p90 therm=nominal"
    var summary: String {
        lock.lock(); defer { lock.unlock() }
        return String(
            format: "gpu present=%.2f/%.2f therm=%@", present.percentile(0.5), present.percentile(0.9),
            ProcessInfo.processInfo.thermalState.label)
    }
}

extension ProcessInfo.ThermalState {
    /// Log and report wording.
    package var label: String {
        switch self {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}
