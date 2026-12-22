// SPDX-License-Identifier: AGPL-3.0-only
// Runs FramePacer on the display-link grid: one decision per vsync, a commit-deadline timer while
// a generated frame is still running, and a second decision for a vsync that had nothing to show
// when something becomes ready before its deadline (late latch).
// Render thread only. The clock and the deadline timer are injected, so tests run it on virtual time.
import Foundation

final class PresentScheduler {
    /// A display-link vsync: target glass time, grid period and the latest commit time (host s).
    struct Vsync: Equatable {
        var target: Double
        var refresh: Double
        var deadline: Double
    }

    let pacer = FramePacer()
    /// Show the pair's real or generated frame (`.real` or `.generated`) on `vsync`.
    var onPresent: (PacerDecision, Vsync) -> Void = { _, _ in }
    /// The commit deadline of pair `id`'s generated slot passed; its real frame takes the slot.
    var onMissedDeadline: (UInt64) -> Void = { _ in }

    private let clock: () -> Double
    private let scheduleDeadline: (Double, @escaping () -> Void) -> (() -> Void)
    /// The generated frame being waited for, and how to cancel its deadline timer.
    private var wait: (id: UInt64, vsync: Vsync, cancelTimer: () -> Void)?
    /// The last vsync when nothing was shown on it: something that becomes ready before its
    /// commit deadline is still presented on that vsync (no fixed added delay).
    private var held: Vsync?

    /// The pair whose generated frame the scheduler is waiting for, until its commit deadline.
    var waitingFor: UInt64? { wait?.id }

    /// `clock`: host seconds. `scheduleDeadline(time, fire)` runs `fire` at host time `time` on
    /// this thread and returns a function that cancels it.
    init(clock: @escaping () -> Double, scheduleDeadline: @escaping (Double, @escaping () -> Void) -> (() -> Void)) {
        self.clock = clock
        self.scheduleDeadline = scheduleDeadline
    }

    /// The display-link callback for the vsync at `target`.
    func displayTick(target: Double, refresh: Double) {
        if let stale = wait {
            // The old timer missed its callback window. Let this tick choose the current real
            // frame instead of submitting an obsolete slot immediately before the new one.
            cancelWait()
            pacer.abandonWait(id: stale.id, target: stale.vsync.target)
        }
        held = nil
        // Commit deadline for this vsync: just before the next callback (NSView.displayLink calls
        // back about a refresh before its target), and never later than target - commit lead.
        let deadline = min(target - pacer.commitLead, clock() + refresh - 0.0015)
        let vsync = Vsync(target: target, refresh: refresh, deadline: deadline)
        decide(pacer.tick(target: target, refresh: refresh, deadline: deadline), on: vsync)
    }

    /// A real frame was added to the pacer: it may still make the vsync that had nothing.
    func frameQueued() {
        revisitHeldVsync()
    }

    /// The pacer now knows whether pair `id`'s generated frame can be shown.
    func generatedFrameDecided(_ id: UInt64) {
        if !resolveWait(id) { revisitHeldVsync() }
    }

    /// Forget the vsync in progress (reset, display change, stall).
    func forgetVsync() {
        cancelWait()
        held = nil
    }

    private func decide(_ decision: PacerDecision, on vsync: Vsync) {
        switch decision {
        case .hold:
            held = vsync
        case .real, .generated:
            onPresent(decision, vsync)
        case let .waitForMid(id, _, deadline):
            let cancelTimer = scheduleDeadline(deadline) { [weak self] in self?.waitExpired(id: id) }
            wait = (id, vsync, cancelTimer)
        }
    }

    private func resolveWait(_ id: UInt64) -> Bool {
        guard let pending = wait, pending.id == id else { return false }
        cancelWait()
        decide(pacer.resolveWait(id: id, target: pending.vsync.target, now: clock()), on: pending.vsync)
        return true
    }

    /// Re-run the decision for the held vsync if its commit deadline is still ahead.
    private func revisitHeldVsync() {
        guard let vsync = held, wait == nil, clock() < vsync.deadline else { return }
        held = nil
        decide(pacer.tick(target: vsync.target, refresh: vsync.refresh, deadline: vsync.deadline, recheck: true), on: vsync)
    }

    private func waitExpired(id: UInt64) {
        guard let pending = wait, pending.id == id else { return }
        cancelWait()
        let decision = pacer.expireWait(id: id, target: pending.vsync.target, now: clock())
        if case .real = decision { onMissedDeadline(id) }
        decide(decision, on: pending.vsync)
    }

    private func cancelWait() {
        wait?.cancelTimer()
        wait = nil
    }
}
