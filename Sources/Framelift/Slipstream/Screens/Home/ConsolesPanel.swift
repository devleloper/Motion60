// SPDX-License-Identifier: AGPL-3.0-only
import RemotePlay
import SwiftUI

/// The panel that opens under "All consoles" on Home. The pages inside draw values only.
struct ConsolesPanel: View {
    enum Page: Equatable {
        case list, cable
        case actions(consoleID: String), internet(consoleID: String), forget(consoleID: String)
    }

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var consoles: ConsoleStore
    @EnvironmentObject private var navigation: AppNavigation
    @State private var page = Page.list
    /// The list was asked to refresh; the search that runs when the panel opens stays in the background.
    @State private var refreshing = false
    let maxHeight: CGFloat
    let close: () -> Void

    var body: some View {
        ConsolesPanelFrame(maxHeight: maxHeight) {
            switch page {
            case .list:
                if refreshing { ConsolesSearching(close: close) } else { ConsolesList(facts: facts, actions: actions) }
            case .cable: ConsolesCablePage(back: { page = .list }, close: close)
            case .actions(let id):
                if let console = facts.paired.first(where: { $0.id == id }) { ConsoleActionsPage(console: console, actions: actions) }
            case .forget(let id):
                if let console = facts.paired.first(where: { $0.id == id }) { ConsoleForgetPage(console: console, actions: actions) }
            case .internet(let id):
                if let console = consoles.consoles.first(where: { $0.id == id }) {
                    ConsolesInternetScreen(account: model.psn, console: console, back: { page = .actions(consoleID: id) }, close: close, connect: { device in
                        close()
                        model.selectConsole(console)
                        model.connectOverInternet(console, deviceID: device)
                    }, openProfile: {
                        close()
                        navigation.screen = .profile
                    })
                }
            }
        }
        .slipAnimation(Slip.Motion.selection, value: page)
        .slipAnimation(Slip.Motion.selection, value: refreshing)
        // The list is fresh when it opens.
        .task { await model.discover() }
        .onChange(of: model.isDiscovering) { if !$1 { refreshing = false } }
    }

    private var facts: ConsolesFacts {
        ConsolesFacts(
            paired: consoles.consoles.map { console in
                let found = model.match(console)
                return .init(id: console.id, name: console.nickname, address: console.host,
                             status: .init(standby: found?.standby, searchedOnce: model.searchedOnce),
                             selected: console.id == model.currentConsole?.id, hasLastSettings: model.hasLastSettings(console))
            },
            found: model.unpairedDiscovered.map { .init(address: $0.address, name: $0.name, standby: $0.standby) })
    }

    private var actions: ConsolesActions {
        ConsolesActions(
            close: close,
            refresh: {
                refreshing = true
                Task { await model.discover() }
            },
            select: { id in
                with(id) { choose($0) }
                close()
            },
            showList: { page = .list }, showActions: { page = .actions(consoleID: $0) },
            connect: { id in
                with(id) { console in
                    choose(console)
                    close()
                    Task { await model.connect(console) }
                }
            },
            internet: { page = .internet(consoleID: $0) },
            wake: { id in
                with(id) { console in
                    choose(console)
                    close()
                    Task { await model.wake(console) }
                }
            },
            restoreSettings: { id in
                with(id) { model.useLastSettings($0) }
                close()
            },
            pairAgain: { id in with(id) { pair($0.host) } },
            askToForget: { page = .forget(consoleID: $0) },
            forget: { id in
                with(id) { console in
                    model.clearFailure()
                    model.removeConsole(console)
                }
                page = .list
            },
            pair: pair, showCable: { page = .cable })
    }

    private func with(_ id: String, _ action: (PairedConsole) -> Void) {
        guard !model.isBusy, let console = consoles.consoles.first(where: { $0.id == id }) else { return }
        action(console)
    }

    private func choose(_ console: PairedConsole) {
        guard console.id != model.currentConsole?.id else { return }
        model.selectConsole(console)
    }

    private func pair(_ host: String) {
        close()
        navigation.pairing = PairingRequest(host: host)
    }
}

/// Places the panel under its button; a click beside it closes it.
struct ConsolesPopover<Content: View>: View {
    @Environment(\.slipReduceMotion) private var reduceMotion
    let close: () -> Void
    /// Gets the greatest height that fits in the window.
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle()).onTapGesture(perform: close).accessibilityHidden(true)
                content(proxy.size.height - 58 - 16).padding(.leading, 22).padding(.top, 58)
                    .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
            }
        }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
    }
}

struct ConsolesPanelFrame<Content: View>: View {
    var maxHeight: CGFloat = 486
    @ViewBuilder let content: Content

    var body: some View {
        content.frame(width: 500).frame(maxHeight: maxHeight, alignment: .top).fixedSize(horizontal: false, vertical: true).slipPanel()
    }
}

/// Title line of a page: an optional way back, optional controls, and the close button.
struct ConsolesPageHeader<Trailing: View>: View {
    let title: String
    var back: (() -> Void)?
    let close: () -> Void
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 4) {
            if let back {
                Button(action: back) { SlipIconView(.back, size: 20) }
                    .buttonStyle(SlipIconButtonStyle(size: 32, tint: Slip.Palette.sub)).focusEffectDisabled()
                    .help(L("Back")).accessibilityLabel(L("Back"))
            }
            Text(title).slipText(20, .semibold).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                trailing
                Button(action: close) { SlipIconView(.close, size: 24) }
                    .buttonStyle(SlipIconButtonStyle(size: 36)).focusEffectDisabled()
                    .keyboardShortcut(.cancelAction)
                    .help(L("Close")).accessibilityLabel(L("Close"))
            }
            .offset(x: 4, y: 4)
        }
        .padding(.leading, back == nil ? 24 : 14).padding(.trailing, 16)
        .frame(height: 36).padding(.top, 14).padding(.bottom, 15)
    }
}
