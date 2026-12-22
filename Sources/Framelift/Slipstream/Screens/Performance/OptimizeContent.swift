// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

struct SlipSetupStep: Equatable {
    var current: Int
    var count: Int
}

/// The pages of the check: the invitation, its steps, the recommendation and the saving.
struct OptimizeContent: View {
    struct Actions {
        var start: () -> Void = {}
        var cancel: () -> Void = {}
        var close: () -> Void = {}
        var apply: () -> Void = {}
        var chooseProfile: () -> Void = {}
    }

    let phase: OptimizeModel.Phase
    let summary: OptimizeSummary
    var setupStep: SlipSetupStep?
    var canStart = true
    var actions = Actions()

    private var isIntro: Bool { phase == .intro }

    /// The stage that is reached, from 1; the invitation has none.
    private var stage: Int {
        switch phase {
        case .intro: 0
        case .scanning(let step): step.rawValue
        case .recommendation: OptimizeStep.stages - 1
        case .applying, .applied: OptimizeStep.stages
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // The text below has a fixed height, so the picture and the title stay put from step to step.
            SlipArtwork(path: "Images/phase.jpg")
                .frame(maxWidth: .infinity, maxHeight: 460)
                // It grows a little with every stage.
                .scaleEffect(1 + 0.0066 * Double(max(0, stage - 1)), anchor: .top)
                .slipAnimation(Slip.Motion.panel, value: stage)
                .padding(.top, isIntro ? 52 : 38)
            Group { if isIntro { intro } else { progress } }
                .frame(maxWidth: .infinity).padding(.horizontal, 40)
                .frame(height: isIntro ? 288 : 270, alignment: .top).padding(.top, isIntro ? -9 : -28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if isIntro, let setupStep { SlipProgressDots(index: setupStep.current - 1, count: setupStep.count).padding(.top, 37) }
        }
        .overlay(alignment: .topLeading) { if isIntro { back } }
        .background { if phase == .recommendation || phase == .applied { escape } }
        .onChange(of: title) { AccessibilityNotification.Announcement(title).post() }
    }

    private var title: String {
        switch phase {
        case .intro: L("Optimize for your Mac")
        case .scanning(let step): step.title
        case .recommendation: L("Recommended profile")
        case .applying: L("Applying settings")
        case .applied: L("Settings applied")
        }
    }

    // MARK: Start

    /// Each line sits at its own distance from the top, as drawn.
    private var intro: some View {
        ZStack(alignment: .top) {
            Text(title).font(Slip.font(32, .bold)).tracking(-0.4).foregroundStyle(Slip.Palette.white)
                .lineLimit(1).minimumScaleFactor(0.7).frame(height: 39).accessibilityAddTraits(.isHeader)
            VStack(spacing: 10) {
                Text(L("Test frame delivery and find a resolution that suits your display.")).slipText(15, .regular, Slip.Palette.sub)
                if !canStart {
                    Text(L("End the session first: the check would slow down the game.")).slipText(14, .medium, Slip.Palette.gold)
                }
            }
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 51)
            Button(action: actions.start) {
                HStack(spacing: 8) {
                    SlipIconView(.optimize, size: 17)
                    Text(L("Run optimization"))
                }
            }
            .buttonStyle(SlipPrimaryButtonStyle(minWidth: 248)).keyboardShortcut(.defaultAction).disabled(!canStart)
            .help(L("The check runs on this Mac and doesn't need the PS5."))
            .padding(.top, 174)
            Button(L("Set up later"), action: actions.close).buttonStyle(SlipLinkButtonStyle()).padding(.top, 226)
        }
        .focusEffectDisabled()
    }

    private var back: some View {
        Button(action: actions.close) { SlipIconView(.back, size: 22) }
            .buttonStyle(SlipIconButtonStyle(size: 36, tint: Slip.Palette.sub)).focusEffectDisabled().keyboardShortcut(.cancelAction)
            .help(L("Back")).accessibilityLabel(L("Back"))
            .padding(.leading, 27).padding(.top, 51)
    }

    // MARK: Check and result

    private var progress: some View {
        ZStack(alignment: .top) {
            stages.padding(.top, 7.5)
            Text(title).slipText(26, .semibold).lineLimit(1).minimumScaleFactor(0.7)
                .frame(height: 31).accessibilityAddTraits(.isHeader).padding(.top, 46)
            Text(detail).slipText(15, .medium, Slip.Palette.sub).lineLimit(1).minimumScaleFactor(0.8)
                .frame(height: 18).padding(.top, 90)
            if phase == .recommendation || phase == .applied {
                Text(summary.target).slipText(17, .semibold, Slip.Palette.ice).lineLimit(1).minimumScaleFactor(0.8)
                    .frame(height: 21).padding(.top, 125)
            }
            if phase == .recommendation, let note = summary.note {
                Text(note).slipText(13, .medium, Slip.Palette.gold).lineLimit(1).minimumScaleFactor(0.8)
                    .frame(height: 15).padding(.top, 152)
            }
            buttons.focusEffectDisabled()
        }
    }

    private var detail: String {
        switch phase {
        case .intro: ""
        case .scanning(let step): step.detail
        case .recommendation, .applied: summary.profile
        case .applying: summary.saving
        }
    }

    private var stages: some View {
        HStack(spacing: 8) {
            ForEach(1...OptimizeStep.stages, id: \.self) { item in
                Capsule().fill(item <= stage ? Slip.Palette.light : Slip.Palette.track.opacity(0.6)).frame(width: 34, height: 3)
            }
        }
        .slipAnimation(Slip.Motion.selection, value: stage)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Step %@ of %@", String(stage), String(OptimizeStep.stages)))
    }

    @ViewBuilder private var buttons: some View {
        switch phase {
        case .intro: EmptyView()
        case .scanning, .applying:
            Button(L("Cancel##check"), action: actions.cancel).buttonStyle(SlipSecondaryButtonStyle(minWidth: 160))
                .keyboardShortcut(.cancelAction).padding(.top, 169)
        case .recommendation:
            primary(L("Apply settings"), action: actions.apply)
            HStack(spacing: 6) {
                Button(L("Choose another profile"), action: actions.chooseProfile)
                SlipSeparator()
                Button(L("Check again"), action: actions.start).disabled(!canStart)
                SlipHelpButton(help: summary.help)
            }
            .buttonStyle(SlipLinkButtonStyle()).padding(.top, 225)
        case .applied: primary(L("Done"), action: actions.close)
        }
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                SlipIconView(.check, size: 17)
                Text(title)
            }
        }
        .buttonStyle(SlipPrimaryButtonStyle(minWidth: 226)).keyboardShortcut(.defaultAction).padding(.top, 176)
    }

    /// Esc leaves the result; the design has no close button there.
    private var escape: some View {
        Button(L("Close"), action: actions.close).keyboardShortcut(.cancelAction).opacity(0).focusable(false).accessibilityHidden(true)
    }
}
