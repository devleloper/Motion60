// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SwiftUI

struct PairSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var host: String
    @State private var accountID = ""
    @State private var pin = ""
    @State private var isPairing = false
    @State private var pairingTask: Task<Void, Never>?
    @State private var error: String?
    @State private var showSignIn = false
    @State private var manualAccount = false
    @State private var onlineID = ""
    @State private var signedInAccountID = ""

    init(initialHost: String) {
        _host = State(initialValue: initialHost)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Pair PS5").font(.title2.bold())

            Form {
                TextField("PS5 IP address", text: $host, prompt: Text("192.168.1.20"))
                LabeledContent("PSN account") {
                    VStack(alignment: .leading, spacing: 8) {
                        if accountID.isEmpty {
                            Text("Choose the account signed in on the PS5").foregroundStyle(.secondary)
                        } else {
                            Label(onlineID.isEmpty ? "ID entered" : "Account \(onlineID)", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .lineLimit(1)
                        }
                        HStack(spacing: 8) {
                            Button(accountID.isEmpty ? "Sign in with PlayStation" : "Sign In Again") { showSignIn = true }
                            if !accountID.isEmpty {
                                Button("Clear") { signOut() }
                            }
                            Button(manualAccount ? "Hide ID" : "Enter ID…") { manualAccount.toggle() }
                                .help("Enter the numeric PSN account ID or its Base64 form")
                        }

                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if manualAccount {
                    TextField("PSN account ID", text: $accountID, prompt: Text("Number or Base64 (ends with =)"))
                }
                TextField("PIN", text: $pin, prompt: Text("8 digits"))
                    .onChange(of: pin) { _, value in
                        let digits = String(value.filter(\.isNumber).prefix(8))
                        if digits != value { pin = digits }
                    }
            }
            .disabled(isPairing)

            VStack(alignment: .leading, spacing: 6) {
                Text("On the PS5, open **Settings › System › Remote Play › Link Device**. An 8-digit code will appear on screen.")
                Text("Sign in with the same PSN account that you used to open the pairing code on the console.")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }

            HStack {
                if isPairing { ProgressView().controlSize(.small); Text("Pairing…") }
                Spacer()
                Button("Cancel", role: .cancel) { pairingTask?.cancel(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Pair") { pairingTask = Task { await pair() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canPair)
            }
        }
        .padding(20)
        .frame(width: 600)
        .sheet(isPresented: $showSignIn) {
            PSNSignInSheet { account in
                signedInAccountID = account.accountIDBase64
                accountID = account.accountIDBase64
                onlineID = account.onlineID ?? ""
                model.consoles.psnAccountIDBase64 = account.accountIDBase64
                do { try model.psn.accept(account); error = nil }
                catch { self.error = error.localizedDescription }
            }
        }
        .onChange(of: accountID) {
            if accountID != signedInAccountID { onlineID = "" }
        }
        .onDisappear { pairingTask?.cancel() }
        .onAppear {
            if accountID.isEmpty { accountID = model.consoles.psnAccountIDBase64 ?? "" }
        }
    }

    private var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var canPair: Bool {
        !isPairing && !trimmedHost.isEmpty && pin.count == 8 && !accountID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func signOut() {
        accountID = ""
        onlineID = ""
        model.consoles.psnAccountIDBase64 = nil
    }

    private func pair() async {
        error = nil
        guard let account = PSNAccount.decode(base64OrDecimal: accountID.trimmingCharacters(in: .whitespacesAndNewlines)),
            account.count == 8
        else {
            error = "Enter the 8-byte account ID in Base64 or as a number."
            return
        }
        isPairing = true
        defer { isPairing = false }
        do {
            let (console, credentials) = try await ConsolePairing.pair(host: trimmedHost, accountID: account, pin: pin)
            try Task.checkCancellation()
            try model.consoles.save(console, credentials: credentials)
            model.consoles.psnAccountIDBase64 = account.base64EncodedString()
            await model.discover()
            dismiss()
        } catch is CancellationError {
            return
        } catch {
            let text = error.localizedDescription
            if text.contains("Invalid PSN ID") {
                signOut()
                self.error = "Sign in with the PlayStation account that opened Pair Device."
            } else {
                self.error = "Pairing failed. \(text)"
            }
        }

    }
}
