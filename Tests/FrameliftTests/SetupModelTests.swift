// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import Framelift
@testable import RemotePlay

@MainActor
struct SetupModelTests {
    /// What the setup asked of the app, and the console's scripted answers.
    @MainActor private final class Fake {
        var pairings: [(host: String, code: String)] = []
        var error: Error?
        var saveError: Error?
        var saved: [String] = []
        var accounts: [String?] = []
        var finished: [Bool] = []
        var hold: CheckedContinuation<Void, Never>?
        var holds = false

        func model(full: Bool, host: String = "", account: String? = nil, paired: PairedConsole? = nil) -> SetupModel {
            SetupModel(request: PairingRequest(host: host, fullSetup: full), accountID: account, paired: paired, actions: .init(
                pair: { host, _, code in try await self.pair(host, code) },
                save: { console, _ in
                    if let error = self.saveError { throw error }
                    self.saved.append(console.id)
                },
                rememberAccount: { self.accounts.append($0) }, paired: { _ in }, finish: { self.finished.append($0) }))
        }

        private func pair(_ host: String, _ code: String) async throws -> (PairedConsole, ConsoleCredentials) {
            pairings.append((host, code))
            if holds { await withCheckedContinuation { hold = $0 } }
            if let error { throw error }
            return (PairedConsole(id: "FIXTURE", nickname: "PS5-621", host: host),
                    ConsoleCredentials(accountID: Data(count: 8), registKey: Data(count: 16), morning: Data(count: 16)))
        }
    }

    private static let account = Data(repeating: 1, count: 8).base64EncodedString()

    private func settle(until done: () -> Bool) async {
        for _ in 0..<1000 where !done() { await Task.yield() }
    }

    // MARK: Order

    @Test func repeatedSetupSkipsPairingAndKeepsTheConsole() {
        let fake = Fake(), setup = fake.model(full: true, paired: PairedConsole(id: "FIXTURE", nickname: "PS5-621", host: "192.0.2.10"))
        #expect(setup.step == .controller && setup.paired?.nickname == "PS5-621" && !setup.canGoBack)
        var visited = [setup.step]
        for _ in 0..<3 { setup.advance(); visited.append(setup.step) }
        #expect(visited == SetupStep.mac && fake.finished.isEmpty)
        setup.advance()
        #expect(fake.finished == [true])
        setup.back()
        #expect(setup.step == .optimize)
    }

    @Test func theDotsCountThreePagesForPairingAndEightWithTheMac() {
        #expect(SetupStep.pairing.map(\.progress.index) == [0, 1, 2] && SetupStep.pairing.allSatisfy { $0.progress.count == 3 })
        #expect(SetupStep.mac.map(\.progress.index) == [4, 5, 6, 7] && SetupStep.mac.allSatisfy { $0.progress.count == 8 })
    }

    @Test func theFirstLaunchEndsWithThePairing() async {
        let fake = Fake(), setup = fake.model(full: true)
        var visited = [setup.step]
        setup.choose(host: " 192.0.2.10 "); visited.append(setup.step)
        setup.signedIn(Self.account); visited.append(setup.step)
        setup.editCode("12345678")
        setup.submitCode()
        await settle { !fake.finished.isEmpty }
        #expect(visited == SetupStep.pairing)
        #expect(fake.finished == [true])
        #expect(fake.pairings.map(\.host) == ["192.0.2.10"])
    }

    @Test func addingAConsoleEndsAfterTheCode() async {
        let fake = Fake(), setup = fake.model(full: false)
        #expect(setup.steps == [.discover, .signIn, .code])
        #expect(setup.step == .discover)
        setup.choose(host: "192.0.2.10")
        #expect(setup.step == .signIn)
        setup.signedIn(Self.account)
        setup.editCode("12345678")
        setup.submitCode()
        await settle { !fake.finished.isEmpty }
        #expect(fake.finished == [true])
        #expect(fake.saved == ["FIXTURE"])
    }

    @Test func aKnownAccountSkipsTheSignInAndAKnownConsoleTheSearch() {
        let setup = Fake().model(full: false, host: "192.0.2.10", account: Self.account)
        #expect(setup.step == .code)
        setup.back()
        #expect(setup.step == .discover)
        #expect(setup.typesAddress && setup.address == "192.0.2.10")
        #expect(!setup.canGoBack)
        #expect(Fake().model(full: false, host: "192.0.2.10").step == .signIn)
        #expect(Fake().model(full: true, account: Self.account).step == .discover)
    }

    @Test func leavingEarlyIsNotACompletedSetup() {
        let fake = Fake(), setup = fake.model(full: false)
        setup.close()
        #expect(fake.finished == [false])
    }

    // MARK: Account

    @Test func typedAccountMustBeEightBytes() {
        let setup = Fake().model(full: false)
        setup.choose(host: "192.0.2.10")
        setup.toggleTypedAccount()
        setup.typedAccount = "not an account"
        setup.submitAccount()
        #expect(setup.step == .signIn && setup.accountError != nil)
        setup.typedAccount = "7"
        #expect(setup.accountError == nil)
        setup.typedAccount = "72340172838076673"
        setup.submitAccount()
        #expect(setup.step == .code && setup.accountID == Self.account && setup.typedAccount.isEmpty)
    }

    @Test func accountThatCouldNotBeStoredStaysOnThePageWithTheReason() {
        let setup = Fake().model(full: false)
        setup.choose(host: "192.0.2.10")
        setup.signedIn(Self.account, storageError: "Storage is full")
        #expect(setup.step == .signIn && setup.accountError == "Storage is full")
        setup.submitAccount()
        #expect(setup.step == .code)
    }

    // MARK: Code

    @Test(arguments: [
        ("", "1", "1"), ("1", "12", "12"), ("12", "1", "1"), ("12", "12a", "12"), ("", "1234 5678", "12345678"),
        ("", " 1234-5678\n", "12345678"), ("12", "1212345678", "12345678"), ("12345678", "123456789", "12345678"),
        ("", "123456789012", "12345678"), ("", "١٢٣", ""), ("12", "", ""),
    ])
    func codeKeepsEightDigits(old: String, raw: String, expected: String) {
        #expect(PairingCode.edited(from: old, to: raw) == expected)
    }

    @Test func aDigitAfterARefusedCodeStartsANewOne() {
        #expect(PairingCode.edited(from: "12345678", to: "123456789", replacing: true) == "9")
        #expect(PairingCode.edited(from: "12345678", to: "1234567", replacing: true) == "1234567")
    }

    private func onCode(_ fake: Fake, full: Bool = false) -> SetupModel {
        let setup = fake.model(full: full, host: "192.0.2.10", account: Self.account)
        if full { setup.choose(host: "192.0.2.10") }
        setup.editCode("12345678")
        return setup
    }

    @Test func anIncompleteCodeIsNotSent() async {
        let fake = Fake(), setup = onCode(fake)
        setup.editCode("1234567")
        setup.submitCode()
        #expect(!setup.isPairing && !setup.canSubmitCode)
    }

    @Test func theCodeIsSentOnceAndClearedAfterUse() async {
        let fake = Fake(), setup = onCode(fake, full: true)
        setup.submitCode()
        setup.submitCode()
        #expect(setup.isPairing)
        #expect(setup.editCode("1") == "12345678")
        await settle { setup.paired != nil }
        #expect(fake.pairings.count == 1)
        #expect(setup.code.isEmpty && !setup.canSubmitCode && fake.finished == [true])
    }

    @Test func anAbandonedPairingIsNotSavedAndTheNextWaitsForIt() async {
        let fake = Fake(), setup = onCode(fake)
        fake.holds = true
        setup.submitCode()
        await settle { fake.hold != nil }
        setup.back()
        #expect(setup.step == .code && !setup.isPairing && setup.code.isEmpty)
        setup.editCode("87654321")
        setup.submitCode()
        for _ in 0..<50 { await Task.yield() }
        #expect(fake.pairings.count == 1)
        fake.holds = false
        fake.hold?.resume()
        await settle { !fake.finished.isEmpty }
        #expect(fake.pairings.map(\.code) == ["12345678", "87654321"])
        #expect(fake.saved == ["FIXTURE"])
    }

    // MARK: Errors

    @Test func errorsAreMappedToWhatToDo() {
        #expect(SetupFailure(PairingError(code: -1203, consoleDetail: "Reported Application Reason: (Invalid PSN ID)")) == .wrongAccount)
        #expect(SetupFailure(PairingError(code: -1203, consoleDetail: "HTTP code 403")) == .codeRejected)
        for code: Int32 in [-1202, 7, 8, 9, 15] { #expect(SetupFailure(PairingError(code: code)) == .noAnswer) }
        #expect(SetupFailure(PairingError(code: 4, consoleDetail: "detail")) == .other("Out of memory. (error 4)"))
        #expect(SetupFailure(PairingStoreError.saveFailed) == .other(PairingStoreError.saveFailed.localizedDescription))
    }

    @Test func aRefusedCodeCannotBeSentAgainButAnUnansweredOneCan() async {
        let fake = Fake(), setup = onCode(fake)
        fake.error = PairingError(code: -1203)
        setup.submitCode()
        await settle { setup.failure != nil }
        #expect(setup.failure == .codeRejected && setup.code == "12345678" && !setup.canSubmitCode && !setup.isPairing)
        #expect(setup.editCode("123456780") == "0")
        #expect(setup.failure == nil)
        setup.editCode("12345678")
        setup.submitCode()
        await settle { setup.failure != nil }
        setup.startNewCode()
        #expect(setup.failure == nil && setup.code.isEmpty && setup.step == .code)
        fake.error = PairingError(code: -1202)
        setup.editCode("12345678")
        setup.submitCode()
        await settle { setup.failure != nil }
        #expect(setup.failure == .noAnswer && setup.canSubmitCode)
        #expect(fake.saved.isEmpty)
    }

    @Test func aRefusedAccountIsForgotten() async {
        let fake = Fake(), setup = onCode(fake)
        fake.error = PairingError(code: -1203, consoleDetail: "Invalid PSN ID")
        setup.submitCode()
        await settle { setup.failure != nil }
        #expect(setup.accountID == nil && fake.accounts == [nil])
        setup.changeAccount()
        #expect(setup.step == .signIn && setup.code.isEmpty)
    }

    @Test func aFailedSaveIsReported() async {
        let fake = Fake(), setup = onCode(fake)
        fake.saveError = PairingStoreError.saveFailed
        setup.submitCode()
        await settle { setup.failure != nil }
        #expect(setup.paired == nil && fake.finished.isEmpty)
    }
}
