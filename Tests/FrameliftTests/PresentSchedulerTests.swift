// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import Presentation

/// PresentScheduler on virtual time: what reaches the presenter, on which vsync, and when the
/// commit-deadline timer runs.
struct PresentSchedulerTests {
    private let refresh = 1.0 / 60
    private let clock = VirtualRenderClock()
    private let scheduler: PresentScheduler
    private let log = Log()
    private var presents: [(decision: PacerDecision, target: Double)] { log.presents }

    private final class Log {
        var presents: [(decision: PacerDecision, target: Double)] = []
        var missedDeadlines: [UInt64] = []
    }

    init() {
        scheduler = clock.makeScheduler()
        scheduler.onPresent = { [log] decision, vsync in log.presents.append((decision, vsync.target)) }
        scheduler.onMissedDeadline = { [log] id in log.missedDeadlines.append(id) }
    }

    /// A display-link callback one refresh before `target`, as NSView.displayLink makes them.
    private func tick(_ target: Double) {
        clock.now = target - refresh
        scheduler.displayTick(target: target, refresh: refresh)
    }

    /// A pair whose generated frame is still running when its slot's vsync comes.
    private func waitForPair() -> Double {
        scheduler.pacer.frameArrived(id: 1, decodedTime: 1, generated: 1)
        let target = 1 + 2 * refresh
        tick(target)
        return target
    }

    @Test func frameArrivingBeforeTheCommitDeadlineMakesTheHeldVsync() {
        let target = 1.0
        tick(target)
        #expect(presents.isEmpty)

        clock.now = target - 0.005
        scheduler.pacer.frameArrived(id: 1, decodedTime: clock.now, generated: 0)
        scheduler.frameQueued()
        #expect(presents.map(\.decision) == [.real(id: 1, early: false)])
        #expect(presents.map(\.target) == [target])
    }

    @Test func frameArrivingAfterTheCommitDeadlineWaitsForTheNextVsync() {
        let target = 1.0
        tick(target)
        clock.now = target - scheduler.pacer.commitLead
        scheduler.pacer.frameArrived(id: 1, decodedTime: clock.now, generated: 0)
        scheduler.frameQueued()
        #expect(presents.isEmpty)

        tick(target + refresh)
        #expect(presents.map(\.target) == [target + refresh])
    }

    @Test func waitArmsATimerAtTheCommitDeadline() {
        let target = waitForPair()
        #expect(scheduler.waitingFor == 1)
        #expect(clock.nextTimer == target - scheduler.pacer.commitLead)
        #expect(presents.isEmpty)
    }

    /// A callback two refreshes ahead of its target commits before the next callback, not at
    /// target - commit lead.
    @Test func earlyCallbackMovesTheCommitDeadlineBeforeTheNextCallback() {
        scheduler.pacer.frameArrived(id: 1, decodedTime: 1, generated: 1)
        let target = 1 + 2 * refresh
        clock.now = target - 2 * refresh
        scheduler.displayTick(target: target, refresh: refresh)
        #expect(clock.nextTimer == clock.now + refresh - 0.0015)
    }

    @Test func generatedFrameDecidedBeforeTheDeadlineIsShownOnTheWaitedVsync() {
        let target = waitForPair()
        clock.now = target - 0.004
        #expect(scheduler.pacer.midFinished(id: 1, ok: true))
        scheduler.generatedFrameDecided(1)
        #expect(presents.map(\.decision) == [.generated(id: 1, index: 0)])
        #expect(presents.map(\.target) == [target])
        #expect(clock.pendingTimers == 0)
        #expect(scheduler.waitingFor == nil)
    }

    @Test func expiredWaitShowsTheRealFrameEarlyAndReportsTheMissedDeadline() {
        let target = waitForPair()
        clock.fireNextTimer()
        #expect(presents.map(\.decision) == [.real(id: 1, early: true)])
        #expect(presents.map(\.target) == [target])
        #expect(log.missedDeadlines == [1])
        #expect(scheduler.waitingFor == nil)
    }

    /// A timer that has not fired by the next callback is stale: that callback decides, and the
    /// old slot is never submitted.
    @Test func nextTickAbandonsAWaitWhoseTimerDidNotFire() {
        let target = waitForPair()
        tick(target + refresh)
        #expect(presents.map(\.decision) == [.real(id: 1, early: false)])
        #expect(presents.map(\.target) == [target + refresh])
        #expect(clock.pendingTimers == 0)
        #expect(log.missedDeadlines.isEmpty)
    }

    /// At 120 Hz a 60 fps generated image covers two vsyncs. A wait whose timer never fired gives
    /// up its slot: the next callback must not wait for the same generated frame again, one
    /// vsync late.
    @Test func abandonedWaitIsNotRetriedOnTheNextVsync() throws {
        let refresh = 1.0 / 120
        scheduler.pacer.setSourceInterval(1.0 / 30)
        scheduler.pacer.frameArrived(id: 1, decodedTime: 1, generated: 1)
        var target = 1.0
        while scheduler.waitingFor == nil, target < 1.1 {
            target += refresh
            clock.now = target - refresh
            scheduler.displayTick(target: target, refresh: refresh)
        }
        try #require(scheduler.waitingFor == 1)

        clock.now = target
        scheduler.displayTick(target: target + refresh, refresh: refresh)
        #expect(scheduler.waitingFor == nil)
        #expect(clock.pendingTimers == 0)
        #expect(presents.isEmpty)
    }

    @Test func forgettingTheVsyncCancelsTheWaitAndItsTimer() {
        _ = waitForPair()
        scheduler.forgetVsync()
        #expect(clock.pendingTimers == 0)
        #expect(scheduler.waitingFor == nil)
        #expect(presents.isEmpty)
    }

    /// After a reset or display change, a frame arriving before the old vsync's deadline waits
    /// for the next callback instead of going out on a vsync of the old grid.
    @Test func forgettingTheVsyncDropsTheHeldVsync() {
        let target = 1.0
        tick(target)
        scheduler.forgetVsync()

        clock.now = target - 0.005
        scheduler.pacer.frameArrived(id: 1, decodedTime: clock.now, generated: 0)
        scheduler.frameQueued()
        #expect(presents.isEmpty)
    }
}
