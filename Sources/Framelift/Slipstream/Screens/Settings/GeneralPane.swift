// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import ServiceManagement
import SwiftUI

struct GeneralPane: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var navigation: AppNavigation
    @EnvironmentObject private var language: LanguageStore
    @ObservedObject private var appearance = AppearanceStore.shared
    @StateObject private var loginItem = LoginItem()
    @AppStorage(RememberedConsole.enabledKey) private var remembers = true
    @AppStorage(SlipMotionSetting.defaultsKey) private var reduceMotion = false

    var body: some View {
        GeneralPaneContent(
            loginItem: loginItem.state, loginError: loginItem.error,
            opensAtLogin: Binding(get: { loginItem.state != .off }, set: { loginItem.set($0) }),
            remembersConsole: Binding(get: { remembers }, set: { RememberedConsole.setEnabled($0, current: model.currentConsole?.id) }),
            reduceMotion: $reduceMotion,
            language: $language.choice, appearance: $appearance.choice,
            menusNeedRelaunch: SystemMenuLanguage.needsRelaunch(language.language), canRunSetup: !model.isBusy,
            openLoginItems: { SMAppService.openSystemSettingsLoginItems() },
            runSetup: { navigation.pairing = PairingRequest(fullSetup: true) })
        .onAppear { loginItem.refresh() }
        // The login item can be changed in System Settings meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in loginItem.refresh() }
    }
}

struct GeneralPaneContent: View {
    var loginItem = LoginItem.State.off
    var loginError: String?
    @Binding var opensAtLogin: Bool
    @Binding var remembersConsole: Bool
    @Binding var reduceMotion: Bool
    @Binding var language: AppLanguage?
    @Binding var appearance: AppAppearance
    var menusNeedRelaunch = false
    var canRunSetup = true
    var openLoginItems: () -> Void = {}
    var runSetup: () -> Void = {}

    var body: some View {
        SettingsPane(section: .general) {
            SlipToggleRow(title: L("Open at login"), isOn: $opensAtLogin)
            if loginItem == .needsApproval {
                SlipActionRow(title: L("macOS has switched this login item off"), value: L("Open System Settings"), action: openLoginItems)
            }
            if let loginError { SettingsError(text: loginError) }
            SlipToggleRow(title: L("Remember console"), isOn: $remembersConsole)
                .help(L("When off, Home opens with the first console in the list."))
            SlipToggleRow(title: L("Reduce motion"), isOn: $reduceMotion)
                .help(L("Calms animations in Slipstream. The macOS setting always counts too."))
            SlipMenuRow(title: L("Appearance"), options: AppAppearance.allCases.map { .init(value: $0, title: $0.title) }, selection: $appearance)
            SlipMenuRow(title: L("Language"), detail: menusNeedRelaunch ? L("macOS menus change after you reopen Slipstream.") : nil,
                        options: [.init(value: nil, title: L("System##choice"))] + AppLanguage.allCases.map { .init(value: $0, title: $0.title) }, selection: $language)
            Button(action: runSetup) { HStack(spacing: 8) { SlipIconView(.refresh, size: 17); Text(L("Run setup again")) } }
                .buttonStyle(SlipSecondaryButtonStyle(minWidth: 224)).focusEffectDisabled().disabled(!canRunSetup)
                .padding(.top, 14).padding(.bottom, 12)
        }
    }
}
