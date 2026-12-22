// SPDX-License-Identifier: AGPL-3.0-only
import Testing
@testable import RemotePlay

struct ConsolePairingTests {
    @Test func consoleRejectingTheAccountIsRecognisedFromItsReason() {
        let wrongAccount = PairingError(code: -1203, consoleDetail: "Regist received HTTP code 403; Reported Application Reason: 0x80108b09 (Invalid PSN ID)")
        let otherRejection = PairingError(code: -1203, consoleDetail: "Regist received HTTP code 403")
        #expect(wrongAccount.isWrongAccount)
        #expect(!otherRejection.isWrongAccount)
        #expect(!PairingError(code: -1202).isWrongAccount)
    }
}
