// SPDX-License-Identifier: AGPL-3.0-only
// The setup as a state machine: which page is open, what was chosen on it, and the one pairing in flight. It knows
// nothing of views; the app's parts come in as closures, so every path is testable without a console.
import Foundation
import RemotePlay

@MainActor
final class SetupModel: ObservableObject {
    /// What the setup needs from the app.
    struct Actions {
        /// Registers this Mac with the console. Blocks for up to 30 s and can't be interrupted.
        var pair: (_ host: String, _ account: Data, _ code: String) async throws -> (PairedConsole, ConsoleCredentials)
        var save: (PairedConsole, ConsoleCredentials) throws -> Void
        /// The account to remember; nil forgets one the console refused.
        var rememberAccount: (String?) -> Void
        var paired: (PairedConsole) -> Void
        /// `completed` is false when the user left before the end.
        var finish: (_ completed: Bool) -> Void
    }

    let steps: [SetupStep]
    @Published private(set) var step: SetupStep
    /// The pages Back returns to.
    private var history: [SetupStep] = []

    // Console
    @Published var chosenConsoleID: String?
    @Published var typesAddress = false
    @Published var address = ""
    private(set) var host = ""

    // Account: Base64 or a number, as PSNAccount reads it.
    @Published private(set) var accountID: String?
    /// The online ID, known only when the account was signed in during this setup.
    @Published private(set) var accountName: String?
    @Published var typesAccount = false
    @Published var typedAccount = "" { didSet { if typedAccount != oldValue { accountError = nil } } }
    @Published private(set) var accountError: String?

    // Code. It lives only here, and only until it is used or the page closes.
    @Published private(set) var code = ""
    @Published private(set) var failure: SetupFailure?
    @Published private(set) var isPairing = false
    @Published private(set) var paired: PairedConsole?

    private let actions: Actions
    private var attempt: UUID?
    private var registration: Task<Void, Never>?

    /// `paired`: the console a repeated setup already has, so it is about this Mac only.
    init(request: PairingRequest, accountID: String?, paired: PairedConsole? = nil, actions: Actions) {
        self.actions = actions
        self.paired = paired
        steps = request.fullSetup && paired != nil ? SetupStep.mac : SetupStep.pairing
        self.accountID = accountID.flatMap { Self.accountBytes($0) == nil ? nil : $0 }
        step = steps[0]
        address = request.host
        typesAddress = !request.host.isEmpty
        // The console is known, so the address page is only behind Back.
        if !request.fullSetup, !request.host.isEmpty { choose(host: request.host) }
    }

    var canGoBack: Bool { !history.isEmpty }

    // MARK: Moving

    private func go(to next: SetupStep) {
        guard next != step else { return }
        clearCode()
        history.append(step)
        step = next
    }

    /// The next page, for the pages that need no answer. After the last one the setup ends.
    func advance() {
        guard let index = steps.firstIndex(of: step), steps.indices.contains(index + 1) else { return actions.finish(true) }
        go(to: steps[index + 1])
    }

    /// Back leaves a running pairing first, then the page.
    func back() {
        guard !isPairing else { return abandonPairing() }
        guard let previous = history.popLast() else { return }
        clearCode()
        accountError = nil
        step = previous
    }

    /// Leaves the setup from any page.
    func close() {
        abandonPairing()
        actions.finish(step == .ready)
    }

    /// Ends the setup as done from wherever it is.
    func finish() { actions.finish(true) }

    // MARK: Console

    func choose(host: String) {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return }
        self.host = host
        go(to: accountID == nil ? .signIn : .code)
    }

    // MARK: Account

    private static func accountBytes(_ text: String) -> Data? {
        PSNAccount.decode(base64OrDecimal: text).flatMap { $0.count == 8 ? $0 : nil }
    }

    /// Sony's page returned an account. `storageError`: it works for pairing but couldn't be kept for internet play.
    func signedIn(_ accountID: String, name: String? = nil, storageError: String? = nil) {
        guard step == .signIn, Self.accountBytes(accountID) != nil else { return }
        self.accountID = accountID
        accountName = name
        actions.rememberAccount(accountID)
        typesAccount = false
        typedAccount = ""
        accountError = storageError
        if storageError == nil { go(to: .code) }
    }

    func submitAccount() {
        guard step == .signIn else { return }
        if typesAccount {
            guard let bytes = Self.accountBytes(typedAccount) else {
                accountError = "Enter the 8-byte account ID in Base64 or as a number."
                return
            }
            accountID = bytes.base64EncodedString()
            accountName = nil
            typedAccount = ""
            typesAccount = false
        }
        guard accountID != nil else { return }
        accountError = nil
        go(to: .code)
    }

    func toggleTypedAccount() {
        typesAccount.toggle()
        typedAccount = ""
        accountError = nil
    }

    func changeAccount() {
        abandonPairing()
        go(to: .signIn)
    }

    // MARK: Code

    /// Takes the field's text and returns the code it stands for.
    @discardableResult func editCode(_ raw: String) -> String {
        guard !isPairing, paired == nil else { return code }
        let next = PairingCode.edited(from: code, to: raw, replacing: failure != nil)
        if next != code {
            code = next
            failure = nil
        }
        return code
    }

    /// Clears a refused code, so the next one is typed into empty boxes.
    func startNewCode() {
        guard !isPairing else { return }
        clearCode()
    }

    var canSubmitCode: Bool {
        step == .code && !isPairing && paired == nil && accountID != nil && code.count == PairingCode.length
            && (failure == nil || failure?.keepsCode == true)
    }

    func submitCode() {
        guard canSubmitCode, let account = accountID.flatMap(Self.accountBytes) else { return }
        let id = UUID(), code = code, host = host, previous = registration
        attempt = id
        failure = nil
        isPairing = true
        registration = Task { [weak self, actions] in
            // An abandoned registration still runs in the core; the console takes one at a time.
            await previous?.value
            guard self?.attempt == id else { return }
            do {
                let (console, credentials) = try await actions.pair(host, account, code)
                // Abandoned meanwhile: the keys are dropped unsaved.
                guard let self, self.attempt == id else { return }
                try actions.save(console, credentials)
                self.finishPairing(console, account: account)
            } catch {
                guard let self, self.attempt == id else { return }
                self.fail(SetupFailure(error))
            }
        }
    }

    private func finishPairing(_ console: PairedConsole, account: Data) {
        endAttempt()
        clearCode()
        paired = console
        actions.rememberAccount(account.base64EncodedString())
        actions.paired(console)
        advance()
    }

    private func fail(_ failure: SetupFailure) {
        endAttempt()
        self.failure = failure
        guard failure == .wrongAccount else { return }
        accountID = nil
        accountName = nil
        actions.rememberAccount(nil)
    }

    func abandonPairing() {
        guard isPairing else { return clearCode() }
        endAttempt()
        clearCode()
    }

    private func endAttempt() {
        attempt = nil
        isPairing = false
    }

    private func clearCode() {
        code = ""
        failure = nil
    }
}
