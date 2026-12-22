// SPDX-License-Identifier: AGPL-3.0-only
import RemotePlay
import SwiftUI

/// The PlayStation account: who is signed in, and the consoles that can be reached with it from anywhere.
struct ProfileScreen: View {
    @EnvironmentObject private var model: AppModel

    var body: some View { ProfileAccount(account: model.psn) }
}

private struct ProfileAccount: View {
    @ObservedObject var account: PSNAccountStore
    @State private var signingIn = false
    @State private var error: String?

    var body: some View {
        ProfileContent(
            facts: .init(signedIn: account.signedIn, name: account.onlineID,
                         consoles: account.devices.map { .init(id: $0.id, name: $0.name, enabled: $0.enabled) }, loading: account.loading,
                         error: (error ?? account.credentialError).map { SlipMessages.localized($0) }, canRestore: account.credentialError != nil),
            actions: .init(signIn: { signingIn = true }, signOut: {
                do { try account.signOut(); error = nil } catch { self.error = error.localizedDescription }
            }, restore: {
                account.restoreSavedSignIn()
                Task { await refresh() }
            }, refresh: { Task { await refresh() } }))
            .task { if account.devices.isEmpty { await refresh() } }
            .sheet(isPresented: $signingIn) {
                PSNSignInSheet { result in
                    do { try account.accept(result) } catch { return self.error = error.localizedDescription }
                    Task { await refresh() }
                }
            }
    }

    private func refresh() async {
        guard account.signedIn else { return }
        do {
            try await account.refreshDevices()
            error = nil
        } catch is CancellationError {
            // The screen closed or the account changed; neither is a failure.
        } catch { self.error = error.localizedDescription }
    }
}

struct ProfileFacts: Equatable {
    var signedIn = false
    var name: String?
    var consoles: [InternetFacts.Device] = []
    var loading = false
    var error: String?
    /// A saved sign-in exists but couldn't be read.
    var canRestore = false
}

struct ProfileActions {
    var signIn: () -> Void = {}
    var signOut: () -> Void = {}
    var restore: () -> Void = {}
    var refresh: () -> Void = {}
}

struct ProfileContent: View {
    let facts: ProfileFacts
    var actions = ProfileActions()

    var body: some View {
        SlipPage(title: L("PlayStation profile")) {
            EmptyView()
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    account.padding(.vertical, 12).slipCard()
                    if let error = facts.error { SettingsError(text: error).padding(.top, 12) }
                    if facts.canRestore {
                        Button(L("Try saved sign-in again"), action: actions.restore).buttonStyle(SlipLinkButtonStyle(size: 14)).focusEffectDisabled().padding(.leading, -8)
                    }
                    if facts.signedIn { consoles.padding(.top, 34) }
                }
                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .padding(.horizontal, -14)
        }
        .slipAnimation(Slip.Motion.panel, value: facts)
    }

    private var account: some View {
        HStack(spacing: 18) {
            SlipIconView(.profile, size: 34).foregroundStyle(Slip.Palette.onAccent).frame(width: 64, height: 64)
                .modifier(SlipTintedGlass(shape: Circle(), tint: facts.signedIn ? Slip.Palette.sapphire : Slip.Palette.track))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(facts.signedIn ? facts.name ?? L("Signed in") : L("Not signed in")).slipText(20, .semibold).lineLimit(1).truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                Text(facts.signedIn ? L("You can play away from home.") : L("To play away from home. Pair the PS5 on your home network first."))
                    .slipText(14, .regular, Slip.Palette.sub).fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)
            Spacer(minLength: 12)
            if facts.signedIn {
                VStack(alignment: .trailing, spacing: 2) {
                    Button(L("Sign out"), action: actions.signOut).buttonStyle(SlipSecondaryButtonStyle(minWidth: 120))
                    Button(L("Sign in again"), action: actions.signIn).buttonStyle(SlipLinkButtonStyle())
                }
                .focusEffectDisabled()
            } else {
                Button(L("Sign in"), action: actions.signIn).buttonStyle(SlipPrimaryButtonStyle(minWidth: 140)).focusEffectDisabled()
            }
        }
    }

    private var consoles: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(L("Consoles of the account")).slipText(17, .semibold).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if facts.loading { ProgressView().controlSize(.small).accessibilityLabel(L("Loading your consoles…")) }
                Button(L("Refresh list"), action: actions.refresh).buttonStyle(SlipLinkButtonStyle(size: 14)).focusEffectDisabled()
                    .disabled(facts.loading).padding(.trailing, -8)
            }
            .frame(height: 28).padding(.bottom, 16)
            // After a failure the error above says it all: an empty list wouldn't mean that there are no consoles.
            if !facts.consoles.isEmpty || facts.loading || facts.error == nil {
                SlipRows {
                    if facts.consoles.isEmpty {
                        Text(facts.loading ? L("Loading your consoles…") : L("No consoles are linked to this account."))
                            .slipText(15, .regular, Slip.Palette.sub).frame(minHeight: 53)
                    }
                    ForEach(facts.consoles) { console in
                        SlipValueRow(title: console.name, value: console.enabled ? L("Remote Play is on") : L("Remote Play is off"))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).slipCard(vertical: 4)
            }
        }
    }
}
