// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import RemotePlay

/// The one-click picture presets of the Motion panel. Each sets only the fields it owns, so the network
/// profile's bitrate and codec, the chosen display and the audio offset stay.
package enum PictureMode: String, CaseIterable, Identifiable, Sendable {
    /// Complete combinations: stream, generation, generator, scaler and a pixel-exact output.
    case auto, lowLatency, balanced, quality, native
    /// The PS5 stream, generation and scaler only. The calibration recommends one of these.
    case smooth, light, adaptive, direct
    /// A fixed 2560x1440 output with the overlay on.
    case qhdGenerated, qhdNative

    package static let completeModes: [PictureMode] = [.auto, .lowLatency, .balanced, .quality, .native]
    package static let streamModes: [PictureMode] = [.smooth, .light, .adaptive, .direct]
    package static let qhdModes: [PictureMode] = [.qhdGenerated, .qhdNative]

    package var id: String { rawValue }

    package var label: String {
        switch self {
        case .auto: "Auto"
        case .lowLatency: "Low latency"
        case .balanced: "Balanced · 60"
        case .quality: "Quality · 60"
        case .native: "Native"
        case .smooth: "1080p · 30 → 60"
        case .light: "720p · 30 → 60"
        case .adaptive: "1080p · Auto"
        case .direct: "1080p · Native"
        case .qhdGenerated: "2K · 30 → 60 FPS"
        case .qhdNative: "2K · 60 FPS from PS5"
        }
    }

    package var help: String {
        switch self {
        case .auto:
            "1080p60 stream. 30 FPS games are brought up to 60 with Metal Motion frame generation (turns on automatically when frames repeat); MetalFX up to screen resolution."
        case .lowLatency:
            "1080p60 stream without frame generation, MetalFX up to screen resolution. Lowest latency."
        case .balanced:
            "1080p30 stream → 60 FPS with Metal Motion frame generation (≈3 ms per 1080p pair), MetalFX pixel-exact to the screen (1440p on 2K, 2160p on 4K)."
        case .quality:
            "1080p30 stream → 60 FPS with Apple ML frame generation (better on small fast objects, ≈11 ms per 1080p pair; late pairs fall back to Metal Motion), MetalFX pixel-exact to the screen."
        case .native:
            "1080p60 stream as is: no frame generation and no sharpening."
        case .smooth: "30 FPS stream. Frame generation plus MetalFX for large displays."
        case .light: "30 FPS stream with lighter load on the Mac. Sharp upscaling."
        case .adaptive: "60 FPS stream. On a local network, frame generation turns on when repeated frame pairs are detected."
        case .direct: "60 FPS stream without interpolation. Best for games that run at a native 60 FPS."
        case .qhdGenerated: "1080p30 stream → 60 FPS with Metal Motion frame generation, MetalFX to a fixed 2560×1440 output."
        case .qhdNative: "1080p60 stream without frame generation, MetalFX to a fixed 2560×1440 output."
        }
    }

    /// Sharpness after MetalFX. 0.75 measured +7% detail over 0.35 at -0.1 dB PSNR (--upscale,
    /// 1080p HEVC 15 Mbps to 3024x1701); stronger settings start to emphasise compression noise.
    static let metalFXSharpness = 0.75

    package func apply(to settings: inout StreamSettings) {
        stream.apply(to: &settings)
        settings.generateFrames = generatesFrames
        settings.sceneCutFallback = true
        if generatesFrames { settings.protectSubtitles = true }
        (settings.upscaler, settings.sharpness) = scaling
        guard let output else { return }
        settings.outputResolution = output
        settings.interpolator = self == .quality && AppleLLFIInterpolator.isSupported ? .appleML : .metalMotion
        // A window is composited: measured +12.5 ms from arrival to the glass against full screen.
        settings.fullscreen = true
        if output == .qhd { settings.showOverlay = true }
    }

    /// The first of `modes` whose settings these are, if any.
    package static func matching(_ settings: StreamSettings, among modes: [PictureMode]) -> PictureMode? {
        modes.first { mode in
            var candidate = settings
            mode.apply(to: &candidate)
            if candidate.upscaler == .metalFX { candidate.sharpness = settings.sharpness }
            candidate.fullscreen = settings.fullscreen
            return candidate == settings
        }
    }

    private var stream: StreamPreset {
        switch self {
        case .balanced, .quality, .smooth, .qhdGenerated: .p1080fps30
        case .light: .p720fps30
        case .auto, .lowLatency, .native, .adaptive, .direct, .qhdNative: .p1080fps60
        }
    }

    private var generatesFrames: Bool {
        switch self {
        case .lowLatency, .native, .direct, .qhdNative: false
        case .auto, .balanced, .quality, .smooth, .light, .adaptive, .qhdGenerated: true
        }
    }

    private var scaling: (Upscaler, sharpness: Double) {
        switch self {
        case .auto, .lowLatency, .balanced, .quality: (.metalFX, Self.metalFXSharpness)
        case .native: (.sharp, 0)
        case .smooth, .adaptive, .qhdGenerated, .qhdNative: (.metalFX, 0.35)
        case .light: (.sharp, 0.45)
        case .direct: (.sharp, 0.35)
        }
    }

    /// The complete modes render the screen's own pixels: a fixed size the compositor stretches is
    /// softer. nil: the stream modes leave the output, generator and window alone.
    private var output: OutputResolution? {
        switch self {
        case .auto, .lowLatency, .balanced, .quality, .native: .automatic
        case .qhdGenerated, .qhdNative: .qhd
        case .smooth, .light, .adaptive, .direct: nil
        }
    }
}
