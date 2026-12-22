// SPDX-License-Identifier: AGPL-3.0-only
// What each part of the controller offers, below the sections.
import Controllers
import RemotePlay
import SwiftUI

/// The line about the open section, with its switch or link on the right.
private struct DetailHeader<Trailing: View>: View {
    let text: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 16) {
            Text(text).slipText(15, .medium, Slip.Palette.sub).lineLimit(2).minimumScaleFactor(0.9)
            Spacer(minLength: 0)
            trailing
        }
        .frame(height: 21).padding(.top, 25).padding(.leading, 2).padding(.trailing, 10)
    }
}

/// Vibration or the triggers: off, or one of three limits on what the PS5 sends.
struct ControllerEffectDetail: View {
    let title: String
    let text: String
    /// The strength before the effect was switched off.
    let remembered: ControllerEffectIntensity
    @Binding var level: ControllerEffectIntensity

    var body: some View {
        VStack(spacing: 0) {
            DetailHeader(text: text) {
                Toggle(title, isOn: Binding(get: { level != .off }, set: { level = $0 ? remembered : .off }))
                    .toggleStyle(SlipSwitchStyle()).labelsHidden()
            }
            HStack(spacing: 4) {
                Text(L("Intensity")).slipText(15).lineLimit(1)
                SlipHelpButton(help: SlipHelp(title: L("Intensity"), text: L("Limits the effects the PS5 sends: to a third, to half, or not at all. The controller settings on the PS5 still apply.")))
                Spacer(minLength: 16)
                SlipSlider(label: L("Intensity"), value: percent, range: 0...100, step: 1, text: SlipFormat.percent(percent.wrappedValue / 100),
                           stops: ControllerEffectIntensity.limits.map(\.percent), width: 410, valueWidth: 78)
                    .frame(maxWidth: 488).disabled(level == .off)
            }
            .frame(height: 36).padding(.top, 28).padding(.leading, 2).padding(.trailing, 13)
        }
    }

    private var percent: Binding<Double> {
        Binding(get: { (level == .off ? remembered : level).percent },
                set: { new in if let limit = ControllerEffectIntensity.limits.first(where: { $0.percent == new }) { level = limit } })
    }
}

/// How the effects reach the controller, as a quiet menu beside the links.
struct ControllerEffectsMenu: View {
    @Binding var feedback: DualSenseFeedbackMode
    var usesFallback = false

    private var current: String { usesFallback ? L("Standard for now") : feedback.shortTitle }
    private var help: String {
        usesFallback ? L("The full effects aren't available right now. Leave one DualSense connected, then connect it again.")
            : L("Full sends every effect of the game, as on the PS5. Choose Standard if the vibration breaks up over Bluetooth.")
    }

    var body: some View {
        Menu {
            Picker(L("Effects"), selection: Binding(get: { feedback.usesRawHID ? .automatic : .compatible }, set: { feedback = $0 })) {
                ForEach([DualSenseFeedbackMode.automatic, .compatible]) { Text($0.shortTitle).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: { SlipMenuLabel(title: L("Effects: %@", current)) }
            .menuStyle(.button).menuIndicator(.hidden).fixedSize()
            .help(help)
            .accessibilityLabel(L("Effects")).accessibilityValue(current).accessibilityHint(usesFallback ? help : "")
    }
}

struct ControllerTouchpadDetail: View {
    @Binding var mode: TouchpadMode

    var body: some View {
        VStack(spacing: 0) {
            DetailHeader(text: L("Choose what the touchpad sends to the PS5.")) {}
            SlipSegmented(label: L("Touchpad"),
                          segments: [.init(value: .clickOnly, title: L("Click")),
                                     .init(value: .touchAndClick, title: L("Click, touch and swipes"),
                                           help: L("Sends the position of your fingers to the PS5 for games that use swipes."))],
                          selection: $mode)
                .padding(.top, 24)
        }
    }
}

/// The usual buttons, Cross and Circle swapped, or any mapping made in the editor.
struct ControllerMappingDetail: View {
    @Binding var mapping: ControllerMapping
    @State private var editing = false
    @State private var confirmsSwap = false

    var body: some View {
        VStack(spacing: 0) {
            DetailHeader(text: L("Choose a layout for the action buttons.")) {
                if mapping.layout == .custom {
                    Button(L("Edit layout…")) { editing = true }.buttonStyle(SlipLinkButtonStyle()).focusEffectDisabled().padding(.trailing, -8)
                }
            }
            SlipSegmented(label: L("Button mapping"),
                          segments: [.init(value: .standard, title: L("Default layout")), .init(value: .swapped, title: L("Swap X / O")),
                                     .init(value: .custom, title: L("Custom layout"))],
                          selection: Binding(get: { mapping.layout }, set: choose))
                .padding(.top, 24)
        }
        .sheet(isPresented: $editing) {
            ControllerMappingEditor(mapping: $mapping, done: { editing = false }).frame(width: 480).slipRootEnvironment()
        }
        .alert(L("Replace your layout?"), isPresented: $confirmsSwap) {
            Button(L("Replace"), role: .destructive) { mapping = .swappedCrossAndCircle }
            Button(L("Cancel"), role: .cancel) {}
        } message: { Text(L("Your own button layout will be lost.")) }
    }

    private func choose(_ layout: ControllerMapping.Layout) {
        switch layout {
        case .standard:
            // The own mapping stays saved for "Custom".
            mapping.enabled = false
        case .swapped:
            if mapping.isCustomized, !mapping.onlySwapsCrossAndCircle { confirmsSwap = true } else { mapping = .swappedCrossAndCircle }
        case .custom:
            if mapping.isCustomized { mapping.enabled = true }
            // Nothing of the user's own to switch to yet.
            if mapping.layout != .custom { editing = true }
        }
    }
}

/// Every button and what it sends.
struct ControllerMappingEditor: View {
    @Binding var mapping: ControllerMapping
    var listHeight: CGFloat = 330
    let done: () -> Void
    @State private var confirmsReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("Custom button layout")).slipText(20, .semibold).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(spacing: 0) { ForEach(ControllerMapping.sources) { row($0) } }.padding(.trailing, 6)
            }
            .frame(height: listHeight)
            Text(L("The PS button, sticks, touch positions and motion stay unchanged."))
                .slipText(13, .regular, Slip.Palette.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 4) {
                Group {
                    Button(L("Swap X / O")) { mapping.swapCrossAndCircle() }
                    Button(L("Reset mapping")) { confirmsReset = true }.disabled(!mapping.isCustomized)
                }
                .buttonStyle(SlipLinkButtonStyle())
                Spacer(minLength: 8)
                Button(L("Done"), action: done).buttonStyle(SlipPrimaryButtonStyle(minWidth: 110)).keyboardShortcut(.defaultAction)
            }
            .focusEffectDisabled().padding(.leading, -8)
        }
        .padding(24)
        .slipSheetGlass()
        .alert(L("Reset mapping"), isPresented: $confirmsReset) {
            Button(L("Reset mapping"), role: .destructive) { mapping = ControllerMapping() }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("Your own button layout will be lost."))
        }
    }

    private func row(_ source: ControllerMapping.Control) -> some View {
        let target = mapping[source], value = target.localizedTitle
        return SlipRow(title: source.localizedTitle, height: 46) {
            Menu {
                Picker(source.localizedTitle, selection: Binding(get: { mapping[source] }, set: { mapping.assign($0, to: source) })) {
                    ForEach(ControllerMapping.Control.allCases) { control in
                        Text(control.consoleRole.map { "\(control.localizedTitle) · \($0)" } ?? control.localizedTitle).tag(control)
                    }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                SlipDisclosureValue(value: value, color: target == source ? Slip.Palette.sub : Slip.Palette.ice)
            }
            .menuStyle(.button).buttonStyle(SlipPlainButtonStyle(radius: 6)).menuIndicator(.hidden).fixedSize()
            .focusEffectDisabled()
            .accessibilityLabel(source.localizedTitle)
            .accessibilityValue(value)
        }
    }
}
