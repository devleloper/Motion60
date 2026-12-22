// SPDX-License-Identifier: AGPL-3.0-only
import Controllers
import RemotePlay
import SwiftUI

/// The Controller screen without the app behind it: the model above, what can be set below.
struct ControllerContent: View {
    let summary: ControllerSummary
    var hasMotion: Bool?
    /// The controller gets the standard effects although the full ones are chosen.
    var usesFallbackEffects = false
    var mirror: ControllerMirror?
    var showsModel = true
    @ObservedObject var view: HardwareViewControl
    @Binding var section: ControllerSection
    @Binding var settings: InputSettings
    let pairAnother: () -> Void

    var body: some View {
        SlipPage(title: summary.name, subtitle: summary.caption) {
            SlipAvailability(facts: summary.facts, color: summary.isConnected ? Slip.Palette.green : Slip.Palette.muted)
                .fixedSize().padding(.trailing, 16).offset(y: -1.5)
        } content: {
            VStack(spacing: 0) {
                ControllerStage(isConnected: summary.isConnected, hasMotion: hasMotion, mirror: mirror, isActive: showsModel,
                                callouts: section.callouts, view: view)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.top, -11).padding(.bottom, 4)
                VStack(spacing: 0) {
                SlipSegmented(label: L("Controller settings"), segments: ControllerSection.allCases.map { .init(value: $0, title: $0.title) }, selection: $section)
                detail.frame(maxWidth: .infinity, alignment: .topLeading).frame(height: 122, alignment: .top)
                    .id(section).transition(.opacity)
                }
                .slipCard(vertical: 12)
                .padding(.bottom, 24)
                footer.frame(height: 26).padding(.bottom, 33)
            }
            .slipAnimation(Slip.Motion.selection, value: section)
        }
    }

    @ViewBuilder private var detail: some View {
        switch section {
        case .vibration:
            ControllerEffectDetail(title: section.title, text: L("Adjust the vibration in both grips."), remembered: settings.lastVibration,
                                   level: $settings.vibration)
        case .triggers:
            ControllerEffectDetail(title: section.title, text: summary.hasAdaptiveTriggers ? L("Adjust resistance on L2 and R2.") : L("The connected controller has no adaptive triggers."),
                                   remembered: settings.lastTriggers, level: $settings.triggers)
        case .touchpad:
            ControllerTouchpadDetail(mode: $settings.touchpad)
        case .mapping:
            ControllerMappingDetail(mapping: $settings.mapping)
        }
    }

    private var footer: some View {
        HStack(spacing: 20) {
            Button(summary.isConnected ? L("Pair another controller") : L("Connect DualSense"), action: pairAnother)
            if section == .vibration || section == .triggers { ControllerEffectsMenu(feedback: $settings.feedback, usesFallback: usesFallbackEffects) }
            Spacer(minLength: 0)
            Button(L("Same as on the PS5")) { settings.matchConsole() }.disabled(settings.matchesConsole)
                .help(L("Full vibration and triggers, touches and swipes, the usual buttons. Your own layout stays saved."))
        }
        .buttonStyle(SlipLinkButtonStyle()).focusEffectDisabled()
        // The links' own margins, so their text lines up with the rest.
        .padding(.leading, -6).padding(.trailing, -5)
    }
}
