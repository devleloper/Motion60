// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import Presentation

/// PresentScheduler and FramePacer run on virtual time: the display link ticks, frames decode,
/// generated frames finish and commit-deadline timers fire, in time order. Glass time is the vsync
/// target plus a present backlog: a stall adds one refresh, a vsync with no commit drains one.
/// `tvLag`: the glass is one refresh after that (TV / compositor latency no drain removes), except
/// the first present after an empty vsync and the first `onTimePresents`, which land on target.
/// `generated`: generated frames per pair (1: 60 fps output, 3: 120 fps output). `tickEvery`: the
/// display link calls back every n refreshes but reports the panel's refresh (a pinned link).
/// `halfRateFrom`: the source runs at 60 fps without generated frames until then (a 60 fps stream
/// before repeat detection finds the 30 fps game in it), then at `fps` with them.
/// `settleAt`: glass time (s) from which latency, intervals and holds are recorded.
private struct PacerRun {
    var a2p: [(t: Double, ms: Double)] = []  // arrival -> glass of real frames after settleAt
    var realIntervals: [Int] = []  // in panel refreshes
    var counters = PacerCounters()
    var rescues = 0
    var earlierSteps: [Double] = []  // vsync times of phase steps
    var laterSteps: [Double] = []
    var drains: [Double] = []
    var holds: [Int] = []  // refreshes each committed image stayed up (after settleAt)
    var generatedPerPair: [Int] = []  // generated images shown before each real frame (after settleAt)

    /// How many images were held each number of refreshes (for failure messages).
    var holdCounts: [Int: Int] { Dictionary(grouping: holds) { $0 }.mapValues(\.count) }

    /// Later steps within `window` s after an earlier step (earlier/later flapping).
    func flaps(within window: Double = 10) -> Int {
        laterSteps.filter { later in earlierSteps.contains { later > $0 && later - $0 < window } }.count
    }

    func mean(_ from: Double, _ to: Double) -> Double {
        let latencies = a2p.filter { $0.t >= from && $0.t < to }.map(\.ms)
        return latencies.reduce(0, +) / Double(max(1, latencies.count))
    }

    /// Least-squares slope of a2p over time (ms per s).
    var slope: Double {
        let n = Double(a2p.count)
        let mt = a2p.map(\.t).reduce(0, +) / n, ma = a2p.map(\.ms).reduce(0, +) / n
        let cov = a2p.reduce(0) { $0 + ($1.t - mt) * ($1.ms - ma) }
        let varT = a2p.reduce(0) { $0 + ($1.t - mt) * ($1.t - mt) }
        return cov / varT
    }
}

/// The render thread's clock and deadline timers, on virtual time.
final class VirtualRenderClock {
    var now = 0.0
    private var timers: [(id: Int, at: Double, fire: () -> Void)] = []
    private var lastID = 0

    /// PresentScheduler's `scheduleDeadline`.
    func schedule(at time: Double, _ fire: @escaping () -> Void) -> () -> Void {
        lastID += 1
        let id = lastID
        timers.append((id, time, fire))
        return { [weak self] in self?.timers.removeAll { $0.id == id } }
    }

    /// When the earliest timer fires.
    var nextTimer: Double? { timers.map(\.at).min() }
    var pendingTimers: Int { timers.count }

    /// Fires the earliest timer at its own time.
    func fireNextTimer() {
        guard let next = timers.indices.min(by: { timers[$0].at < timers[$1].at }) else { return }
        let timer = timers.remove(at: next)
        now = timer.at
        timer.fire()
    }

    func makeScheduler() -> PresentScheduler {
        PresentScheduler(clock: { [unowned self] in now }, scheduleDeadline: { [unowned self] in schedule(at: $0, $1) })
    }
}

private func simulatePacer(
    fps: Double, hz: Double = 60, seconds: Double, generated: Int = 1, tickEvery: Int = 1,
    interpMs: (Double) -> Double, stallAt: Double? = nil, lagStepAt: Double? = nil,
    tvLag: Bool = false, onTimePresents: Int = 0, seed: UInt64 = 7,
    gridPhase: Double = 0.0037, sourceInterval: ((Double) -> Double)? = nil,
    halfRateFrom: Double? = nil, settleAt: Double = 1
) -> PacerRun {
    var rng = seed
    func uniform() -> Double { rng = rng &* 6364136223846793005 &+ 1442695040888963407; return Double(rng >> 11) / Double(1 << 53) }
    func gauss() -> Double { let u = max(1e-12, uniform()), v = uniform(); return (-2 * log(u)).squareRoot() * cos(2 * .pi * v) }

    struct Frame { var id: UInt64; var arrival: Double; var decoded: Double; var midDone: Double; var anchor = 0.0 }
    var frames: [Frame] = []
    var t = 0.1
    while t < seconds + 0.2 {
        let arrival = t + gauss() * 0.0015
        let decoded = arrival + 0.0025
        let interp = max(0.003, (interpMs(t) + gauss()) / 1000)
        frames.append(Frame(id: UInt64(frames.count + 1), arrival: arrival, decoded: decoded, midDone: decoded + interp))
        t += t < (halfRateFrom ?? 0) ? 1.0 / 60 : (sourceInterval?(t) ?? 1 / fps)
    }

    let clock = VirtualRenderClock()
    let scheduler = clock.makeScheduler()
    let pacer = scheduler.pacer
    pacer.setSourceInterval(halfRateFrom == nil ? 1 / fps.rounded() : 1.0 / 60)
    pacer.generatesFrames = halfRateFrom == nil
    let period = 1 / hz * Double(tickEvery), lead = pacer.commitLead
    var run = PacerRun()
    var next = 0
    var pending: [Frame] = []
    var committed = false
    var backlog = 0, stalled = false
    var inFlight: [(glass: Double, target: Double)] = []
    var lastRealGlass: Double?
    var previousEmpty = false, presents = 0
    var lastImageGlass: Double?
    var generatedSinceReal = 0
    func noteImage(_ glass: Double) {
        if glass > settleAt, let last = lastImageGlass { run.holds.append(Int(((glass - last) * hz).rounded())) }
        lastImageGlass = glass
    }
    // `lagStepAt` adds a lasting one-refresh lag that no drain removes (display / compositor change).
    func glassTime(_ target: Double) -> Double {
        presents += 1
        let tv = tvLag && !previousEmpty && presents > onTimePresents ? period : 0.0003 * (tvLag ? 1 : 0)
        return target + Double(backlog) * period + (lagStepAt.map { target >= $0 ? period : 0 } ?? 0) + tv
    }

    scheduler.onPresent = { decision, vsync in
        let target = vsync.target
        switch decision {
        case let .real(id, _):
            if let stall = stallAt, !stalled, target >= stall { backlog += 1; stalled = true }
            let glass = glassTime(target)
            committed = true
            inFlight.append((glass, target))
            if glass > settleAt, let frame = frames.first(where: { $0.id == id }) {
                run.a2p.append((glass, (glass - frame.arrival) * 1000))
                if let last = lastRealGlass { run.realIntervals.append(Int(((glass - last) * hz).rounded())) }
            }
            lastRealGlass = glass
            noteImage(glass)
            if glass > settleAt { run.generatedPerPair.append(generatedSinceReal) }
            generatedSinceReal = 0
        case .generated:
            committed = true
            let glass = glassTime(target)
            inFlight.append((glass, target))
            noteImage(glass)
            generatedSinceReal += 1
        case .hold, .waitForMid:
            Issue.record("PresentScheduler presents only real and generated frames")
        }
    }

    /// Decodes, generated-frame completions and deadline timers up to `time`, in time order.
    func deliver(upTo time: Double) {
        while true {
            let nextArrival = next < frames.count ? frames[next].decoded : .infinity
            let nextMid = pending.map(\.midDone).min() ?? .infinity
            let nextTimer = clock.nextTimer ?? .infinity
            let at = min(nextArrival, nextMid, nextTimer)
            if at > time { return }
            if nextArrival <= nextMid && nextArrival <= nextTimer {
                clock.now = nextArrival
                var frame = frames[next]; next += 1
                if let from = halfRateFrom, !pacer.generatesFrames, frame.decoded >= from {
                    pacer.setSourceInterval(1 / fps.rounded())
                    pacer.generatesFrames = true
                }
                let pairGenerated = frame.id > 1 && pacer.generatesFrames ? generated : 0
                // The engine takes the anchor when it starts the pair.
                frame.anchor = pacer.frameArrived(id: frame.id, decodedTime: frame.decoded, generated: pairGenerated)
                if pairGenerated > 0 { pending.append(frame) }
                scheduler.frameQueued()
            } else if nextMid <= nextTimer {
                clock.now = nextMid
                let frame = pending.remove(at: pending.firstIndex { $0.midDone == nextMid }!)
                pacer.noteReadyOffset(frame.midDone - frame.anchor)
                if pacer.midFinished(id: frame.id, ok: true) { scheduler.generatedFrameDecided(frame.id) }
            } else {
                // A wait that runs out: a frame still being generated stands in (a blend), so
                // the slot shows it rather than the real frame early.
                if let id = scheduler.waitingFor, pending.contains(where: { $0.id == id }) {
                    run.rescues += 1
                    pacer.midFinished(id: id, ok: true)
                }
                clock.fireNextTimer()
            }
        }
    }

    var refreshIndex = 0
    while gridPhase + Double(refreshIndex) * period < seconds {
        let target = gridPhase + Double(refreshIndex) * period
        committed = false
        while let present = inFlight.first, present.glass <= target - period {
            inFlight.removeFirst()
            pacer.notePresented(target: present.target, presented: present.glass)
        }
        deliver(upTo: target - period)
        let seen = pacer.counters
        // The callback comes one reported refresh before its target: the commit deadline is then
        // target - commitLead.
        clock.now = target - 1 / hz
        scheduler.displayTick(target: target, refresh: 1 / hz)
        deliver(upTo: target - lead)
        if !committed && backlog > 0 { backlog -= 1 }
        previousEmpty = !committed
        let counters = pacer.counters
        if counters.phaseEarlier > seen.phaseEarlier { run.earlierSteps.append(target) }
        if counters.phaseLater > seen.phaseLater { run.laterSteps.append(target) }
        if counters.queueDrains > seen.queueDrains { run.drains.append(target) }
        refreshIndex += 1
    }
    run.counters = pacer.counters
    return run
}

struct FramePacerTests {
    @Test(arguments: [60.0, 120, 144, 180])
    func followsDisplayAcrossPhaseBoundaries(hz: Double) {
        for phase in [0.01, 0.24, 0.49, 0.74, 0.99] {
            let run = simulatePacer(fps: 30, hz: hz, seconds: 21, interpMs: { _ in 10 }, gridPhase: phase / hz)
            #expect(run.counters.droppedReal == 0, "\(hz) Hz phase \(phase): real drops")
            #expect(abs(run.slope) < 0.3, "\(hz) Hz phase \(phase): latency grows \(run.slope) ms/s")
            let lower = Int((hz / 60).rounded(.down)), upper = Int((hz / 60).rounded(.up))
            #expect(run.holds.filter { $0 < lower || $0 > upper }.count <= 4, "\(hz) Hz: \(run.holdCounts)")
        }
    }
    @Test func sourceHitchesDoNotLeavePersistentLatency() {
        let run = simulatePacer(
            fps: 30, hz: 120, seconds: 41, interpMs: { _ in 10 },
            sourceInterval: { t in
                t >= 10 && t < 10.02 ? 0.05 : 1 / 30
            })
        #expect(run.mean(25, 40) <= run.mean(3, 9) + 2)
        #expect(run.counters.droppedReal == 0)
    }
    @Test func failedMidpointReleasesPendingPresentation() throws {
        let pacer = FramePacer()
        pacer.generatesFrames = true
        pacer.frameArrived(id: 1, decodedTime: 1, generated: 1)
        let period = 1.0 / 60
        let target = try #require(
            (0..<8).map { 1 + Double($0) * period }.first { target in
                if case .waitForMid(id: 1, index: 0, deadline: _) = pacer.tick(target: target, refresh: period, deadline: target) {
                    return true
                }
                return false
            })
        pacer.midFinished(id: 1, ok: false)
        guard case .real(id: 1, early: true) = pacer.resolveWait(id: 1, target: target, now: target - pacer.commitLead) else {
            Issue.record("Failed interpolation must release the real frame immediately")
            return
        }
        #expect(pacer.entries.isEmpty)
    }

    /// A stalled render thread can deliver the interpolation completion before the expired
    /// timer. Replaying its old midpoint would put it ahead of the real frame due now.
    @Test(arguments: [60.0, 120])
    func lateMidpointKeepsRealFrameForCurrentTick(hz: Double) {
        let pacer = FramePacer()
        let refresh = 1 / hz, target = 1 + 1.0 / 30
        pacer.frameArrived(id: 1, decodedTime: 1, generated: 1)
        #expect(pacer.tick(target: target, refresh: refresh) == .waitForMid(id: 1, index: 0, deadline: target - pacer.commitLead))
        let currentTarget = target + Double(pacer.imageSteps(generated: 1)) * refresh

        pacer.midFinished(id: 1, ok: true)
        #expect(pacer.resolveWait(id: 1, target: target, now: currentTarget - pacer.commitLead) == .hold)
        #expect(pacer.entries.map(\.id) == [1])
        #expect(pacer.tick(target: currentTarget, refresh: refresh) == .real(id: 1, early: false))
        #expect(pacer.counters.droppedReal == 0)
    }

    /// The fallback timer can also be delayed past the target. It must leave the real frame
    /// queued for the next valid slot instead of consuming it on an obsolete presentation.
    @Test(arguments: [false, true])
    func overdueTimerDoesNotConsumeRealFrame(midReady: Bool) {
        let pacer = FramePacer()
        let refresh = 1.0 / 60, target = 1 + 2 * refresh
        pacer.frameArrived(id: 1, decodedTime: 1, generated: 1)
        #expect(pacer.tick(target: target, refresh: refresh) == .waitForMid(id: 1, index: 0, deadline: target - pacer.commitLead))
        if midReady { pacer.midFinished(id: 1, ok: true) }

        #expect(pacer.expireWait(id: 1, target: target, now: target) == .hold)
        #expect(pacer.entries.map(\.id) == [1])
        #expect(pacer.tick(target: target + refresh, refresh: refresh) == .real(id: 1, early: false))
        #expect(pacer.entries.isEmpty)
    }

    /// A new display callback replaces the previous wait, even if its old target is still
    /// ahead of wall time. Only the new slot is submitted; normal generation then resumes.
    @Test func newerDisplayTickAbandonsOldWaitWithoutDelayingCadence() {
        let pacer = FramePacer()
        let refresh = 1.0 / 60, target = 1 + 2 * refresh
        pacer.frameArrived(id: 1, decodedTime: 1, generated: 1)
        #expect(pacer.tick(target: target, refresh: refresh) == .waitForMid(id: 1, index: 0, deadline: target - pacer.commitLead))

        pacer.abandonWait(id: 1, target: target)
        #expect(pacer.tick(target: target + refresh, refresh: refresh) == .real(id: 1, early: false))
        pacer.frameArrived(id: 2, decodedTime: 1 + 2 * refresh, generated: 1)
        pacer.midFinished(id: 2, ok: true)
        #expect(pacer.tick(target: target + 2 * refresh, refresh: refresh) == .generated(id: 2, index: 0))
        #expect(pacer.tick(target: target + 3 * refresh, refresh: refresh) == .real(id: 2, early: false))
        #expect(pacer.counters.droppedReal == 0)
        #expect(pacer.counters.phaseLater == 0)
    }

    @Test func abandoningSameWaitTwiceKeepsLaterGeneratedSlots() {
        let pacer = FramePacer()
        let refresh = 1.0 / 120, target = 1 + 4 * refresh
        pacer.frameArrived(id: 1, decodedTime: 1, generated: 3)
        #expect(pacer.tick(target: target, refresh: refresh) == .waitForMid(id: 1, index: 0, deadline: target - pacer.commitLead))

        pacer.abandonWait(id: 1, target: target)
        pacer.abandonWait(id: 1, target: target)
        pacer.midFinished(id: 1, ok: true)
        #expect(pacer.tick(target: target + refresh, refresh: refresh) == .generated(id: 1, index: 1))
        #expect(pacer.tick(target: target + 2 * refresh, refresh: refresh) == .generated(id: 1, index: 2))
        #expect(pacer.tick(target: target + 3 * refresh, refresh: refresh) == .real(id: 1, early: false))
        #expect(pacer.counters.droppedReal == 0)
    }

    /// A 30 fps game found in a 60 fps stream on 120 Hz: images are held two refreshes each from
    /// the first pairs on, and latency matches a stream that was 30 fps from the start. (With the
    /// interval left to converge at 2% a frame: ~100 images held 1 or 3 refreshes, a2p +7 ms.)
    @Test func sourceIntervalChangeResetsPacerTiming() {
        let switched = simulatePacer(fps: 30, hz: 120, seconds: 21, interpMs: { _ in 12 }, halfRateFrom: 5, settleAt: 5.5)
        let steady = simulatePacer(fps: 30, hz: 120, seconds: 21, interpMs: { _ in 12 }, settleAt: 5.5)
        // One phase step at the new grid phase is allowed, as in followsDisplayAcrossPhaseBoundaries.
        #expect(switched.holds.filter { $0 != 2 }.count <= 2, "holds \(switched.holdCounts)")
        #expect(switched.realIntervals.filter { $0 != 4 }.count <= 2)
        #expect(switched.generatedPerPair.allSatisfy { $0 == 1 })
        #expect(switched.mean(5.5, 21) <= steady.mean(5.5, 21) + 1, "a2p \(switched.mean(5.5, 21)) ms vs \(steady.mean(5.5, 21)) ms")
    }

    /// Interpolation and the scene-cut test finish in either order; the generated frame is ready
    /// only once both have, and never across a cut.
    @Test(arguments: [false, true])
    func generatedFrameWaitsForSceneCutTest(isCut: Bool) {
        let pacer = FramePacer()
        let refresh = 1.0 / 60, target = 1 + 2 * refresh
        pacer.frameArrived(id: 1, decodedTime: 1, generated: 1)
        pacer.awaitSceneCut(id: 1)
        #expect(pacer.tick(target: target, refresh: refresh) == .waitForMid(id: 1, index: 0, deadline: target - pacer.commitLead))

        #expect(!pacer.midFinished(id: 1, ok: true))
        #expect(pacer.sceneCutChecked(id: 1, isCut: isCut))
        let shown = pacer.resolveWait(id: 1, target: target, now: target - pacer.commitLead)
        #expect(shown == (isCut ? .real(id: 1, early: true) : .generated(id: 1, index: 0)))
    }

    @Test func sceneCutBeforeInterpolationFailsThePair() {
        let pacer = FramePacer()
        let refresh = 1.0 / 60, target = 1 + 2 * refresh
        pacer.frameArrived(id: 1, decodedTime: 1, generated: 1)
        pacer.awaitSceneCut(id: 1)
        #expect(pacer.sceneCutChecked(id: 1, isCut: true))
        #expect(!pacer.midFinished(id: 1, ok: true))
        #expect(pacer.tick(target: target, refresh: refresh) == .real(id: 1, early: true))
    }

    /// A commit deadline that passes while the scene-cut test is still running shows the real
    /// frame, even though the generated one is finished.
    @Test func unknownSceneCutAtDeadlineShowsRealFrame() {
        let pacer = FramePacer()
        let refresh = 1.0 / 60, target = 1 + 2 * refresh
        pacer.frameArrived(id: 1, decodedTime: 1, generated: 1)
        pacer.awaitSceneCut(id: 1)
        #expect(pacer.tick(target: target, refresh: refresh) == .waitForMid(id: 1, index: 0, deadline: target - pacer.commitLead))
        pacer.midFinished(id: 1, ok: true)
        #expect(pacer.expireWait(id: 1, target: target, now: target - pacer.commitLead) == .real(id: 1, early: true))
    }

    @Test func resetsInterpolationBudgetOnlyWhenRequested() {
        let pacer = FramePacer()
        let startup = pacer.budget
        for _ in 0..<10 { pacer.noteReadyOffset(0.03) }
        let learned = pacer.budget
        #expect(learned > startup)

        pacer.reset(keepingBudget: true)
        #expect(pacer.budget == learned)

        pacer.reset()
        pacer.noteReadyOffset(0.012)
        #expect(pacer.budget == startup)
    }

    /// 29.97 fps on 60.00 Hz beats by one refresh every ~16.7 s. Smooth mode must follow it with
    /// single 50 ms steps and never let the phase creep later: no latency growth over 60 s.
    @Test func smoothHasNoLatencyGrowthAt2997On60() {
        let run = simulatePacer(fps: 29.97, seconds: 61, interpMs: { _ in 12.4 })
        #expect(run.a2p.count > 1700)
        // No trend: the sawtooth averages out (a creeping phase gains >= 16.7 ms per minute).
        #expect(abs(run.slope) < 0.1, "a2p trend \(run.slope) ms/s")
        // Later windows are no worse than earlier ones.
        let firstHalf = run.a2p.filter { $0.t < 31 }.map(\.ms).max()!
        let secondHalf = run.a2p.filter { $0.t >= 31 }.map(\.ms).max()!
        #expect(secondHalf <= firstHalf + 2, "max a2p \(firstHalf) -> \(secondHalf) ms")
        // Bounded to the one refresh the beat forces (plus arrival jitter).
        let sorted = run.a2p.map(\.ms).sorted()
        let spread = sorted[sorted.count * 99 / 100] - sorted[sorted.count / 100]
        #expect(spread < 1000.0 / 60 + 6, "a2p p1..p99 spread \(spread) ms")
        // Even cadence: 33 ms, plus one 50 ms step per beat.
        #expect(run.realIntervals.allSatisfy { $0 == 2 || $0 == 3 })
        #expect(run.realIntervals.filter { $0 == 3 }.count <= 5)
        #expect(run.counters.phaseEarlier == 0)
    }

    /// 30 fps on 60 Hz with slack: perfectly even 33 ms intervals and no missed deadlines.
    @Test func smoothHoldsEvenCadenceAt30On60() {
        let run = simulatePacer(fps: 30, seconds: 31, interpMs: { _ in 10 })
        #expect(run.realIntervals.allSatisfy { $0 == 2 })
        #expect(run.rescues == 0)
        #expect(run.counters.phaseLater == 0)
    }

    /// A 0.5 s GPU slowdown pushes the phase one refresh later; once the budget is back, one
    /// 17 ms step returns it to the minimum.
    @Test func smoothReturnsToMinimumPhaseAfterSlowdown() {
        let run = simulatePacer(fps: 30, seconds: 61, interpMs: { $0 >= 20 && $0 < 20.5 ? 30 : 10 })
        let before = run.mean(5, 19), after = run.mean(40, 61)
        #expect(after <= before + 1, "a2p \(before) ms before the slowdown, \(after) ms after")
        #expect(run.counters.phaseLater >= 1)
        #expect(run.counters.phaseEarlier >= 1)
        #expect(run.realIntervals.filter { $0 != 2 }.count <= 4)
    }

    /// A present that misses its vsync leaves the 2-drawable queue one deep: every later frame
    /// would reach the glass a refresh late. The pacer leaves out one generated frame to drain it.
    @Test func drainsPresentBacklog() {
        let run = simulatePacer(fps: 30, seconds: 41, interpMs: { _ in 10 }, stallAt: 20)
        let before = run.mean(5, 19.5), after = run.mean(22, 41)
        #expect(run.counters.queueDrains == 1)
        #expect(after <= before + 1, "a2p \(before) ms before the stall, \(after) ms after")
    }

    /// A lasting lag step that draining does not remove gets one drain, then becomes the norm.
    @Test func drainsOnceForPersistentLag() {
        let run = simulatePacer(fps: 30, seconds: 41, interpMs: { _ in 10 }, lagStepAt: 20)
        #expect(run.counters.queueDrains == 1)
        #expect(run.realIntervals.filter { $0 != 2 }.count <= 2)
    }

    /// A TV whose glass is always one refresh after the target, except a present right after an
    /// empty vsync (and a few at the start), which lands on target. The usual lag is that one
    /// refresh: no drain, ever (each drain would be a visible 50 ms hitch).
    @Test(arguments: [0, 5])
    func noDrainsWhenLagStaysOneRefresh(onTime: Int) {
        let run = simulatePacer(fps: 29.97, seconds: 61, interpMs: { _ in 12 }, tvLag: true, onTimePresents: onTime)
        #expect(run.counters.queueDrains == 0, "drains at \(run.drains)")
        #expect(run.realIntervals.filter { $0 == 1 }.isEmpty)
    }

    /// The same TV with a real stall: one drain, and the latency returns to where it was.
    @Test func drainsRealBacklogOnOneRefreshDisplay() {
        let run = simulatePacer(fps: 30, seconds: 41, interpMs: { _ in 10 }, stallAt: 20, tvLag: true)
        let before = run.mean(5, 19.5), after = run.mean(22, 41)
        #expect(run.counters.queueDrains == 1)
        #expect(after <= before + 1, "a2p \(before) ms before the stall, \(after) ms after")
    }

    /// A stall during the learning period (start-up) is still drained once learning ends.
    @Test func drainsStallDuringLearning() {
        let run = simulatePacer(fps: 30, seconds: 21, interpMs: { _ in 10 }, stallAt: 0.8)
        #expect(run.counters.queueDrains == 1)
        let clean = simulatePacer(fps: 30, seconds: 21, interpMs: { _ in 10 })
        #expect(run.mean(5, 21) <= clean.mean(5, 21) + 1, "a2p \(run.mean(5, 21)) ms vs \(clean.mean(5, 21)) ms without the stall")
    }

    /// Interpolation with a slow tail: p50 12 ms with ~3% of frames at 16.6 ms (p99 ~ one refresh).
    /// No earlier step is followed by a later one within 10 s, and the cadence stays 33 ms.
    @Test(arguments: [30.0, 29.97])
    func noPhaseFlappingWithInterpTailNearRefresh(fps: Double) {
        let tail: (Double) -> Double = { t in Int((t * fps).rounded()) % 31 == 0 ? 16.6 : 12 }
        let run = simulatePacer(fps: fps, seconds: 91, interpMs: tail, tvLag: true)
        #expect(run.flaps() == 0, "earlier at \(run.earlierSteps), later at \(run.laterSteps)")
        #expect(run.counters.queueDrains == 0)
        #expect(Double(run.realIntervals.filter { $0 == 2 }.count) >= Double(run.realIntervals.count) * 0.99)
    }

    // MARK: 120 Hz

    /// 60 fps output on 120 Hz: every image held exactly two refreshes (16.7 ms), 33 ms between
    /// real frames, no drains or drops.
    @Test func evenTwoRefreshCadenceAt60On120() {
        let run = simulatePacer(fps: 30, hz: 120, seconds: 31, interpMs: { _ in 12 })
        #expect(run.holds.count > 1700)
        #expect(run.holds.allSatisfy { $0 == 2 }, "holds \(run.holdCounts)")
        #expect(run.realIntervals.allSatisfy { $0 == 4 })
        #expect(run.generatedPerPair.allSatisfy { $0 == 1 })
        #expect(run.counters.queueDrains == 0)
        #expect(run.counters.droppedReal == 0)
        #expect(run.counters.phaseLater == 0)
    }

    /// The 8.33 ms grid lets the mid frame (and its real frame) go out up to a refresh earlier
    /// than the 16.7 ms grid would: never later on average, a refresh earlier for interpolation
    /// times that just miss a 60 Hz slot.
    @Test(arguments: [12.0, 14, 18])
    func gridOf120IsNoLaterThan60(interpMs: Double) {
        var at60 = 0.0, at120 = 0.0
        for seed in UInt64(1)...4 {
            at60 += simulatePacer(fps: 30, hz: 60, seconds: 21, interpMs: { _ in interpMs }, seed: seed).mean(5, 21) / 4
            at120 += simulatePacer(fps: 30, hz: 120, seconds: 21, interpMs: { _ in interpMs }, seed: seed).mean(5, 21) / 4
        }
        #expect(at120 <= at60 + 0.5, "a2p \(at60) ms at 60 Hz, \(at120) ms at 120 Hz")
        if interpMs == 14 { #expect(at120 <= at60 - 6, "a2p \(at60) ms at 60 Hz, \(at120) ms at 120 Hz") }
    }

    /// 120 fps output on 120 Hz: three generated frames per pair, then the real one, each up for
    /// one refresh.
    @Test func fourImageCadenceAt120On120() {
        let run = simulatePacer(fps: 30, hz: 120, seconds: 31, generated: 3, interpMs: { _ in 14 })
        #expect(run.holds.count > 3400)
        #expect(run.holds.allSatisfy { $0 == 1 }, "holds \(run.holdCounts)")
        #expect(run.realIntervals.allSatisfy { $0 == 4 })
        #expect(run.generatedPerPair.allSatisfy { $0 == 3 })
        #expect(run.counters.queueDrains == 0)
        #expect(run.counters.droppedReal == 0)
    }

    /// A glass time one refresh after the target for good (TV / compositor), at both output rates
    /// on 120 Hz: that is the usual lag, never a backlog.
    @Test(arguments: [1, 3])
    func noDrainsAtStableOneRefreshLagOn120(generated: Int) {
        let steady = simulatePacer(fps: 29.97, hz: 120, seconds: 61, generated: generated, interpMs: { _ in 12 }, lagStepAt: 0)
        #expect(steady.counters.queueDrains == 0, "drains at \(steady.drains)")
        let tv = simulatePacer(fps: 29.97, hz: 120, seconds: 61, generated: generated, interpMs: { _ in 12 }, tvLag: true, onTimePresents: 5)
        #expect(tv.counters.queueDrains == 0, "drains at \(tv.drains)")
        #expect(tv.counters.droppedReal == 0)
    }

    /// At 60 fps on 120 Hz the glass - target lag steps up one refresh mid-session (8.3 -> 16.7 ms).
    /// Every image is held two refreshes, so the vsync after each present is free and a one-refresh
    /// slip cannot back the queue up: no drain.
    @Test func noDrainForOneRefreshLagStepAt60On120() {
        let run = simulatePacer(fps: 30, hz: 120, seconds: 41, interpMs: { _ in 12 }, lagStepAt: 20)
        #expect(run.counters.queueDrains == 0, "drains at \(run.drains)")
        // The step itself shows as one 5-refresh interval on the glass.
        #expect(run.realIntervals.filter { $0 != 4 }.count <= 1)
    }

    /// 29.97 fps on 120 Hz: the beat costs a one-refresh step every ~8 s, never latency growth.
    @Test(arguments: [1, 3])
    func noLatencyGrowthAt2997On120(generated: Int) {
        let run = simulatePacer(fps: 29.97, hz: 120, seconds: 61, generated: generated, interpMs: { _ in 12.4 })
        #expect(abs(run.slope) < 0.1, "a2p trend \(run.slope) ms/s")
        #expect(run.realIntervals.allSatisfy { $0 == 4 || $0 == 5 })
        #expect(run.realIntervals.filter { $0 == 5 }.count <= 10)
        #expect(run.counters.droppedReal == 0)
    }

    /// 120 fps output with a stall: the queue backs up (every vsync has a commit), one generated
    /// frame is left out, and latency returns to where it was.
    @Test func drainsRealBacklogAt120On120() {
        let run = simulatePacer(fps: 30, hz: 120, seconds: 41, generated: 3, interpMs: { _ in 12 }, stallAt: 20)
        let before = run.mean(5, 19.5), after = run.mean(22, 41)
        #expect(run.counters.queueDrains == 1)
        #expect(after <= before + 1, "a2p \(before) ms before the stall, \(after) ms after")
    }

    /// One drain at 120 fps output leaves out one generated image and nothing else: every other
    /// image is still held one refresh (hold 1) and every other pair still shows three generated
    /// frames.
    @Test func singleDrainKeeps120Cadence() {
        let run = simulatePacer(fps: 30, hz: 120, seconds: 41, generated: 3, interpMs: { _ in 12 }, stallAt: 20)
        #expect(run.counters.queueDrains == 1)
        #expect(run.holds.filter { $0 != 1 }.count <= 2, "holds \(run.holdCounts)")
        #expect(run.generatedPerPair.filter { $0 != 3 }.count <= 1, "gen/pair \(run.generatedPerPair.filter { $0 != 3 })")
        #expect(run.counters.droppedReal == 0)
    }

    /// A link that ticks every other refresh of a 120 Hz panel while reporting 8.33 ms (a 60 Hz
    /// pin): the pacer works on the 16.7 ms grid it actually gets.
    @Test func followsPinnedLinkPeriod() {
        let run = simulatePacer(fps: 30, hz: 120, seconds: 31, tickEvery: 2, interpMs: { _ in 12 })
        #expect(run.holds.allSatisfy { $0 == 2 }, "holds \(run.holdCounts)")
        #expect(run.realIntervals.allSatisfy { $0 == 4 })
        #expect(run.counters.queueDrains == 0)
        #expect(run.counters.droppedReal == 0)
    }

    /// A 120 Hz session at start-up: interpolation ~30 ms (budget near a whole
    /// source interval) on a link ticking every other refresh, deciding ~10 ms ahead of the
    /// target. With 120 fps output the real frame sits three images after the first generated
    /// one and comes due more than two source intervals after its anchor; the next arrival must
    /// not evict a real frame whose generated frames are already on screen.
    @Test(arguments: [1, 3])
    func noEvictionOnceMidIsShown(generated: Int) {
        let pacer = FramePacer()
        pacer.reset()
        let refresh = 1.0 / 120, tick = 2 * refresh, ahead = 0.010, interp = 0.030
        for _ in 0..<10 { pacer.noteReadyOffset(interp) }
        var nextFrame = 0, shownReal = Set<UInt64>()
        var pending: [(id: UInt64, ready: Double)] = []
        for n in 0..<(60 * 10) {
            let target = 0.0037 + Double(n) * tick, now = target - ahead
            while 0.1 + Double(nextFrame) / 30 <= now {
                let id = UInt64(nextFrame + 1), t = 0.1 + Double(nextFrame) / 30
                pacer.frameArrived(id: id, decodedTime: t, generated: id > 1 ? generated : 0)
                if id > 1 { pending.append((id, t + interp)) }
                nextFrame += 1
            }
            for pair in pending where pair.ready <= now { pacer.midFinished(id: pair.id, ok: true) }
            pending.removeAll { $0.ready <= now }
            if case let .real(id, _) = pacer.tick(target: target, refresh: refresh, deadline: now + tick - 0.0015) { shownReal.insert(id) }
        }
        #expect(pacer.counters.droppedReal == 0)
        #expect(shownReal.count >= 290)
    }
}
