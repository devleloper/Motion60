// SPDX-License-Identifier: AGPL-3.0-only
import RemotePlay
import SwiftUI

/// Playing away from home: the PlayStation account and which of its consoles this one is.
struct ConsolesInternetScreen: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var account: PSNAccountStore
    let console: PairedConsole
    let back: () -> Void
    let close: () -> Void
    let connect: (String) -> Void
    let openProfile: () -> Void
    @State private var deviceID: String?
    @State private var error: String?
    @State private var signingIn = false

    var body: some View {
        ConsolesInternetPage(facts: facts, selection: $deviceID, actions: .init(
            back: back, close: close, signIn: { signingIn = true },
            openProfile: openProfile,
            restoreSignIn: account.restoreSavedSignIn,
            refresh: { Task { await refresh() } },
            connect: { if let deviceID { connect(deviceID) } }))
            .task { if account.signedIn { await refresh() } }
            .onChange(of: account.devices) { choose() }
            .sheet(isPresented: $signingIn) {
                PSNSignInSheet { result in
                    // A refresh after a failed save would use the old account and clear the reason.
                    attempt { try account.accept(result) }
                    if error == nil { Task { await refresh() } }
                }
            }
    }

    private var facts: InternetFacts {
        InternetFacts(console: console.nickname, signedIn: account.signedIn, onlineID: account.onlineID,
                      devices: account.devices.map { .init(id: $0.id, name: $0.name, enabled: $0.enabled) }, loading: account.loading,
                      canRestoreSignIn: account.credentialError != nil, error: error ?? account.credentialError, busy: model.isBusy)
    }

    private func attempt(_ action: () throws -> Void) {
        do {
            try action()
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func refresh() async {
        guard account.signedIn else { return }
        do {
            try await account.refreshDevices()
            error = nil
            choose()
        } catch is CancellationError {
            // The page closed or the account changed; neither is a failure.
        } catch { self.error = error.localizedDescription }
    }

    private func choose() {
        deviceID = InternetFacts.choice(current: deviceID, saved: console.psnDeviceID, name: console.nickname, devices: facts.devices)
    }
}

struct InternetFacts: Equatable {
    struct Device: Equatable, Identifiable {
        var id: String
        var name: String
        /// Remote Play is on for it.
        var enabled: Bool
    }

    var console: String
    var signedIn = false
    var onlineID: String?
    var devices: [Device] = []
    var loading = false
    var canRestoreSignIn = false
    var error: String?
    var busy = false

    /// The console used last time, else the only sure match by name. Never a guess between others.
    static func choice(current: String?, saved: String?, name: String, devices: [Device]) -> String? {
        for id in [current, saved] {
            if let id, devices.contains(where: { $0.id == id }) { return id }
        }
        let named = devices.filter { $0.name == name }
        return named.count == 1 ? named[0].id : nil
    }

    func canConnect(_ selection: String?) -> Bool {
        signedIn && !busy && devices.contains { $0.id == selection && $0.enabled }
    }
}

struct InternetActions {
    var back: () -> Void = {}
    var close: () -> Void = {}
    var signIn: () -> Void = {}
    /// The account itself is managed on its own screen.
    var openProfile: () -> Void = {}
    var restoreSignIn: () -> Void = {}
    var refresh: () -> Void = {}
    var connect: () -> Void = {}
}

struct ConsolesInternetPage: View {
    let facts: InternetFacts
    @Binding var selection: String?
    var actions = InternetActions()

    var body: some View {
        VStack(spacing: 0) {
            ConsolesPageHeader(title: L("Play over the internet"), back: actions.back, close: actions.close) {
                if facts.loading { ProgressView().controlSize(.small).padding(.trailing, 10).accessibilityLabel(L("Loading")) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    account
                    if facts.signedIn { devices }
                    if let error = facts.error {
                        Text(SlipMessages.localized(error)).slipText(14, .regular, Slip.Palette.red)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24).padding(.bottom, 16)
            }
            .frame(height: 262)
            SlipLine()
            HStack {
                if facts.signedIn {
                    Button(L("Refresh list")) { actions.refresh() }.buttonStyle(SlipLinkButtonStyle(size: 14)).focusEffectDisabled().disabled(facts.loading)
                }
                Spacer()
                Button(L("Connect")) { actions.connect() }
                    .buttonStyle(SlipPrimaryButtonStyle(minWidth: 184, height: 38)).focusEffectDisabled()
                    .keyboardShortcut(.defaultAction)
                    .disabled(!facts.canConnect(selection))
            }
            .padding(.leading, 16).padding(.trailing, 22).frame(height: 72)
        }
    }

    private var account: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(signInText).slipText(15, .regular, Slip.Palette.sub).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                if facts.signedIn {
                    Button(L("PlayStation profile"), action: actions.openProfile).buttonStyle(SlipLinkButtonStyle())
                } else {
                    Button(L("Sign in with PlayStation…"), action: actions.signIn).buttonStyle(SlipSecondaryButtonStyle(height: 36))
                }
                if facts.canRestoreSignIn {
                    Button(L("Try saved sign-in again"), action: actions.restoreSignIn).buttonStyle(SlipLinkButtonStyle())
                }
            }
            .focusEffectDisabled()
            .padding(.leading, facts.signedIn ? -8 : 0)
        }
    }

    private var signInText: String {
        guard facts.signedIn else { return L("Sign in with the PlayStation account used to pair “%@”.", facts.console) }
        return facts.onlineID.map { L("Signed in as %@", $0) } ?? L("Signed in")
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Which console is “%@”?", facts.console)).slipText(14, .semibold, Slip.Palette.sub).accessibilityAddTraits(.isHeader)
            if facts.devices.isEmpty, !facts.loading {
                Text(L("No consoles are linked to this account.")).slipText(14, .regular, Slip.Palette.sub).padding(.vertical, 8)
            }
            ForEach(facts.devices) { device in
                Button { selection = device.id } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(device.name).slipText(15, .semibold).lineLimit(1)
                            if !device.enabled { Text(L("Remote Play is off")).slipText(13, .regular, Slip.Palette.sub) }
                        }
                        Spacer(minLength: 8)
                        if device.id == selection { SlipIconView(.check, size: 19).foregroundStyle(Slip.Palette.white) }
                    }
                    .padding(.horizontal, 12).frame(minHeight: 46)
                    .modifier(SlipSelection(selected: device.id == selection, shape: RoundedRectangle(cornerRadius: Slip.Radius.button, style: .continuous)))
                }
                .buttonStyle(SlipPlainButtonStyle()).focusEffectDisabled()
                .disabled(!device.enabled)
                .accessibilityAddTraits(device.id == selection ? .isSelected : [])
            }
        }
    }
}
