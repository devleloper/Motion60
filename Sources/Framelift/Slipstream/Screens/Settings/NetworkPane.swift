// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import RemotePlay
import SwiftUI

struct NetworkPane: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NetworkPaneContent(
            connection: model.localConnectionName == AppModel.connectionName(route: .unknown) ? nil : SettingsLabels.connection(model.localConnectionName), settings: $model.settings,
            profile: Binding(get: { model.profileSelection }, set: { model.selectProfile($0) }),
            activeProfile: model.activeProfile, searching: model.isDiscovering, search: { Task { await model.discover() } },
            restoreDefaults: model.restoreProfileDefaults
        ) {
            ReconnectButton()
        }
        .onAppear { model.refreshConnectionProfile() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshConnectionProfile() }
    }
}

struct NetworkPaneContent<Reconnect: View>: View {
    /// nil while the console isn't seen on this network.
    let connection: String?
    @Binding var settings: StreamSettings
    @Binding var profile: ConnectionProfile
    let activeProfile: ConnectionProfile
    var searching = false
    var search: () -> Void = {}
    var restoreDefaults: () -> Void = {}
    var showsMore = false
    @ViewBuilder var reconnect: Reconnect
    /// The slider stays while a hand-picked value happens to equal the recommended one.
    @State private var manual = false

    var body: some View {
        SettingsPane(section: .network, caption: SettingsApply.reconnect) {
            SlipValueRow(title: L("Connection##settings"), value: connection ?? L("Unknown"))
            if automatic.wrappedValue {
                SlipValueRow(title: L("Bitrate"), value: SlipFormat.megabits(Double(settings.bitrateKbps)))
            } else {
                SettingsSliderRow(title: L("Bitrate"), value: megabits, range: SettingsBitrate.megabits, step: 1,
                                  text: SlipFormat.megabits(Double(settings.bitrateKbps)))
            }
            SlipToggleRow(title: L("Automatic bitrate"), help: SlipHelp(title: L("Automatic bitrate"), text: L(
                "Asks the PS5 for the bitrate recommended for your connection: %@. Turn it off to set the limit yourself.",
                SlipFormat.megabits(Double(recommendedKbps)))), isOn: automatic)
            SlipMenuRow(title: L("Network profile"), value: profile == .automatic ? automaticProfile : nil,
                        options: ConnectionProfile.allCases.map { .init(value: $0, title: SettingsLabels.profile($0)) }, selection: chosenProfile)
            reconnect.padding(.top, 14)
            SettingsMore(open: showsMore) {
                SlipActionRow(title: L("Local discovery"), value: searching ? L("Searching…") : L("Find consoles"), action: search)
                    .disabled(searching)
                SlipActionRow(title: L("Recommended network settings"), value: L("Restore"), action: {
                    manual = false
                    restoreDefaults()
                })
                    .help(L("Sets the profile's bitrate, HEVC and subtitle protection."))
            }
        }
    }

    /// Which profile was picked says nothing until the connection is known.
    private var automaticProfile: String { connection == nil ? L("Auto") : L("Auto") + " · " + SettingsLabels.profile(activeProfile) }

    private var recommendedKbps: UInt32 { activeProfile.recommendedBitrate }

    private var automatic: Binding<Bool> {
        Binding {
            SettingsBitrate.isAutomatic(kbps: settings.bitrateKbps, recommended: recommendedKbps, manual: manual)
        } set: { on in
            manual = !on
            if on { settings.bitrateKbps = recommendedKbps }
        }
    }

    /// A profile brings its own bitrate.
    private var chosenProfile: Binding<ConnectionProfile> {
        Binding(get: { profile }, set: { chosen in
            manual = false
            profile = chosen
        })
    }

    private var megabits: Binding<Double> {
        Binding(get: { Double(settings.bitrateKbps) / 1000 }, set: { value in
            manual = true
            settings.bitrateKbps = SettingsBitrate.kbps(megabits: value)
        })
    }
}

/// Ends the running session and starts it again, so the pane's changes take effect.
private struct ReconnectButton: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var coordinator: StreamCoordinator

    var body: some View {
        SettingsReconnectButton(enabled: coordinator.phase == .streaming) {
            coordinator.stop { model.retryConnection() }
        }
    }
}

struct SettingsReconnectButton: View {
    let enabled: Bool
    var action: () -> Void = {}

    var body: some View {
        Button(action: action) { HStack(spacing: 8) { SlipIconView(.network, size: 17); Text(L("Reconnect##settings")) } }
            .buttonStyle(SlipSecondaryButtonStyle(minWidth: 224)).focusEffectDisabled().disabled(!enabled)
            .help(enabled ? L("Ends the session and connects again with these settings.") : L("Available while a game is streaming."))
    }
}
