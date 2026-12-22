// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// Eight slots drawn over one real text field, so typing, pasting, deleting and VoiceOver work as in any field.
struct PairingCodeField: View {
    let code: String
    var failed = false
    /// Takes the field's new text and returns the code the owner made of it.
    let edit: (String) -> String
    /// What the field itself holds. It is corrected when it contains more than the code.
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            HStack(spacing: 8) {
                ForEach(0..<PairingCode.length, id: \.self) { index in
                    slot(index).padding(.leading, index == PairingCode.length / 2 ? 14 : 0)
                }
            }
            .accessibilityHidden(true)
            TextField("", text: $text)
                .textFieldStyle(.plain).labelsHidden().autocorrectionDisabled()
                .font(Slip.font(20)).foregroundStyle(.clear).focused($focused).focusEffectDisabled()
                .frame(width: 374, height: 44)
                // Invisible, but still clickable and in the accessibility tree.
                .opacity(0.02)
                .accessibilityLabel(L("Pairing code, 8 digits"))
                .accessibilityValue(code)
        }
        .opacity(enabled ? 1 : 0.6)
        .onAppear {
            text = code
            focused = true
        }
        .onChange(of: text) { _, next in
            // Corrected also when the code stayed as it was, or the field would keep the dropped characters.
            let accepted = edit(next)
            if accepted != next { text = accepted }
        }
        .onChange(of: code) { _, code in
            if text != code { text = code }
            // "Enter a new code" empties the boxes to type into them.
            if code.isEmpty { focused = true }
        }
        .onChange(of: enabled) { _, enabled in if enabled { focused = true } }
    }

    private func slot(_ index: Int) -> some View {
        let digits = Array(code)
        // The box the next digit goes to; the last one stays marked when the code is full.
        let current = focused && enabled && !failed && index == min(digits.count, PairingCode.length - 1)
        let shape = RoundedRectangle(cornerRadius: Slip.Radius.segment, style: .continuous)
        return Color.clear.modifier(SlipControlFill(shape: shape, fill: Slip.Palette.raised, interactive: false))
            .overlay {
                if failed || current || contrast == .increased {
                    shape.strokeBorder(failed ? Slip.Palette.red : current ? Slip.Palette.light : Slip.Palette.sub,
                                       lineWidth: contrast == .increased ? 2 : 1)
                }
            }
            .overlay {
                if index < digits.count {
                    Text(String(digits[index])).slipText(20, .semibold).monospacedDigit()
                } else if current {
                    RoundedRectangle(cornerRadius: 1).fill(Slip.Palette.ice).frame(width: 2, height: 20)
                }
            }
            .frame(width: 38, height: 44)
    }
}
