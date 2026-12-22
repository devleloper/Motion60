// SPDX-License-Identifier: AGPL-3.0-only
// The pages that pair a console: the console, the account and the code. Values in, closures out.
import RemotePlay
import SwiftUI

struct DiscoverPage: View {
    let chrome: SetupChrome
    /// Consoles on this network that aren't paired with this Mac.
    let consoles: [DiscoveredConsole]
    let searching: Bool
    @Binding var chosenID: String?
    @Binding var typesAddress: Bool
    @Binding var address: String
    let search: () -> Void
    let connect: (_ host: String) -> Void

    var body: some View {
        SetupPage(chrome: chrome, title: notFound ? L("PS5 not found") : L("Connect your PS5"), text: text, primary: primary,
                  links: links, more: more, space: notFound ? SetupSpace.none : typesAddress ? SetupSpace.control : SetupSpace.line) {
            SetupArtwork(path: SetupArtwork.console)
        } detail: { detail }
    }

    private var notFound: Bool { !typesAddress && !searching && consoles.isEmpty }

    /// The console picked in the menu, else one that is on: only that can show a code.
    private var chosen: DiscoveredConsole? {
        consoles.first { $0.id == chosenID } ?? consoles.first { !$0.standby } ?? consoles.first
    }

    private var text: String {
        if notFound { return L("Make sure your PS5 is on and connected to the same network as your Mac.") }
        if !typesAddress, chosen?.standby == true { return L("Turn on this PS5: it shows the pairing code on its screen.") }
        return L("Connect your Mac and PS5 to the same network and enable Remote Play.")
    }

    @ViewBuilder private var detail: some View {
        if typesAddress {
            SetupField(label: L("PS5 IP address"), prompt: "192.168.1.20", text: $address).padding(.top, 32)
        } else if let chosen {
            Group {
                if consoles.count > 1 { menu(chosen) } else { status(chosen) }
            }
            .frame(maxWidth: 480).padding(.top, 28)
        } else if searching {
            SlipAvailability(facts: [L("Looking for your PS5…")], size: 16, busy: true).padding(.top, 28)
        }
    }

    private func status(_ console: DiscoveredConsole) -> some View {
        SlipAvailability(facts: [console.name] + (console.standby ? [L("In rest mode")] : []),
                         color: console.standby ? Slip.Palette.gold : Slip.Palette.green, size: 16, busy: searching)
    }

    private func menu(_ chosen: DiscoveredConsole) -> some View {
        Menu {
            Picker(L("PlayStation to connect"), selection: Binding(get: { chosen.id }, set: { chosenID = $0 })) {
                ForEach(consoles) { Text($0.standby ? "\($0.name)  ·  \(L("In rest mode"))" : $0.name).tag($0.id) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 8) {
                status(chosen)
                SlipIconView(.down, size: 14).foregroundStyle(Slip.Palette.sub)
            }
            .padding(.horizontal, 10)
        }
        .menuStyle(.button).buttonStyle(SlipPlainButtonStyle()).menuIndicator(.hidden).focusEffectDisabled()
        .fixedSize(horizontal: chosen.name.count < 40, vertical: true)
        .help(L("PlayStation to connect")).accessibilityLabel(L("PlayStation to connect")).accessibilityValue(chosen.name)
    }

    private var primary: SetupAction {
        if typesAddress {
            let host = address.trimmingCharacters(in: .whitespacesAndNewlines)
            return SetupAction(title: L("Continue"), enabled: !host.isEmpty) { connect(host) }
        }
        if notFound { return SetupAction(title: L("Search again"), perform: search) }
        return SetupAction(title: L("Continue"), enabled: chosen != nil) { if let chosen { connect(chosen.address) } }
    }

    private var links: [SetupLink] {
        if typesAddress { return [searchNetwork] }
        return chosen != nil && !searching ? [SetupLink(title: L("Search again"), perform: search)] : []
    }

    private var more: [SetupLink] {
        [typesAddress ? searchNetwork : SetupLink(title: L("Enter the PS5 address…")) { typesAddress = true }]
    }

    private var searchNetwork: SetupLink {
        SetupLink(title: L("Search the network")) {
            typesAddress = false
            if consoles.isEmpty { search() }
        }
    }
}

struct SignInPage: View {
    let chrome: SetupChrome
    /// The account the code will be used with, as its name; nil when none is known.
    let account: String?
    @Binding var typesAccount: Bool
    @Binding var typedAccount: String
    let error: String?
    let signIn: () -> Void
    let toggleTyped: () -> Void
    let submit: () -> Void

    var body: some View {
        SetupPage(chrome: chrome, title: L("Sign in with PlayStation"), text: L("Use the same account you use on your PS5."),
                  primary: primary, more: more, note: error.map { SetupNote(text: $0, isError: true) },
                  space: typesAccount || error != nil ? SetupSpace.control : account == nil ? SetupSpace.none : SetupSpace.line) {
            SetupArtwork(path: SetupArtwork.console, icon: .network)
        } detail: {
            if typesAccount {
                SetupField(label: L("PSN account ID"), prompt: L("Number or Base64"), text: $typedAccount).padding(.top, 32)
            } else if let account {
                SlipAvailability(facts: [account], size: 16).frame(maxWidth: 480).padding(.top, 28)
            }
        }
    }

    private var primary: SetupAction {
        if typesAccount { return SetupAction(title: L("Continue"), enabled: !typedAccount.isEmpty, perform: submit) }
        if account != nil { return SetupAction(title: L("Continue"), perform: submit) }
        return SetupAction(title: L("Sign in"), perform: signIn)
    }

    private var more: [SetupLink] {
        if typesAccount { return [SetupLink(title: L("Sign in with PlayStation"), perform: toggleTyped)] }
        let enter = SetupLink(title: L("Enter account ID…"), perform: toggleTyped)
        return account == nil ? [enter] : [SetupLink(title: L("Use another account"), perform: signIn), enter]
    }
}

struct CodePage: View {
    let chrome: SetupChrome
    let code: String
    let failure: SetupFailure?
    let isPairing: Bool
    let canSubmit: Bool
    let edit: (String) -> String
    let submit: () -> Void
    /// Empties the boxes after a refused code.
    let startOver: () -> Void
    let changeAccount: () -> Void

    var body: some View {
        SetupPage(chrome: chrome, title: L("Enter the 8-digit code"), text: L("On PS5, open Settings → System → Remote Play → Link Device."),
                  primary: primary, more: isPairing ? [] : [SetupLink(title: L("Use another account"), perform: changeAccount)],
                  note: failure.map { SetupNote(text: $0.message, isError: true) } ?? SetupNote(text: L("Paste all eight digits with ⌘V")),
                  space: SetupSpace.control) {
            SetupArtwork(path: SetupArtwork.frames, icon: .frames)
        } detail: {
            PairingCodeField(code: code, failed: failure != nil, edit: edit).disabled(isPairing).padding(.top, 22)
        }
    }

    private var primary: SetupAction {
        if isPairing { return SetupAction(title: L("Connecting…"), busy: true) {} }
        switch failure {
        case .wrongAccount: return SetupAction(title: L("Sign in again"), perform: changeAccount)
        case .codeRejected, .other: return SetupAction(title: L("Enter a new code"), perform: startOver)
        case .noAnswer: return SetupAction(title: L("Try again"), enabled: canSubmit, perform: submit)
        case nil: return SetupAction(title: L("Connect"), enabled: canSubmit, perform: submit)
        }
    }
}
