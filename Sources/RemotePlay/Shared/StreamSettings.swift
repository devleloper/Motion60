// SPDX-License-Identifier: AGPL-3.0-only
// What the user chooses about a stream: the PS5 preset, codec, frame generation, scaling, output and colour.
import CoreGraphics
import Foundation

/// The four presets the PS5 offers for Remote Play.
package enum StreamPreset: String, CaseIterable, Identifiable {
    case p720fps30, p720fps60, p1080fps30, p1080fps60

    package var id: String { rawValue }
    var width: UInt32 { is1080 ? 1920 : 1280 }
    var height: UInt32 { is1080 ? 1080 : 720 }
    var fps: UInt32 { self == .p720fps30 || self == .p1080fps30 ? 30 : 60 }
    var title: String { "\(height)p · \(fps == 30 ? "30 → 60" : "60") fps" }

    package func description(generating: Bool) -> String {
        if !generating { return "\(height)p · \(fps) fps" }
        return fps == 60 ? "\(height)p · 60 / Auto" : title
    }

    private var is1080: Bool { self == .p1080fps30 || self == .p1080fps60 }

    package init?(settings: StreamSettings) {
        guard
            let match = Self.allCases.first(where: {
                $0.width == settings.width && $0.height == settings.height && $0.fps == settings.streamFPS
            })
        else { return nil }
        self = match
    }

    package func apply(to settings: inout StreamSettings) {
        settings.width = width
        settings.height = height
        settings.streamFPS = fps
    }
}

package enum StreamSettingsLimits {
    package static let bitrateRangeKbps: ClosedRange<UInt32> = 2000...100_000
    package static let sharpnessRange: ClosedRange<Double> = 0...1.5
    package static let defaultSharpness = 0.5
}

package enum VideoCodecKind: Int, Codable, CaseIterable, Sendable {
    case h264 = 0, hevc = 1

    package init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        switch try container.decode(Int.self) {
        case 0: self = .h264
        case 1, 2: self = .hevc  // Legacy HDR preferences used 2.
        default: throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown video codec")
        }
    }

    package var label: String {
        switch self {
        case .h264: "H.264"
        case .hevc: "HEVC"
        }
    }
}

/// How a frame smaller than the screen is scaled up.
package enum Upscaler: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Catmull-Rom with adaptive sharpening (the Sharpness setting), in the present pass.
    case sharp
    /// Apple's MetalFX spatial scaler.
    case metalFX
    case appleML

    package var id: String { rawValue }
}

package struct HUDRegion: Codable, Equatable, Sendable {
    package static let limit = 4
    package let x: Double
    package let y: Double
    package let width: Double
    package let height: Double

    package init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    package var box: SIMD4<Float>? {
        guard x >= 0, y >= 0, width >= 0.01, height >= 0.01,
            x + width <= 1, y + height <= 1
        else { return nil }
        return SIMD4(Float(x), Float(y), Float(x + width), Float(y + height))
    }
}

package struct StreamSettings: Codable, Equatable, Sendable {
    package var width: UInt32 = 1920
    package var height: UInt32 = 1080
    /// Stream preset requested from the PS5. 30 for 30 fps games (no duplicate frames), interpolated to 60.
    package var streamFPS: UInt32 = 30
    package var generateFrames: Bool = true
    package var bitrateKbps: UInt32 = 15000
    // HEVC: sharper at the same bitrate.
    package var codec: VideoCodecKind = .hevc
    /// CGDirectDisplayID of the screen to play on (TV over HDMI or built-in). nil = screen of the main window.
    package var targetDisplayID: UInt32?
    package var fullscreen: Bool = true
    /// Fall back to frame repeat when the source is late, a scene cut is detected or a keyframe recovery happens.
    package var sceneCutFallback: Bool = true
    /// Performance overlay (Cmd+Shift+O).
    package var showOverlay: Bool = false
    package var protectSubtitles: Bool = true
    package var reticleInputProtection: Bool = false
    package var hudRegions: [HUDRegion] = []
    package var audioOffsetMs: Double = 0
    package var sharpness: Double = StreamSettingsLimits.defaultSharpness
    package var upscaler: Upscaler = .sharp
    /// Generator of the mid frames (Settings › Advanced).
    package var interpolator: InterpolatorKind = .metalMotion
    /// Size of the drawable; fixed for the stream so window layout and the drawable always agree.
    package var outputResolution: OutputResolution = .automatic
    package var displayBuffering: DisplayBuffering = .triple
    /// Asks for 60 display-link callbacks a second on a 120 Hz panel. Off by default: 1.2.0 turned it on
    /// silently, which added a refresh of latency.
    package var lockSixtyHz: Bool = false
    package var colourMode: ColourMode = .automatic

    package init() {}

    enum CodingKeys: String, CodingKey {
        case width, height, streamFPS, generateFrames, bitrateKbps, codec, targetDisplayID, fullscreen, sceneCutFallback
        case showOverlay, sharpness, upscaler
        case protectSubtitles, hudRegions, audioOffsetMs, reticleInputProtection, interpolator
        case outputResolution, displayBuffering, lockSixtyHz, colourMode
    }
}

extension StreamSettings {
    /// Missing keys keep their defaults, so stored settings decode after fields are added.
    package init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        width = try c.decodeIfPresent(UInt32.self, forKey: .width) ?? width
        height = try c.decodeIfPresent(UInt32.self, forKey: .height) ?? height
        streamFPS = try c.decodeIfPresent(UInt32.self, forKey: .streamFPS) ?? streamFPS
        generateFrames = try c.decodeIfPresent(Bool.self, forKey: .generateFrames) ?? generateFrames
        bitrateKbps = try c.decodeIfPresent(UInt32.self, forKey: .bitrateKbps) ?? bitrateKbps
        codec = (try? c.decodeIfPresent(VideoCodecKind.self, forKey: .codec)) ?? codec
        targetDisplayID = try c.decodeIfPresent(UInt32.self, forKey: .targetDisplayID)
        fullscreen = try c.decodeIfPresent(Bool.self, forKey: .fullscreen) ?? fullscreen
        sceneCutFallback = try c.decodeIfPresent(Bool.self, forKey: .sceneCutFallback) ?? sceneCutFallback
        showOverlay = try c.decodeIfPresent(Bool.self, forKey: .showOverlay) ?? showOverlay
        protectSubtitles = try c.decodeIfPresent(Bool.self, forKey: .protectSubtitles) ?? protectSubtitles
        reticleInputProtection = try c.decodeIfPresent(Bool.self, forKey: .reticleInputProtection) ?? reticleInputProtection
        if let regions = try? c.decode([HUDRegion].self, forKey: .hudRegions) {
            hudRegions = Array(regions.lazy.filter { $0.box != nil }.prefix(HUDRegion.limit))
        }
        audioOffsetMs = try c.decodeIfPresent(Double.self, forKey: .audioOffsetMs) ?? audioOffsetMs
        sharpness = try c.decodeIfPresent(Double.self, forKey: .sharpness) ?? sharpness
        upscaler = (try? c.decodeIfPresent(Upscaler.self, forKey: .upscaler)) ?? upscaler
        interpolator = (try? c.decodeIfPresent(InterpolatorKind.self, forKey: .interpolator)) ?? interpolator
        outputResolution = (try? c.decodeIfPresent(OutputResolution.self, forKey: .outputResolution)) ?? outputResolution
        displayBuffering = (try? c.decodeIfPresent(DisplayBuffering.self, forKey: .displayBuffering)) ?? displayBuffering
        lockSixtyHz = try c.decodeIfPresent(Bool.self, forKey: .lockSixtyHz) ?? lockSixtyHz
        colourMode = (try? c.decodeIfPresent(ColourMode.self, forKey: .colourMode)) ?? colourMode
    }
}

/// Which generator makes the mid frames.
package enum InterpolatorKind: String, CaseIterable, Identifiable, Codable, Sendable {
    /// VideoToolbox low-latency frame interpolation (ML): ~11 ms per 1080p pair on an M4 Pro
    /// (docs/MOTION60_1.3_REPORT.md).
    case appleML
    /// Metal motion compensation: 2.9 ms of GPU time per 1080p pair on an M4 Pro with a warm GPU,
    /// ~11 ms when the clocks have dropped.
    case metalMotion
    package var id: String { rawValue }
    package var title: String {
        switch self {
        case .appleML: "Apple ML (quality)"
        case .metalMotion: "Metal Motion (low latency)"
        }
    }
    /// Event log and telemetry name.
    package var backendName: String {
        switch self {
        case .appleML: "Apple ML interpolation"
        case .metalMotion: "Metal motion interpolation"
        }
    }
}

package enum OutputResolution: Int, CaseIterable, Codable, Sendable {
    case automatic = 0, fhd = 1080, qhd = 1440, uhd = 2160
    package var label: String {
        switch self {
        case .automatic: "Screen · pixel-exact"
        case .fhd: "1080p · 1920×1080"
        case .qhd: "2K · 2560×1440"
        case .uhd: "4K · 3840×2160"
        }
    }
    package var pixels: CGSize? {
        guard self != .automatic else { return nil }
        return CGSize(width: rawValue * 16 / 9, height: rawValue)
    }
}

/// 3 drawables are needed to reach the direct display path (no compositor pass); with 2 the layer
/// can stay composited, costing a refresh, but a slow Mac drops fewer frames.
package enum DisplayBuffering: String, CaseIterable, Identifiable, Codable, Sendable {
    case double, triple
    package var id: String { rawValue }
    package var drawableCount: Int { self == .triple ? 3 : 2 }
    package var title: String { self == .triple ? "3 (default)" : "2" }
}

/// How the stream's colour is decoded for the screen (StreamSettings.colourMode).
package enum ColourMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// From the stream's tags (default).
    case automatic
    /// BT.709 primaries, pure gamma 2.4 (BT.1886 reference EOTF): darker shadows.
    case bt1886
    /// BT.709 primaries, sRGB ~2.2 decode (what Automatic picks for PS5 SDR).
    case sRGB
    /// CGColorSpace.itur_709: inverse camera OETF, lifted shadows.
    case legacy709

    package var id: String { rawValue }
}
