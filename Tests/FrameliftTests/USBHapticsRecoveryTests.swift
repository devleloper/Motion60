// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import Controllers

struct USBHapticsRecoveryTests {
    private final class Fixture: @unchecked Sendable {
        let lock = NSLock()
        var now: Double = 0
        var attempts = 0
        var stopped = false
    }

    private final class Device: USBHapticsDevice, @unchecked Sendable {
        let fixture: Fixture
        init(_ fixture: Fixture) { self.fixture = fixture }
        func enqueue(_ samples: [Int16]) {}
        func stop() { fixture.lock.withLock { fixture.stopped = true } }
    }

    /// Background attempts finish a moment after `open` returns; the budget is generous for loaded CI hosts.
    private func eventually(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            if Date() > deadline { return false }
            Thread.sleep(forTimeInterval: 0.001)
        }
        return true
    }

    @Test func retriesAfterTheAudioDeviceAppears() {
        let fixture = Fixture()
        let firstAttempt = DispatchSemaphore(value: 0)
        let secondAttempt = DispatchSemaphore(value: 0)
        let recovery = USBHapticsRecovery(clock: { fixture.lock.withLock { fixture.now } }) {
            let count = fixture.lock.withLock { fixture.attempts += 1; return fixture.attempts }
            if count == 1 { firstAttempt.signal(); return nil }
            secondAttempt.signal()
            return Device(fixture)
        }
        #expect(recovery.poll() == nil)
        #expect(firstAttempt.wait(timeout: .now() + 5) == .success)
        for _ in 0..<5 { #expect(recovery.poll() == nil) }
        #expect(fixture.lock.withLock { fixture.attempts } == 1)
        fixture.lock.withLock { fixture.now = 1 }
        var device: (any USBHapticsDevice)?
        #expect(eventually {
            device = recovery.poll()
            return device != nil
        })
        #expect(secondAttempt.wait(timeout: .now() + 5) == .success)
        fixture.lock.withLock { fixture.now = 10 }
        #expect(recovery.poll() == nil)
        #expect(fixture.lock.withLock { fixture.attempts } == 2)
        device?.stop()
        recovery.stop()
    }

    @Test func closingWhileOpeningDisposesTheLateDevice() {
        let fixture = Fixture()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let recovery = USBHapticsRecovery {
            entered.signal()
            _ = release.wait(timeout: .now() + 5)
            return Device(fixture)
        }
        #expect(recovery.poll() == nil)
        #expect(entered.wait(timeout: .now() + 5) == .success)
        recovery.stop()
        release.signal()
        #expect(eventually { fixture.lock.withLock { fixture.stopped } })
        #expect(recovery.poll() == nil)
    }

    @Test func stopsRetryingAfterTheLastAttemptFindsNothing() {
        let fixture = Fixture()
        let gaveUp = DispatchSemaphore(value: 0)
        let recovery = USBHapticsRecovery(clock: { fixture.lock.withLock { fixture.now } },
                                          onGiveUp: { gaveUp.signal() }) {
            fixture.lock.withLock { fixture.attempts += 1 }
            return nil
        }
        for second in 0..<USBHapticsRecovery.maxAttempts {
            fixture.lock.withLock { fixture.now = Double(second) }
            #expect(eventually {
                _ = recovery.poll()
                return fixture.lock.withLock { fixture.attempts } == second + 1
            })
        }
        #expect(gaveUp.wait(timeout: .now() + 5) == .success)
        fixture.lock.withLock { fixture.now = 1000 }
        #expect(recovery.poll() == nil)
        #expect(fixture.lock.withLock { fixture.attempts } == USBHapticsRecovery.maxAttempts)
    }
}
