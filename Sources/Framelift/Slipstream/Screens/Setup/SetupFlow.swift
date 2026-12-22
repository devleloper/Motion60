// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Controllers
import Presentation
import RemotePlay
import SwiftUI

/// The setup over the whole window: the three pages that pair a console, or the four that prepare this Mac.
struct SetupFlow: View {
    let request: PairingRequest
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: AppNavigation

    var body: some View { ConnectedSetup(request: request, model: model, navigation: navigation) }
}

private struct ConnectedSetup: View {
    private let request: PairingRequest
    @ObservedObject private var model: AppModel
    @ObservedObject private var navigation: AppNavigation
    @EnvironmentObject private var input: InputManager
    @EnvironmentObject private var language: LanguageStore
    @StateObject private var setup: SetupModel
    @State private var signingIn = false
    @State private var pairingController = false
    /// The first search has ended, so an empty list means that nothing was found.
    @State private var hasSearched = false
    /// Where the window is, for "This window's screen".
    @State private var windowDisplay: UInt32?

    init(request: PairingRequest, model: AppModel, navigation: AppNavigation) {
        self.request = request
        self.model = model
        self.navigation = navigation
        _setup = StateObject(wrappedValue: SetupModel(
            request: request, accountID: model.consoles.psnAccountIDBase64, paired: request.fullSetup ? model.currentConsole : nil, actions: .live(request, model: model, navigation: navigation)))
    }

    var body: some View {
        ZStack {
            page.id(setup.step).transition(Slip.Motion.page).opacity(covered ? 0 : 1).animation(nil, value: covered).disabled(covered).accessibilityHidden(covered)
            // The check covers the setup while it runs and leaves it on the last page.
            if navigation.optimizing {
                OptimizeFlow(setupStep: SlipSetupStep(current: progress.index + 1, count: progress.count), onClose: { applied in
                    navigation.optimizing = false
                    if applied { setup.advance() }
                }, chooseProfile: {
                    setup.finish()
                    navigation.screen = .graphics
                })
                .frame(maxWidth: .infinity, maxHeight: .infinity).transition(Slip.Motion.page)
            }
            if pairingController {
                PairControllerFlow(step: progress, back: { pairingController = false },
                                   finished: { pairingController = false; setup.advance() })
                    .frame(maxWidth: .infinity, maxHeight: .infinity).transition(Slip.Motion.page)
            }
        }
        .slipAnimation(Slip.Motion.panel, value: pairingController)
        .slipAnimation(Slip.Motion.panel, value: setup.step)
        .slipAnimation(Slip.Motion.panel, value: navigation.optimizing)
        .task(id: setup.step) {
            if setup.step == .display { windowDisplay = NSApp.mainWindow?.screen.flatMap(DisplayCatalog.displayID(of:)) }
            guard setup.step == .discover else { return }
            if model.unpairedDiscovered.isEmpty { await model.discover() }
            hasSearched = true
        }
        .onChange(of: setup.step) { AccessibilityNotification.ScreenChanged().post() }
        .onChange(of: setup.failure) { _, failure in
            if let failure { AccessibilityNotification.Announcement(failure.message).post() }
        }
        .onDisappear { setup.abandonPairing() }
        .sheet(isPresented: $signingIn) { PSNSignInSheet(onAccountID: accept).slipRootEnvironment() }
    }

    private var covered: Bool { navigation.optimizing || pairingController }

    @ViewBuilder private var page: some View {
        switch setup.step {
        case .discover:
            DiscoverPage(chrome: chrome, consoles: model.unpairedDiscovered, searching: model.isDiscovering || !hasSearched, chosenID: $setup.chosenConsoleID,
                         typesAddress: $setup.typesAddress, address: $setup.address, search: { Task { await model.discover() } },
                         connect: setup.choose(host:))
        case .signIn:
            SignInPage(chrome: chrome, account: accountName, typesAccount: $setup.typesAccount, typedAccount: $setup.typedAccount,
                       error: setup.accountError.map { SlipMessages.localized($0) }, signIn: { signingIn = true },
                       toggleTyped: setup.toggleTypedAccount, submit: setup.submitAccount)
        case .code:
            CodePage(chrome: chrome, code: setup.code, failure: setup.failure, isPairing: setup.isPairing, canSubmit: setup.canSubmitCode,
                     edit: { setup.editCode($0) }, submit: setup.submitCode, startOver: setup.startNewCode, changeAccount: setup.changeAccount)
        case .controller:
            ControllerPage(chrome: chrome, status: input.controllerStatus, pair: { pairingController = true }, next: setup.advance)
        case .display:
            DisplayPage(chrome: chrome, displays: model.displays, current: windowDisplay, selection: $model.settings.targetDisplayID, next: setup.advance)
        case .optimize:
            OptimizePage(chrome: chrome, run: { navigation.optimizing = true }, skip: setup.advance)
        case .ready:
            ReadyPage(chrome: chrome, consoleName: setup.paired?.nickname ?? "PS5",
                      controllerName: input.controllerStatus?.connected?.shortName, settings: model.settings, finish: setup.advance)
        }
    }

    private var progress: (index: Int, count: Int) { setup.step.progress }

    private var chrome: SetupChrome {
        let other: AppLanguage = language.language == .russian ? .english : .russian
        let firstPage = request.fullSetup && setup.step == .discover
        let firstLaunch = firstPage && request.isFirstLaunch
        var chrome = SetupChrome(progress: progress)
        if setup.canGoBack || setup.isPairing {
            chrome.back = { setup.back() }
        } else if !firstLaunch {
            chrome.back = { setup.close() }
        } else if setup.typesAddress || (hasSearched && !model.isDiscovering && model.unpairedDiscovered.isEmpty) {
            // From the address, or from "PS5 not found", back to the search.
            chrome.back = {
                setup.typesAddress = false
                if model.unpairedDiscovered.isEmpty { Task { await model.discover() } }
            }
        }
        if setup.step != .ready { chrome.leave = SetupLink(title: firstLaunch ? L("Skip setup") : L("Close")) { setup.close() } }
        if firstPage { chrome.language = SetupLink(title: other.title) {
            language.choice = other
        } }
        return chrome
    }

    private var accountName: String? {
        guard setup.accountID != nil else { return nil }
        return setup.accountName.map { L("Signed in as %@", $0) } ?? L("Account selected")
    }

    private func accept(_ account: PSNSignIn.Account) {
        var storageError: String?
        do { try model.psn.accept(account) } catch { storageError = error.localizedDescription }
        setup.signedIn(account.accountIDBase64, name: account.onlineID, storageError: storageError)
    }
}

private extension SetupModel.Actions {
    @MainActor static func live(_ request: PairingRequest, model: AppModel, navigation: AppNavigation) -> Self {
        Self(
            pair: { host, account, code in try await ConsolePairing.pair(host: host, accountID: account, pin: code) },
            save: { console, credentials in try model.consoles.save(console, credentials: credentials) },
            rememberAccount: { model.consoles.psnAccountIDBase64 = $0 },
            paired: { console in
                model.selectConsole(console)
                model.clearFailure()
                Task { await model.discover() }
            },
            finish: { completed in
                navigation.optimizing = false
                // Leaving the first setup counts as done, so it doesn't return at every launch. A setup repeated from
                // Settings goes back there.
                if completed || (request.isFirstLaunch && model.currentConsole == nil) { navigation.finishSetup() } else { navigation.pairing = nil }
            })
    }
}
