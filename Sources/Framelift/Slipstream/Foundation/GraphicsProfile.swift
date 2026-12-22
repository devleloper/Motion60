// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import RemotePlay
import Presentation

/// The five picture profiles of the design. Four are the app's measured picture modes; Custom is anything else.
enum GraphicsProfile: String, CaseIterable, Identifiable {
    case auto, smooth, quality, lowLatency, custom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: L("Auto")
        case .smooth: L("Smooth")
        case .quality: L("Quality")
        case .lowLatency: L("Low latency")
        case .custom: L("Custom")
        }
    }

    var mode: PictureMode? {
        switch self {
        case .auto: .auto
        case .smooth: .balanced
        case .quality: .quality
        case .lowLatency: .lowLatency
        case .custom: nil
        }
    }

    /// `settings` with this profile's picture; Custom keeps them. The network, display, audio and overlay choices
    /// and the window mode stay as they are.
    func applied(to settings: StreamSettings) -> StreamSettings {
        guard let mode else { return settings }
        var result = settings
        mode.apply(to: &result)
        result.fullscreen = settings.fullscreen
        return result
    }

    static func matching(_ settings: StreamSettings) -> GraphicsProfile {
        allCases.first { profile in
            profile.mode.map { PictureMode.matching(settings, among: [$0]) != nil } ?? false
        } ?? .custom
    }
}

/// Short names for the picture settings, shared by Home, Graphics and the stream controls. These are what is asked
/// for, never a measurement.
enum PictureLabels {
    /// "1440p", or the output in pixels of a screen whose height has no common name.
    static func output(_ settings: StreamSettings, screenPixels: CGSize?) -> String {
        let height = settings.outputResolution.pixels?.height ?? screenPixels.map { fitted($0).height }
        guard let height else { return L("Screen size") }
        return Self.height(height)
    }

    /// Some 4K screens are a few lines taller than 2160.
    static func height(_ height: CGFloat) -> String {
        let lines = Int(height.rounded())
        return (2160..<2170).contains(lines) ? "4K" : "\(lines)p"
    }

    /// The 16:9 picture that fits in the screen.
    static func fitted(_ screen: CGSize) -> CGSize {
        let width = min(screen.width, screen.height * 16 / 9)
        return CGSize(width: width.rounded(), height: (width * 9 / 16).rounded())
    }

    static func upscaler(_ upscaler: Upscaler) -> String {
        switch upscaler {
        case .sharp: "Sharp"
        case .metalFX: "MetalFX"
        case .appleML: "Apple ML"
        }
    }

    /// The rate the settings aim at: generation brings a 30 FPS stream to 60.
    static func targetFPS(_ settings: StreamSettings) -> Int {
        settings.generateFrames ? 60 : Int(settings.streamFPS)
    }
}
