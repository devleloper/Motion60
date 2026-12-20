// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

enum OutputResolution: Int, CaseIterable {
    case automatic = 0, qhd = 1440, uhd = 2160
    static let key = "motion60.outputHeight"
    var label: String {
        switch self {
        case .automatic: "Screen · pixel-exact"
        case .qhd: "2K · 2560×1440"
        case .uhd: "4K · 3840×2160"
        }
    }
    var pixels: CGSize? {
        guard self != .automatic else { return nil }
        return CGSize(width: rawValue * 16 / 9, height: rawValue)
    }
    static func stored(_ defaults: UserDefaults = .standard) -> Self {
        Self(rawValue: defaults.integer(forKey: key)) ?? .automatic
    }
    static func configureQHD60(_ settings: inout StreamSettings, interpolation: Bool) {
        if interpolation {
            MotionProfile.smooth.apply(to: &settings)
        } else {
            MotionProfile.direct.apply(to: &settings)
            settings.upscaler = .metalFX
        }
        settings.showOverlay = true
        settings.fullscreen = true
    }
}

enum MotionProfile: String, CaseIterable, Identifiable, Equatable {
    case smooth, light, automatic, direct
    var id: String { rawValue }
    var label: String {
        switch self {
        case .smooth: "1080p · 30 → 60"
        case .light: "720p · 30 → 60"
        case .automatic: "1080p · Auto"
        case .direct: "1080p · Native"
        }
    }

    var help: String {
        switch self {
        case .smooth: "30 FPS stream. Frame generation plus MetalFX for large displays."
        case .light: "30 FPS stream with lighter load on the Mac. Sharp upscaling."
        case .automatic: "60 FPS stream. On a local network, frame generation turns on when repeated frame pairs are detected."
        case .direct: "60 FPS stream without interpolation. Best for games that run at a native 60 FPS."
        }
    }

    /// Set only the picture options owned by the preset, retaining the selected network and display.
    func apply(to settings: inout StreamSettings) {
        let preset: StreamPreset
        switch self {
        case .smooth: preset = .p1080fps30
        case .light: preset = .p720fps30
        case .automatic, .direct: preset = .p1080fps60
        }
        preset.apply(to: &settings)
        settings.generateFrames = self != .direct
        settings.upscaler = (self == .smooth || self == .automatic) ? .metalFX : .sharp
        settings.sharpness = self == .light ? 0.45 : 0.35
        settings.sceneCutFallback = true
        settings.blendFallback = false
        if self != .direct { settings.protectSubtitles = true }
    }

    static func matching(_ settings: StreamSettings) -> MotionProfile? {
        allCases.first { profile in
            var candidate = settings
            profile.apply(to: &candidate)
            if candidate.upscaler == .metalFX { candidate.sharpness = settings.sharpness }
            return candidate == settings
        }
    }
}

/// Tests interpolation throughput only. Decoding, presentation, network and input are not measured here.
struct MotionTrial: Equatable {
    let height: Int
    let attempted: Int
    let onTime: Int
    let p95: Double?
    var qualifies: Bool {
        guard attempted >= 45, (0...attempted).contains(onTime), let p95, p95.isFinite, p95 > 0 else { return false }
        return Double(onTime) / Double(attempted) >= 0.97 && p95 <= 26
    }

    static func recommendation(_ trials: [Self]) -> MotionProfile {
        if trials.contains(where: { $0.height == 1080 && $0.qualifies }) { return .smooth }
        if trials.contains(where: { $0.height == 720 && $0.qualifies }) { return .light }
        return .direct
    }
}

/// Sample the display callback counters at most once per second. The window holds only numbers.
struct MotionHistory: Equatable {
    struct Point: Equatable {
        let displayed: Double
        let generated: Double
        let videoMs: Double
        let gapMs: Double?
        let refreshHz: Double
        let lostFraction: Double?
        let enabled: Bool
        let source30: Bool
        var requestedScale: Upscaler = .sharp
        var encodedScale: UpscaleMethod = .bilinear
        var sourceHeight: UInt32 = 1080
        var inputW = 0, inputH = 0, outputW = 0, outputH = 0
        var visible: Bool? = nil
        var submitted = 0.0, panelHz = 0.0
        var dimensions: String {
            guard inputW > 0, outputW > 0 else { return "Waiting for a frame" }
            return "\(inputW)×\(inputH) → \(outputW)×\(outputH)"
        }
        var real: Double { max(0, displayed - generated) }
    }

    enum Advice: Equatable {
        case hidden, stalled, warming, display, network, generator, pacing, direct, stable
        var title: String {
            switch self {
            case .hidden: "The game window is hidden. Return to the stream to measure."
            case .stalled: "Frames aren't being confirmed as presented. Check window visibility and the connection."
            case .warming: "Collecting data from the screen…"
            case .display: "For 60 FPS, set your display to 60 Hz or higher."
            case .network: "Packet loss detected. Lower the bitrate or connect the PS5 via Ethernet."
            case .generator: "Too few generated frames. Check 720p mode with frame generation."
            case .pacing: "Frame pacing is uneven. Compare Sharp with MetalFX and check 60 or 120 Hz mode."
            case .direct: "Only source frames are being shown."
            case .stable: "Output is close to 60 FPS."
            }
        }
    }

    private(set) var points: [Point] = []
    private var lastTimestamp: Double?
    private(set) var live = false
    mutating func suspendLive() { live = false }
    mutating func expireIfStale(now: Double) {
        guard let lastTimestamp, now.isFinite, now >= lastTimestamp, now - lastTimestamp <= 1.75 else {
            live = false
            return
        }
    }
    var lastVisiblePoint: Point? { points.last { $0.visible == true } }
    var meanFPS: Double? {
        guard !points.isEmpty else { return nil }
        return points.reduce(0.0) { $0 + $1.displayed } / Double(points.count)
    }

    mutating func append(_ sample: Point, measuredAt: Double, now: Double) {
        expireIfStale(now: now)
        guard measuredAt.isFinite, now.isFinite, measuredAt > (lastTimestamp ?? 0),
              (0...0.8).contains(now - measuredAt), sample.displayed.isFinite, sample.videoMs.isFinite,
              sample.displayed >= 0, (0...sample.displayed).contains(sample.generated) else { return }
        if let lastTimestamp, measuredAt - lastTimestamp > 2.5 { points.removeAll(keepingCapacity: true) }
        lastTimestamp = measuredAt
        live = true
        points.append(sample)
        if points.count > 60 { points.removeFirst(points.count - 60) }
    }

    var advice: Advice {
        let recent = points.suffix(5)
        if recent.last?.visible == false { return .hidden }
        if recent.count >= 2 && recent.suffix(2).allSatisfy({ $0.displayed == 0 }) { return .stalled }
        guard recent.count >= 3 else { return .warming }
        if recent.filter({ $0.refreshHz > 0 && $0.refreshHz < 59 }).count >= 3 { return .display }
        if recent.filter({ ($0.lostFraction ?? 0) > 0.01 }).count >= 3 { return .network }
        if recent.filter({ $0.enabled && $0.source30 && $0.generated < 26 && $0.real >= 28 }).count >= 3 {
            return .generator
        }
        if recent.last?.enabled == false { return .direct }
        if recent.filter({ $0.displayed < 58 || ($0.gapMs ?? 0) > 25 }).count >= 3 { return .pacing }
        if recent.filter({ $0.displayed >= 58 }).count >= 3 { return .stable }
        return .warming
    }

    var csv: String {
        func number(_ x: Double?) -> String {
            guard let x, x.isFinite else { return "" }
            return String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), x)
        }
        var lines = ["sample,displayed_fps,real_fps,generated_fps,mac_video_p50_ms,gap_p95_ms,refresh_hz,packet_loss_fraction,generation_enabled,requested_fps,requested_height,requested_scaler,last_encoded_scaler,input_width,input_height,drawable_width,drawable_height,window_visible,submitted_fps,panel_hz"]
        for (index, p) in points.enumerated() {
            let fields: [String] = [String(index + 1), number(p.displayed), number(p.real), number(p.generated),
                                    number(p.videoMs), number(p.gapMs), number(p.refreshHz), number(p.lostFraction),
                                    p.enabled ? "1" : "0", p.source30 ? "30" : "60", String(p.sourceHeight),
                                    p.requestedScale.rawValue, p.encodedScale.rawValue,
                                    String(p.inputW), String(p.inputH), String(p.outputW), String(p.outputH),
                                    p.visible.map { $0 ? "1" : "0" } ?? "", number(p.submitted), number(p.panelHz)]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// The user-facing picture modes. Each one is a complete, tested combination of the PS5 stream
/// request, frame generation, output resolution and scaler.
/// One-click picture modes: each sets the stream, generation, generator, scaler and output cap.
/// The output is never larger than the window's pixels on the glass (MetalPresenterView).
enum PictureMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto, lowLatency, balanced, quality, native
    var id: String { rawValue }
    static let key = "motion60.pictureMode"

    var label: String {
        switch self {
        case .auto: "Auto"
        case .lowLatency: "Low latency"
        case .balanced: "Balanced · 60"
        case .quality: "Quality · 60"
        case .native: "Native"
        }
    }

    var help: String {
        switch self {
        case .auto:
            "1080p60 stream. 30 FPS games are brought up to 60 with Metal Motion frame generation (turns on automatically when frames repeat); MetalFX up to screen resolution."
        case .lowLatency:
            "1080p60 stream without frame generation, MetalFX up to screen resolution. Lowest latency."
        case .balanced:
            "1080p30 stream → 60 FPS with Metal Motion frame generation (≈10 ms per pair), MetalFX pixel-exact to the screen (1440p on 2K, 2160p on 4K)."
        case .quality:
            "1080p30 stream → 60 FPS with Apple ML frame generation (better on small fast objects, ≈14 ms per pair; late pairs fall back to Metal Motion), MetalFX pixel-exact to the screen."
        case .native:
            "1080p60 stream as is: no frame generation and no sharpening."
        }
    }

    /// Every mode renders the screen's own pixels: a fixed size the compositor stretches is softer.
    var outputResolution: OutputResolution { .automatic }

    /// Sharpness after MetalFX. 0.75 measured +7% detail over 0.35 at -0.1 dB PSNR (--upscale,
    /// 1080p HEVC 15 Mbps to 3024x1701); stronger settings start to emphasise compression noise.
    static let metalFXSharpness = 0.75

    func apply(to settings: inout StreamSettings) {
        switch self {
        case .balanced, .quality: MotionProfile.smooth.apply(to: &settings)
        case .auto: MotionProfile.automatic.apply(to: &settings)
        case .lowLatency, .native: MotionProfile.direct.apply(to: &settings)
        }
        settings.interpolator = self == .quality && AppleLLFIInterpolator.isSupported ? .appleML : .metalMotion
        // A window is composited: measured +12.5 ms from arrival to the glass against full screen.
        settings.fullscreen = true
        switch self {
        case .native:
            settings.upscaler = .sharp
            settings.sharpness = 0
        default:
            settings.upscaler = .metalFX
            settings.sharpness = Self.metalFXSharpness
        }
    }

    /// The mode whose settings these are, if any.
    static func matching(_ settings: StreamSettings, outputHeight: Int) -> PictureMode? {
        allCases.first { mode in
            var candidate = settings
            mode.apply(to: &candidate)
            if candidate.upscaler == .metalFX { candidate.sharpness = settings.sharpness }
            candidate.fullscreen = settings.fullscreen
            return candidate == settings && mode.outputResolution.rawValue == outputHeight
        }
    }
}
