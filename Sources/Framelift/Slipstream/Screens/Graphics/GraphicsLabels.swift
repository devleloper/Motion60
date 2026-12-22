// SPDX-License-Identifier: AGPL-3.0-only
// Wording of the picture choices. All of it names what is asked for, never a measurement.
import Foundation
import Presentation
import RemotePlay

/// What this Mac can run.
struct GraphicsSupport: Equatable {
    var appleMLUpscaling: Bool
    var appleMLGeneration: Bool

    static let current = GraphicsSupport(appleMLUpscaling: AppleMLUpscaler.isSupported, appleMLGeneration: AppleLLFIInterpolator.isSupported)
}

enum GraphicsLabels {
    /// The line under the profiles. `output` is the size the picture would really have.
    static func summary(_ profile: GraphicsProfile, output: String) -> String {
        switch profile {
        case .auto: L("Matches your Mac and display automatically.")
        case .smooth: L("Keeps frame delivery steady during fast motion.")
        case .quality: output == L("Auto") ? L("Prioritizes fine detail.") : L("Prioritizes fine detail at %@.", output)
        case .lowLatency: L("Skips generated frames for faster response.")
        case .custom: L("Adjust each stage of the image pipeline.")
        }
    }

    /// What exactly a profile sets, for its tooltip.
    static func help(_ profile: GraphicsProfile) -> String {
        profile.mode.map { L($0.help) } ?? L("Choose the resolution, frame rate and enhancement yourself.")
    }

    static func source(_ settings: StreamSettings) -> String {
        "\(settings.height)p · " + SlipFormat.fps(Double(settings.streamFPS))
    }

    static func output(_ settings: StreamSettings, screenPixels: CGSize?) -> String {
        // The size of a window isn't known before the stream opens.
        if settings.outputResolution == .automatic, screenPixels == nil || !settings.fullscreen { return L("Auto") }
        return PictureLabels.output(settings, screenPixels: screenPixels)
    }

    static func target(_ settings: StreamSettings) -> String { SlipFormat.fps(Double(PictureLabels.targetFPS(settings))) }

    static func outputOption(_ output: OutputResolution) -> String {
        switch output {
        case .automatic: L("Auto · screen pixels")
        case .fhd: "1080p · 1920 × 1080"
        case .qhd: "1440p · 2560 × 1440"
        case .uhd: "4K · 3840 × 2160"
        }
    }

    static func hudAreas(_ count: Int) -> String {
        count == 0 ? L("Areas aren't marked") : L("Areas: %@ of %@", String(count), String(HUDRegion.limit))
    }

    static func stream(_ preset: StreamPreset) -> String {
        var settings = StreamSettings()
        preset.apply(to: &settings)
        return source(settings)
    }

    static func colour(_ mode: ColourMode) -> String {
        switch mode {
        case .automatic: L("Auto")
        case .bt1886: L("Darker shadows · BT.1886")
        case .sRGB: "sRGB"
        case .legacy709: L("Lighter shadows · BT.709")
        }
    }

    /// The complete and stream-only modes that aren't one of the profiles.
    static let extraModes: [PictureMode] = [.native] + PictureMode.streamModes + PictureMode.qhdModes

    static func title(_ mode: PictureMode) -> String {
        switch mode {
        case .native: L("PS5 picture as is")
        case .smooth: L("1080p · 30 → 60 FPS")
        case .light: L("720p · 30 → 60 FPS, light load")
        case .adaptive: L("1080p · 60 FPS, generation when needed")
        case .direct: L("1080p · 60 FPS without generation")
        case .qhdGenerated: L("1440p output · 30 → 60 FPS")
        case .qhdNative: L("1440p output · 60 FPS from the PS5")
        case .auto, .lowLatency, .balanced, .quality: mode.label
        }
    }

    /// Why the chosen enhancement won't be what draws the picture.
    static func enhancementNote(_ settings: StreamSettings, support: GraphicsSupport) -> String? {
        guard settings.upscaler == .appleML else { return nil }
        if !support.appleMLUpscaling { return L("This Mac can't run Apple ML scaling, so Sharp is used.") }
        return settings.height == 720 ? nil : L("Apple ML enlarges a 720p stream only. With this stream, Sharp is used.")
    }

    static var generationHelp: SlipHelp {
        SlipHelp(title: L("Frame generation"), text: L("The Mac draws a new frame between two frames from the PS5, so a 30 FPS game moves at 60. It adds some delay, and fast objects can show artifacts. With a 60 FPS stream on the home network it turns on only when the game repeats frames."))
    }

    static var crosshairHelp: SlipHelp {
        SlipHelp(title: L("Reduce crosshair ghosting"), text: L("Experimental. Takes the crosshair out before frames are generated, which reduces its ghosting. May add delay and artifacts around the crosshair. Works with subtitle protection on."))
    }

    static func enhancementHelp(support: GraphicsSupport) -> String {
        let text = L("How the picture is enlarged to your screen. MetalFX is Apple's scaler. Sharp uses the least of the GPU.")
        return support.appleMLUpscaling ? text + " " + L("Apple ML enlarges 720p to 1080p and falls back to Sharp when time is short.") : text
    }
}
