// SPDX-License-Identifier: AGPL-3.0-only
import Controllers
import SwiftUI

/// The controller model in its light, with rings on the parts the open section is about. 536×355 in the design.
struct ControllerStage: View {
    let isConnected: Bool
    let hasMotion: Bool?
    let mirror: ControllerMirror?
    let isActive: Bool
    let callouts: Set<GamepadCallout>
    @ObservedObject var view: HardwareViewControl
    @State private var hovering = false
    @FocusState private var resetFocused: Bool

    var body: some View {
        ZStack {
            HardwareBackdrop(kind: .glow, strength: isConnected ? 1 : 0.45)
            HardwareView(layout: .gamepad, lamp: isConnected ? .blue : .off, mirror: mirror, callouts: callouts,
                         isActive: isActive, control: view)
        }
        .aspectRatio(536 / 355, contentMode: .fit)
        .help(hasMotion == false ? L("No motion sensor. Drag to turn the model.") : L("Drag to rotate. Double-click to reset the view."))
        .overlay(alignment: .bottomTrailing) {
            Button { view.reset() } label: { SlipIconView(.refresh, size: 16) }
                .buttonStyle(SlipIconButtonStyle(size: 30, tint: Slip.Palette.sub)).focusEffectDisabled().environment(\.padRole, nil).focused($resetFocused)
                .help(L("Reset view")).accessibilityLabel(L("Reset view"))
                .opacity(hovering || resetFocused || view.isTurned ? 1 : 0)
                .slipAnimation(Slip.Motion.press, value: hovering || resetFocused || view.isTurned)
        }
        .onHover { hovering = $0 }
    }
}
