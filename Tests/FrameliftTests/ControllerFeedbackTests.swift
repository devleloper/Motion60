// SPDX-License-Identifier: AGPL-3.0-only
import Testing
@testable import Controllers

struct ControllerFeedbackEnvelopeTests {
    @Test func envelopeIsDoubledRMSPerChannelCappedAtOne() {
        let level = ControllerFeedback.envelope(of: [8192, 0, -8192, 32767])
        #expect(level?.l == 0.5)
        #expect(level?.r == 1)
    }

    @Test func packetWithoutAWholeStereoFrameHasNoEnvelope() {
        #expect(ControllerFeedback.envelope(of: []) == nil)
        #expect(ControllerFeedback.envelope(of: [1000]) == nil)
    }
}
