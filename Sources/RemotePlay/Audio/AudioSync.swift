// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

struct AudioSync {
    static let maximumJitterMs: Double = 120
    /// The last five video delays, a ring so the per-frame update never allocates.
    private var delays = InlineArray<5, Double>(repeating: 0)
    private var delayCount = 0
    private var nextDelay = 0
    private(set) var targetMs: Double = 40
    private(set) var settled = false
    private(set) var minimumTargetMs: Double = 40

    mutating func noteUnderrun(deliveryOutage: Bool = false) {
        guard !deliveryOutage else { return }
        minimumTargetMs = min(Self.maximumJitterMs, minimumTargetMs + 10)
        targetMs = max(targetMs, minimumTargetMs)
    }

    mutating func observe(videoDelayMs: Double, outputLatencyMs: Double, offsetMs: Double) {
        guard videoDelayMs.isFinite, videoDelayMs >= 0, videoDelayMs < 500 else { return }
        delays[nextDelay] = videoDelayMs
        nextDelay = (nextDelay + 1) % delays.count
        delayCount = min(delayCount + 1, delays.count)
        guard delayCount == delays.count else { return }
        let sorted = Self.sorted(delays)
        guard sorted[4] - sorted[0] <= 20 else { return }
        let requested = min(350, max(minimumTargetMs, sorted[2] - max(0, outputLatencyMs) + offsetMs))
        targetMs = settled ? targetMs + (requested - targetMs) * 0.05 : requested
        settled = true
    }

    private static func sorted(_ values: InlineArray<5, Double>) -> InlineArray<5, Double> {
        var sorted = values
        for i in 1..<sorted.count {
            var j = i
            while j > 0, sorted[j - 1] > sorted[j] {
                sorted.swapAt(j - 1, j)
                j -= 1
            }
        }
        return sorted
    }

    static func driftStep(available: Int, target: Int, rate: Double) -> Double {
        1 + min(0.003, max(-0.003, Double(available - target) / rate * 0.02))
    }
}
