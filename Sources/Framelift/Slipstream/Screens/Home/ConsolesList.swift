// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

struct ConsolesFacts: Equatable {
    enum Status: Equatable {
        case on, rest, searching, notFound

        init(standby: Bool?, searchedOnce: Bool) {
            self = standby.map { $0 ? .rest : .on } ?? (searchedOnce ? .notFound : .searching)
        }

        var label: String {
            switch self {
            case .on: L("Turned on")
            case .rest: L("Rest mode")
            case .searching: L("Searching…")
            case .notFound: L("Not found on this network")
            }
        }

        var color: Color {
            switch self {
            case .on: Slip.Palette.green
            case .rest: Slip.Palette.gold
            case .searching, .notFound: Slip.Palette.muted
            }
        }
    }

    struct Paired: Equatable, Identifiable {
        var id: String
        var name: String
        var address: String
        var status: Status
        var selected = false
        var hasLastSettings = false
    }

    struct Found: Equatable, Identifiable {
        var address: String
        var name: String
        var standby: Bool
        var id: String { address }
    }

    var paired: [Paired] = []
    var found: [Found] = []
}

struct ConsolesActions {
    var close: () -> Void = {}
    var refresh: () -> Void = {}
    var select: (String) -> Void = { _ in }
    var showList: () -> Void = {}
    var showActions: (String) -> Void = { _ in }
    var connect: (String) -> Void = { _ in }
    var internet: (String) -> Void = { _ in }
    var wake: (String) -> Void = { _ in }
    var restoreSettings: (String) -> Void = { _ in }
    var pairAgain: (String) -> Void = { _ in }
    var askToForget: (String) -> Void = { _ in }
    var forget: (String) -> Void = { _ in }
    /// Starts pairing for an address; empty asks for one.
    var pair: (String) -> Void = { _ in }
    var showCable: () -> Void = {}
}

/// Paired consoles, the ones found nearby, and adding one.
struct ConsolesList: View {
    let facts: ConsolesFacts
    var actions = ConsolesActions()
    @FocusState private var focus: String?

    var body: some View {
        VStack(spacing: 0) {
            ConsolesPageHeader(title: L("All consoles"), close: actions.close) {}
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }
            }
            SlipLine()
            HStack {
                Button(action: actions.refresh) {
                    HStack(spacing: 8) {
                        SlipIconView(.refresh, size: 24).foregroundStyle(Slip.Palette.white)
                        Text(L("Refresh list")).slipText(15, .medium, Slip.Palette.ice)
                    }
                    .padding(.leading, 4).padding(.trailing, 8).frame(height: 38)
                }
                .buttonStyle(SlipPlainButtonStyle(radius: 8)).focusEffectDisabled()
                Spacer(minLength: 8)
                Button(L("Add console")) { actions.pair("") }
                    .buttonStyle(SlipPrimaryButtonStyle(minWidth: 184, height: 38)).focusEffectDisabled()
            }
            .padding(.leading, 16).padding(.trailing, 22).frame(height: 72)
        }
        // The page behind is out of reach, so Tab starts here.
        .onAppear { focus = (facts.paired.first(where: \.selected) ?? facts.paired.first)?.id }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 7) {
            if facts.paired.isEmpty { empty }
            ForEach(facts.paired) { PairedConsoleRow(console: $0, actions: actions, focus: $focus) }
            if !facts.found.isEmpty {
                SlipCaption(text: L("Found on this network")).padding(.leading, 16).padding(.top, 8).accessibilityAddTraits(.isHeader)
                ForEach(facts.found) { foundRow($0) }
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 13)
        .frame(maxWidth: .infinity, minHeight: 146, alignment: .top)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Text(L("No console is paired yet. Turn on your PS5 and add it.")).slipText(15, .medium, Slip.Palette.sub)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button(L("Connect by cable"), action: actions.showCable).buttonStyle(SlipLinkButtonStyle(size: 14)).focusEffectDisabled()
        }
        .padding(.horizontal, 24).frame(maxWidth: .infinity, minHeight: facts.found.isEmpty ? 133 : 80)
    }

    private func foundRow(_ console: ConsolesFacts.Found) -> some View {
        HStack(spacing: 12) {
            ConsoleRowLabel(name: console.name, status: .init(standby: console.standby, searchedOnce: true))
            Button(L("Pair…")) { actions.pair(console.address) }
                .buttonStyle(SlipSecondaryButtonStyle(height: 34)).focusEffectDisabled()
                .accessibilityLabel(L("Pair %@", console.name))
        }
        .padding(.trailing, 8)
        .help(console.address)
    }
}

/// The list while it is searched again.
struct ConsolesSearching: View {
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ConsolesPageHeader(title: L("All consoles"), close: close) {}
            Text(L("Searching for consoles…")).slipText(16, .medium, Slip.Palette.sub).padding(.top, 66)
                .accessibilityAddTraits(.updatesFrequently)
        }
        .frame(height: 284, alignment: .top)
    }
}

private struct ConsoleRowLabel: View {
    let name: String
    let status: ConsolesFacts.Status

    var body: some View {
        HStack(spacing: 14) {
            SlipStatusDot(color: status.color)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).slipText(16, .semibold).truncationMode(.middle)
                Text(status.label).slipText(14, .regular, Slip.Palette.sub)
            }
            .lineLimit(1).padding(.bottom, 2)
            Spacer(minLength: 0)
        }
        .padding(.leading, 16).frame(height: 63)
        .accessibilityElement(children: .combine)
    }
}

/// One paired console: pressing it chooses it, the dots lead to what else can be done with it.
private struct PairedConsoleRow: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let console: ConsolesFacts.Paired
    let actions: ConsolesActions
    let focus: FocusState<String?>.Binding

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Slip.Radius.button, style: .continuous) }

    var body: some View {
        Button { actions.select(console.id) } label: {
            HStack(spacing: 12) {
                ConsoleRowLabel(name: console.name, status: console.status)
                if console.selected { SlipIconView(.check, size: 24).foregroundStyle(Slip.Palette.white).offset(y: 2) }
            }
            .padding(.trailing, 50)
            .modifier(SlipSelection(selected: console.selected, shape: shape))
            .overlay { if console.selected, contrast == .increased { shape.strokeBorder(Slip.Palette.ice, lineWidth: 1) } }
        }
        .buttonStyle(SlipPlainButtonStyle(radius: Slip.Radius.button)).focusEffectDisabled().focused(focus, equals: console.id)
        .help(console.address)
        .contextMenu { ConsoleMenuItems(console: console, actions: actions) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(console.selected ? [.isButton, .isSelected] : .isButton)
        .overlay(alignment: .trailing) {
            Button { actions.showActions(console.id) } label: { ConsoleDots() }
                .buttonStyle(SlipIconButtonStyle(size: 42, height: 40, tint: Slip.Palette.sub)).focusEffectDisabled()
                .padding(.trailing, 7)
                .help(L("More actions")).accessibilityLabel(L("More actions for %@", console.name))
        }
    }
}

private struct ConsoleDots: View {
    var body: some View {
        HStack(spacing: 3.5) { ForEach(0..<3, id: \.self) { _ in Circle().frame(width: 4.5, height: 4.5) } }
    }
}

/// What the design's page doesn't show, in its dots menu and in the row's context menu.
private struct ConsoleMenuItems: View {
    let console: ConsolesFacts.Paired
    let actions: ConsolesActions

    var body: some View {
        Button(L("Over the internet…")) { actions.internet(console.id) }
        Button(L("Wake only")) { actions.wake(console.id) }.disabled(console.status == .on)
        if console.hasLastSettings { Button(L("Restore last picture settings")) { actions.restoreSettings(console.id) } }
        Button(L("Connect by cable")) { actions.showCable() }
        Divider()
        Button(L("Forget console…"), role: .destructive) { actions.askToForget(console.id) }
    }
}

struct ConsoleActionsPage: View {
    let console: ConsolesFacts.Paired
    var actions = ConsolesActions()
    @FocusState private var focusesPlay: Bool

    var body: some View {
        VStack(spacing: 0) {
            ConsolesPageHeader(title: console.name, close: actions.close) {
                Menu { ConsoleMenuItems(console: console, actions: actions) } label: { ConsoleDots() }
                    .menuStyle(.button).buttonStyle(SlipIconButtonStyle(size: 36, tint: Slip.Palette.sub)).menuIndicator(.hidden).fixedSize()
                    .focusEffectDisabled()
                    .help(L("More actions")).accessibilityLabel(L("More actions for %@", console.name))
            }
            Button(console.status == .on ? L("Play") : L("Wake and play")) { actions.connect(console.id) }
                .buttonStyle(SlipPrimaryButtonStyle(minWidth: 248, height: 40)).focusEffectDisabled()
                .keyboardShortcut(.defaultAction).focused($focusesPlay)
                .padding(.top, 18)
            VStack(spacing: 12) {
                Button(L("Pair again")) { actions.pairAgain(console.id) }
                Button(L("Back to consoles"), action: actions.showList)
            }
            .buttonStyle(SlipLinkButtonStyle(size: 14)).focusEffectDisabled()
            .padding(.top, 18)
        }
        .frame(height: 235, alignment: .top)
        .onAppear { focusesPlay = true }
    }
}

struct ConsoleForgetPage: View {
    let console: ConsolesFacts.Paired
    var actions = ConsolesActions()

    var body: some View {
        VStack(spacing: 0) {
            ConsolesPageHeader(title: L("Forget “%@”?", console.name), close: actions.close) {}
            Text(L("Its keys are deleted from this Mac. To use it again you need a new code from the PS5."))
                .slipText(15, .regular, Slip.Palette.sub).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24)
            Button(L("Forget console")) { actions.forget(console.id) }
                .buttonStyle(SlipSecondaryButtonStyle(role: .danger, minWidth: 248, height: 40)).focusEffectDisabled()
                .padding(.top, 24)
            Button(L("Cancel")) { actions.showActions(console.id) }
                .buttonStyle(SlipLinkButtonStyle(size: 14)).focusEffectDisabled()
                .padding(.top, 12).padding(.bottom, 24)
        }
    }
}
