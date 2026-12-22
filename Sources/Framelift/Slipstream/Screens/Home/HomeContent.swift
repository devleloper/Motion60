// SPDX-License-Identifier: AGPL-3.0-only
import Controllers
import SwiftUI

/// Home's page: the console, the controller and picture it will be played with, and the one button for it.
struct HomeContent: View {
    let facts: HomeFacts
    var actions = HomeActions()
    /// The list of consoles is open over the page and takes the keyboard.
    var isCovered = false
    /// A full-window flow lies over the page, so its picture rests.
    var isHidden = false

    private var state: HomeState { facts.state }
    private var moves: Bool { !state.isInSession && !isHidden }

    var body: some View {
        GeometryReader { proxy in
            let low = proxy.size.height < 620
            VStack(spacing: 0) {
                // The picture gives way first, so long messages and small windows keep their text. Its foot fades out behind the name.
                ConsolePicture(lamp: state.status.lamp, isDimmed: state.status.isDimmed, allowsRotation: false, isActive: moves, drifts: moves)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(x: -18)
                    .padding(.top, low ? 42 : 45).padding(.bottom, low ? -14 : -17)
                // Its own height first: a flexible frame would be cut to its share of the page.
                details.fixedSize(horizontal: false, vertical: true)
            }
            .overlay(alignment: .top) { HomeHeader(facts: facts, actions: actions) }
        }
        .disabled(isCovered).environment(\.slipCovered, isCovered)
        .slipAnimation(Slip.Motion.selection, value: state.title)
        .slipAnimation(Slip.Motion.selection, value: facts.recordingMessage)
        .onChange(of: state.title) { AccessibilityNotification.Announcement([state.title, facts.message].compactMap { $0 }.joined(separator: ". ")).post() }
    }

    private var details: some View {
        VStack(spacing: 0) {
            Text(facts.consoleName ?? L("Add your PS5")).slipText(32, .bold)
                .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.7)
                .frame(height: 39).padding(.horizontal, 32)
                .help(facts.consoleName ?? "")
                .contentTransition(.opacity)
                .accessibilityAddTraits(.isHeader)
            HomeControllerButton(controller: facts.controller, action: actions.openController).padding(.top, 4)
            HomePictureButton(picture: facts.picture, action: actions.openGraphics).padding(.top, 22)
            HomePrimaryButton(state: state, isDefault: !isCovered, action: actions.primary)
                .overlay(alignment: .trailing) {
                    if let secondary = state.secondaryAction { secondaryButton(secondary).offset(x: 50).transition(.opacity) }
                }
                .padding(.top, 29)
            footer
        }
    }

    private func secondaryButton(_ secondary: HomeState.SecondaryAction) -> some View {
        Button { actions.secondary(secondary) } label: {
            SlipIconView(secondary.icon, size: 16).foregroundStyle(Slip.Palette.ice).frame(width: 38, height: 38)
        }
        .buttonStyle(HomePillButtonStyle()).focusEffectDisabled()
        .keyboardShortcut(secondary.answersEscape && !isCovered ? .cancelAction : nil)
        .help(secondary.title).accessibilityLabel(secondary.title)
    }

    /// One line fits under the button; more of them move the page up.
    private var footer: some View {
        VStack(spacing: 8) {
            if let message = facts.message {
                Text(message).slipText(13, .regular, state.button == .failed ? Slip.Palette.red : Slip.Palette.sub).monospacedDigit()
                    .multilineTextAlignment(.center).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: 640)
            }
            if let message = facts.recordingMessage, !state.isInSession {
                HomeRecordingNotice(message: message, reveal: actions.revealRecordings, dismiss: actions.dismissRecordingMessage)
                    .padding(.top, facts.message == nil ? -4 : 0)
            }
        }
        .padding(.top, 15).padding(.bottom, 12).padding(.horizontal, 24)
        .frame(minHeight: 48, alignment: .top)
    }
}

/// Return presses it, except while something is starting: then it only says so.
private struct HomePrimaryButton: View {
    let state: HomeState
    let isDefault: Bool
    let action: (HomeState.Action) -> Void

    var body: some View {
        if state.action == .none {
            PlayButton(kind: state.button, title: state.buttonTitle) {}
                .disabled(state == .stopping)
                .allowsHitTesting(false).focusable(false).environment(\.padRole, nil)
                .accessibilityRemoveTraits(.isButton).accessibilityAddTraits(.updatesFrequently)
        } else {
            PlayButton(kind: state.button, title: state.buttonTitle) { action(state.action) }
                .keyboardShortcut(isDefault ? .defaultAction : nil)
        }
    }
}

private struct HomeControllerButton: View {
    let controller: HomeController?
    let action: () -> Void

    private var color: Color { controller == nil ? Slip.Palette.muted : Slip.Palette.sub }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                SlipIconView(.controller, size: 19).foregroundStyle(color)
                Text(controller?.name ?? L("No controller connected")).slipText(15, .medium, color).lineLimit(1).truncationMode(.middle)
                if let battery = controller?.battery { SlipBattery(level: battery.level, charging: battery.charging) }
            }
            .padding(.horizontal, 12).frame(maxWidth: 480, minHeight: 26, maxHeight: 26).fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(SlipPlainButtonStyle(radius: 8)).focusEffectDisabled()
        .help(L("Controller settings"))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(L("Controller settings"))
    }
}

private struct HomePictureButton: View {
    let picture: HomePicture
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SlipIconView(.optimize, size: 17).foregroundStyle(Slip.Palette.ice)
                Text(picture.profile).slipText(14, .semibold)
                SlipSeparator()
                Text(picture.values.joined(separator: "   ·   ")).slipText(14, .medium, Slip.Palette.sub)
                SlipIconView(.down, size: 14).foregroundStyle(Slip.Palette.ice)
            }
            .lineLimit(1)
            .padding(.horizontal, 24).frame(minWidth: 388, minHeight: 38, maxHeight: 38)
        }
        .buttonStyle(HomePillButtonStyle()).focusEffectDisabled()
        .help(L("Target picture settings. Performance shows what was measured."))
        .accessibilityLabel(L("Target picture: %@", ([picture.profile] + picture.values).joined(separator: ", ")))
        .accessibilityHint(L("Opens Graphics"))
    }
}

/// What became of the last recording, which finishes after the game window closed.
private struct HomeRecordingNotice: View {
    let message: String
    let reveal: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(SlipMessages.localized(message)).slipText(13, .regular, Slip.Palette.sub).lineLimit(1).truncationMode(.middle).help(message)
            Button(L("Show in Finder"), action: reveal).buttonStyle(SlipLinkButtonStyle(size: 13)).focusEffectDisabled().fixedSize()
            Button(action: dismiss) { SlipIconView(.close, size: 12) }
                .buttonStyle(SlipIconButtonStyle(size: 24, tint: Slip.Palette.sub)).focusEffectDisabled()
                .help(L("Close")).accessibilityLabel(L("Close"))
        }
        .frame(maxWidth: 640)
    }
}
