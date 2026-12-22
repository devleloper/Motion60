// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// The line at the top of Home: the list of consoles, what the console is doing, and the network to it.
struct HomeHeader: View {
    let facts: HomeFacts
    let actions: HomeActions

    var body: some View {
        ZStack(alignment: .top) {
            status.frame(height: 26).padding(.top, 17).padding(.horizontal, 185)
            HStack(alignment: .top) {
                if facts.state.canChooseConsole { consoles.padding(.top, 14).transition(.opacity) }
                Spacer(minLength: 0)
                if let network = facts.network { HomeNetworkButton(network: network, action: actions.openNetwork).padding(.top, 16) }
            }
            .padding(.leading, 22).padding(.trailing, 21)
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            Circle().fill(facts.state.status.color).frame(width: 7, height: 7)
            Text(facts.state.title).slipText(14, .medium, Slip.Palette.sub).lineLimit(1).truncationMode(.middle)
                .help(facts.state.title).contentTransition(.opacity)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var consoles: some View {
        Button(action: actions.openConsoles) {
            HStack(spacing: 14) {
                Text(L("All consoles")).slipText(15)
                SlipIconView(.down, size: 14).foregroundStyle(Slip.Palette.ice)
            }
            .padding(.horizontal, 17).frame(height: 36)
        }
        .buttonStyle(HomePillButtonStyle()).focusEffectDisabled()
        .help(L("Choose or add a console"))
        .accessibilityHint(L("Choose or add a console"))
    }
}

private struct HomeNetworkButton: View {
    let network: HomeNetwork
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if network == .ethernet {
                    Image(systemName: "cable.connector").font(.system(size: 15)).foregroundStyle(Slip.Palette.ice).frame(width: 16, height: 16)
                } else {
                    SlipIconView(.network, size: 16).foregroundStyle(Slip.Palette.ice)
                }
                Text(network.label).slipText(13, .medium, Slip.Palette.sub)
            }
            .frame(minWidth: 88, minHeight: 28, maxHeight: 28)
        }
        .buttonStyle(SlipPlainButtonStyle(radius: 8)).focusEffectDisabled()
        .help(L("The network between your Mac and PS5"))
        .accessibilityLabel(L("Network"))
        .accessibilityValue(network.label)
        .accessibilityHint(L("Opens network settings"))
    }
}

/// The page's quiet capsules: the list of consoles, the picture settings and the round button beside Play.
struct HomePillButtonStyle: ButtonStyle {
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        SlipButtonChrome(pressed: configuration.isPressed) { hovering, pressed in
            configuration.label
                .modifier(SlipControlFill(shape: Capsule(), fill: pressed ? Slip.Palette.lifted : hovering ? Slip.Palette.raised : Slip.Palette.shade))
                .overlay { if contrast == .increased { Capsule().strokeBorder(Slip.Palette.border, lineWidth: 1) } }
                .overlay { SlipFocusRing(shape: Capsule()) }
                .contentShape(Capsule())
        }
    }
}

extension HomeState.Status {
    var color: Color {
        switch self {
        case .online: Slip.Palette.green
        case .rest, .busy: Slip.Palette.gold
        case .offline, .failed: Slip.Palette.red
        case .unknown: Slip.Palette.muted
        }
    }

    var lamp: HardwareLamp {
        switch self {
        case .online, .busy: .blue
        case .rest: .amber
        case .failed: .red
        case .offline, .unknown: .off
        }
    }

    /// The picture is at full strength only for a console that is on or starting.
    var isDimmed: Bool {
        switch self {
        case .online, .busy: false
        case .rest, .failed, .offline, .unknown: true
        }
    }
}
