// SPDX-License-Identifier: AGPL-3.0-only
import Controllers
import Network
import RemotePlay
import SwiftUI

/// Home, connected to the app. `HomeContent` draws it.
struct HomeScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var consoles: ConsoleStore
    @EnvironmentObject private var coordinator: StreamCoordinator
    @EnvironmentObject private var input: InputManager
    @EnvironmentObject private var navigation: AppNavigation
    @State private var windowDisplay: UInt32?
    @State private var network: HomeNetwork?

    var body: some View {
        let state = model.homeState
        let choosing = navigation.showsConsoles && state.canChooseConsole
        HomeContent(facts: facts(state), actions: actions, isCovered: choosing, isHidden: navigation.covered)
            .accessibilityHidden(choosing)
            .overlay {
                if choosing {
                    ConsolesPopover(close: closeConsoles) { maxHeight in ConsolesPanel(maxHeight: maxHeight, close: closeConsoles) }
                }
            }
            .slipAnimation(Slip.Motion.panel, value: choosing)
            .background { WindowDisplayReader(display: $windowDisplay) }
            .onChange(of: state.canChooseConsole) { if !$1 { closeConsoles() } }
            .onDisappear(perform: closeConsoles)
            .task(id: host) {
                readNetwork()
                for await _ in NWPathMonitor() { readNetwork() }
            }
            // The Mac can move to another Wi-Fi band without its network changing.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in readNetwork() }
    }

    private var host: String? { model.currentConsole?.host }

    private func readNetwork() { network = host.flatMap { HomeNetwork(SystemReport.consoleLink(host: $0)) } }

    private func closeConsoles() { navigation.showsConsoles = false }

    private func facts(_ state: HomeState) -> HomeFacts {
        let settings = model.effectiveSettings
        let display = HomeDisplay.target(settings, displays: model.displays, windowDisplay: windowDisplay)
        return HomeFacts(
            state: state, consoleName: model.currentConsole?.nickname, controller: HomeController(input.controllerStatus),
            picture: HomePicture(settings, screenPixels: HomeDisplay.pixels(of: display)), network: network,
            recordingMessage: coordinator.recordingMessage)
    }

    private var actions: HomeActions {
        HomeActions(
            primary: perform, secondary: perform,
            openConsoles: { navigation.showsConsoles = true },
            openController: { navigation.screen = .controller },
            openGraphics: { navigation.screen = .graphics },
            openNetwork: { navigation.open(.network) },
            revealRecordings: model.revealRecordings,
            dismissRecordingMessage: coordinator.dismissRecordingMessage)
    }

    private func perform(_ action: HomeState.Action) {
        // The state can have moved on since the button was drawn; a stale click must not start a second action.
        guard action == model.homeState.action else { return }
        switch action {
        case .addConsole: navigation.pairing = PairingRequest(host: model.unpairedDiscovered.first?.address ?? "")
        case .play:
            guard let console = model.currentConsole else { return }
            Task { await model.connect(console) }
        case .returnToGame: coordinator.showStreamWindow()
        case .retry: model.retryConnection()
        case .none: break
        }
    }

    private func perform(_ action: HomeState.SecondaryAction) {
        switch action {
        case .cancel: model.cancelConnection()
        case .dismissFailure: model.errorAlert = nil
        case .disconnect: coordinator.stop()
        }
    }
}
