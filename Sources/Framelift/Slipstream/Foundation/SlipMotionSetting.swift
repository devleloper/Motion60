// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// Reduce Motion: the system setting, or the app's own switch in Settings › General.
enum SlipMotionSetting {
    static let defaultsKey = "slipstream.reduceMotion.v1"
}

private struct SlipReduceMotionKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// True when either the system or the app asks for less motion. Set once at the root of a view tree.
    var slipReduceMotion: Bool {
        get { self[SlipReduceMotionKey.self] }
        set { self[SlipReduceMotionKey.self] = newValue }
    }
}

/// Resolves the system and app settings into `slipReduceMotion`.
struct SlipRootEnvironment: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var system
    @AppStorage(SlipMotionSetting.defaultsKey) private var app = false

    func body(content: Content) -> some View {
        content
            .environment(\.slipReduceMotion, system || app)
            .environment(\.locale, Localizer.current.locale)
            .tint(Slip.Palette.active)
    }
}

extension View {
    func slipRootEnvironment() -> some View { modifier(SlipRootEnvironment()) }

    /// Animates `value` with the design's timing, or a short dissolve under Reduce Motion.
    func slipAnimation<V: Equatable>(_ animation: Animation, value: V) -> some View {
        modifier(SlipAnimation(animation: animation, value: value))
    }
}

private struct SlipAnimation<V: Equatable>: ViewModifier {
    @Environment(\.slipReduceMotion) private var reduce
    let animation: Animation
    let value: V

    func body(content: Content) -> some View {
        content.animation(Slip.Motion.resolved(animation, reduce: reduce), value: value)
    }
}
