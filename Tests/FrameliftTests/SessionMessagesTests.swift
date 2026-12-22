// SPDX-License-Identifier: AGPL-3.0-only
import Testing
@testable import RemotePlay

struct SessionMessagesTests {
    @Test func failureAlertNamesTheErrorCodeOnce() {
        #expect(SessionMessages.errorMessageWithCode(6) == "Network error. (error 6)")
        #expect(SessionMessages.errorMessageWithCode(5) == "Error 5.")
        #expect(SessionMessages.errorMessageWithCode(-9999) == "Error -9999.")
    }

    @Test func quitMessagesFollowChiakisQuitReasons() {
        #expect(SessionMessages.quitMessage(reason: QuitReason.none.rawValue) == "The session ended.")
        #expect(SessionMessages.quitMessage(reason: QuitReason.remotePlayInUse.rawValue) == "Remote Play is already in use on another device.")
        #expect(SessionMessages.quitMessage(reason: QuitReason.psnRegistFailed.rawValue).hasPrefix("PSN registration failed"))
        #expect(SessionMessages.quitMessage(reason: 14) == "The session ended (reason 14).")
        #expect(SessionMessages.quitMessage(reason: QuitReason.sessionRequestUnknown.rawValue, internet: true).contains("online"))
    }
}
