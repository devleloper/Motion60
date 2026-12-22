// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Presentation
import RemotePlay

/// One frame-generation trial at a source height. It measures interpolation throughput only, not decoding,
/// presentation, network or input.
struct MotionTrial: Equatable {
    let height: Int
    let attempted: Int
    let onTime: Int
    let p95: Double?
    var qualifies: Bool {
        guard attempted >= 45, (0...attempted).contains(onTime), let p95, p95.isFinite, p95 > 0 else { return false }
        return Double(onTime) / Double(attempted) >= 0.97 && p95 <= 26
    }

    static func recommendation(_ trials: [Self]) -> PictureMode {
        if trials.contains(where: { $0.height == 1080 && $0.qualifies }) { return .smooth }
        if trials.contains(where: { $0.height == 720 && $0.qualifies }) { return .light }
        return .direct
    }
}

/// The display callback counters, sampled at most once per second. Holds numbers only, never frames.
struct MotionHistory: Equatable {
    struct Point: Equatable {
        let displayed: Double
        let generated: Double
        let videoMs: Double
        let gapMs: Double?
        let linkHz: Double
        let lostFraction: Double?
        let generationEnabled: Bool
        let source30: Bool
        var requestedScale: Upscaler = .sharp
        var encodedScale: UpscaleMethod = .bilinear
        var sourceHeight: UInt32 = 1080
        var inputWidth = 0, inputHeight = 0, outputWidth = 0, outputHeight = 0
        var visible: Bool? = nil
        var submittedFPS = 0.0, panelHz = 0.0
        var dimensions: String {
            guard inputWidth > 0, outputWidth > 0 else { return "Waiting for a frame" }
            return "\(inputWidth)×\(inputHeight) → \(outputWidth)×\(outputHeight)"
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
    /// The seconds in which the game window could be seen.
    var visibleFPS: [Double] { points.filter { $0.visible != false }.map(\.displayed) }
    var visibleAverageFPS: Double? {
        let values = visibleFPS
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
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
        if recent.filter({ $0.linkHz > 0 && $0.linkHz < 59 }).count >= 3 { return .display }
        if recent.filter({ ($0.lostFraction ?? 0) > 0.01 }).count >= 3 { return .network }
        if recent.filter({ $0.generationEnabled && $0.source30 && $0.generated < 26 && $0.real >= 28 }).count >= 3 {
            return .generator
        }
        if recent.last?.generationEnabled == false { return .direct }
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
        for (index, point) in points.enumerated() {
            let fields: [String] = [String(index + 1), number(point.displayed), number(point.real), number(point.generated),
                                    number(point.videoMs), number(point.gapMs), number(point.linkHz), number(point.lostFraction),
                                    point.generationEnabled ? "1" : "0", point.source30 ? "30" : "60", String(point.sourceHeight),
                                    point.requestedScale.rawValue, point.encodedScale.rawValue,
                                    String(point.inputWidth), String(point.inputHeight), String(point.outputWidth), String(point.outputHeight),
                                    point.visible.map { $0 ? "1" : "0" } ?? "", number(point.submittedFPS), number(point.panelHz)]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
