// SPDX-License-Identifier: AGPL-3.0-only
import RemotePlay
import SwiftUI

/// The main window: the sidebar with a screen beside it, or a flow that covers both.
struct MainView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: AppNavigation
    @EnvironmentObject private var language: LanguageStore
    @Environment(\.openWindow) private var openWindow

    /// A connection failure that arrived while Home, which normally shows it, was not on screen.
    @State private var failureAwayFromHome: UUID?
    @State private var windowDisplay: UInt32?

    var body: some View {
        MainContent(display: display) {
            switch navigation.screen {
            case .home: HomeScreen()
            case .graphics: GraphicsScreen()
            case .performance: PerformanceScreen()
            case .controller: ControllerScreen()
            case .profile: ProfileScreen()
            case .settings: SettingsScreen()
            }
        } flow: {
            if let request = navigation.pairing {
                SetupFlow(request: request)
            } else if navigation.optimizing {
                OptimizeFlow()
            } else if navigation.pairingController {
                PairControllerFlow(back: { navigation.pairingController = false }, finished: { navigation.pairingController = false })
            }
        }
        // Rebuilt in the new language at once; the navigation lives outside, so the screen stays open.
        .id(language.language)
        .background { WindowDisplayReader(display: $windowDisplay) }
        .slipRootEnvironment()
        .onAppear {
            PadFocus.shared.isInGame = { [model] in model.homeState.isInSession }
            PadFocus.shared.switchScreen = { [navigation] in navigation.step($0) }
            model.showMainWindow = { [openWindow, navigation] screen, section in
                openWindow(id: "main")
                if let section { navigation.open(section) } else { navigation.screen = screen }
            }
        }
        .onChange(of: model.errorAlert?.id, initial: true) { _, id in
            failureAwayFromHome = navigation.screen == .home ? nil : id
        }
        .task {
            navigation.beginSetupIfNeeded(hasConsoles: !model.consoles.consoles.isEmpty)
            if !model.searchedOnce { await model.discover() }
        }
        .alert(noticeTitle, isPresented: showsNotice, presenting: notice) { _ in
            Button(L("OK")) { model.errorAlert = nil }
        } message: {
            Text(SlipMessages.localized($0.message))
        }
    }

    /// The name of the display the game will open on.
    private var display: String {
        HomeDisplay.target(model.effectiveSettings, displays: model.displays, windowDisplay: windowDisplay)?.name ?? HomeDisplay.label(nil)
    }

    /// Home shows connection failures itself; anything else, or a failure on another screen, needs an answer first.
    private var notice: UserAlert? { model.errorAlert.flatMap { $0.kind == .notice || $0.id == failureAwayFromHome ? $0 : nil } }
    private var noticeTitle: String { notice.map { SlipMessages.localized($0.title) } ?? "" }
    private var showsNotice: Binding<Bool> { Binding(get: { notice != nil }, set: { if !$0 { model.errorAlert = nil } }) }
}

struct MainContent<Screen: View, Flow: View>: View {
    @EnvironmentObject private var navigation: AppNavigation
    let display: String
    @ViewBuilder let screen: Screen
    @ViewBuilder let flow: Flow

    var body: some View {
        ZStack {
            SidebarLayout(screen: $navigation.screen, display: display, openDisplay: { navigation.open(.display) }) {
                screen.id(navigation.screen).transition(Slip.Motion.page)
            }
            // The flow has no page of its own, so a covered screen leaves.
            .opacity(navigation.covered ? 0 : 1).animation(nil, value: navigation.covered)
            .disabled(navigation.covered).accessibilityHidden(navigation.covered)
            ZStack { flow.transition(Slip.Motion.page) }
        }
        .slipAnimation(Slip.Motion.panel, value: navigation.screen)
        .slipAnimation(Slip.Motion.panel, value: navigation.covered)
        .slipPageBackground()
        .ignoresSafeArea()
    }
}
