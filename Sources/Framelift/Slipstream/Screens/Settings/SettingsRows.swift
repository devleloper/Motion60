// SPDX-License-Identifier: AGPL-3.0-only
// Rows only Settings needs; everything else comes from the foundation.
import SwiftUI

/// The settings beyond the pane's main rows, behind one quiet line.
struct SettingsMore<Rows: View>: View {
    @Environment(\.slipReduceMotion) private var reduceMotion
    /// Open from the start when something inside needs attention.
    @State var open = false
    @ViewBuilder var rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(Slip.Motion.resolved(Slip.Motion.panel, reduce: reduceMotion)) { open.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Text(L("More options"))
                    SlipIconView(.down, size: 13).rotationEffect(.degrees(open ? 180 : 0))
                }
            }
            .buttonStyle(SlipLinkButtonStyle()).focusEffectDisabled()
            .accessibilityValue(open ? L("Shown") : L("Hidden"))
            .padding(.leading, -8).padding(.top, 14).padding(.bottom, 6)
            if open { SlipRows { rows }.transition(.opacity) }
        }
    }
}

/// A slider on the right of its title.
struct SettingsSliderRow: View {
    let title: String
    var help: SlipHelp? = nil
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let text: String

    var body: some View {
        SlipRow(title: title, help: help, trailingInset: 0) {
            SlipSlider(label: title, value: $value, range: range, step: step, text: text, width: 200, valueWidth: 85, valueColor: Slip.Palette.white)
                .frame(maxWidth: 285)
        }
    }
}

/// An error under the row it belongs to.
struct SettingsError: View {
    let text: String
    var body: some View {
        Text(text).slipText(14, .regular, Slip.Palette.red)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10).textSelection(.enabled)
    }
}
