// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import RemotePlay

/// Counters fed from presented handlers (arbitrary threads) and the render thread.
final class PresentationStats: @unchecked Sendable {
    private let lock = NSLock()
    private var presented: [(time: Double, generated: Bool)] = []
    private var submitted: [Double] = []
    private var timing = PresentationTiming()
    private var latency = PercentileWindow(capacity: 120)
    private var handoff = PercentileWindow(capacity: 150)
    private var generatedLatency = PercentileWindow(capacity: 120)
    private var interpolation = PercentileWindow(capacity: 120)
    private var unpresented: UInt64 = 0, renderFailed: UInt64 = 0

    /// A present that got no drawable (or no command buffer) and was never committed.
    func noteRenderFailed() { lock.withLock { renderFailed += 1 } }
    func noteSubmitted(at time: Double) {
        lock.withLock {
            submitted.append(time)
            submitted.removeAll { $0 < time - 2 }
        }
    }
    func resetPresentation() {
        lock.withLock {
            presented.removeAll(); submitted.removeAll(); timing.breakContinuity()
        }
    }

    func notePresented(at time: Double, generated: Bool, arrival: Double?) {
        lock.withLock {
            guard time > 0 else { unpresented += 1; return }
            presented.append((time, generated))
            timing.observe(time)
            if presented.count > 1000 { presented.removeFirst(presented.count - 1000) }
            if let arrival, arrival > 0 {
                if generated { generatedLatency.add((time - arrival) * 1000) } else { latency.add((time - arrival) * 1000) }
            }
        }
    }

    func noteInterpolation(ms: Double) { lock.withLock { interpolation.add(ms) } }
    func noteHandoff(ms: Double) { lock.withLock { handoff.add(ms) } }

    struct Snapshot {
        var displayed, generated, interpP50, interpP99, latencyP50, generatedLatencyP50: Double
        var handoffMean, handoffP95, latencyMean, latencyP95: Double
        var unpresented, renderFailed: UInt64
        var submitted: Double
        var presentation: PresentationTiming.Snapshot
    }

    func snapshot(now: Double) -> Snapshot {
        lock.withLock {
            // presentedTime lags the present call: count the last full second ending 50 ms ago.
            let end = now - 0.05, start = end - 1
            let window = presented.filter { $0.time > start && $0.time <= end }
            return Snapshot(
                displayed: Double(window.count), generated: Double(window.filter(\.generated).count),
                interpP50: interpolation.percentile(0.5), interpP99: interpolation.percentile(0.99),
                latencyP50: latency.percentile(0.5), generatedLatencyP50: generatedLatency.percentile(0.5),
                handoffMean: handoff.mean, handoffP95: handoff.percentile(0.95),
                latencyMean: latency.mean, latencyP95: latency.percentile(0.95),
                unpresented: unpresented, renderFailed: renderFailed,
                submitted: Double(submitted.filter { $0 > start && $0 <= end }.count),
                presentation: timing.snapshot(now: now))
        }
    }
}
