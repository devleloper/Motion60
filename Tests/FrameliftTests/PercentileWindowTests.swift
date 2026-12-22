// SPDX-License-Identifier: AGPL-3.0-only
import Testing
@testable import RemotePlay

struct PercentileWindowTests {
    @Test func percentilesUseTheNearestRank() {
        let values: [Double] = [1, 2, 3, 4]
        #expect(values.nearestRankPercentile(0.5) == 2)
        #expect(values.nearestRankPercentile(0.95) == 4)
        #expect(values.nearestRankPercentile(0) == 1)
        #expect(values.nearestRankPercentile(1) == 4)
        #expect([Double]().nearestRankPercentile(0.5) == 0)
    }

    @Test func rateSpansTheOldestAndNewestTimesAfterTheWindowWraps() {
        var arrivals = PercentileWindow(capacity: 4)
        #expect(arrivals.rate() == 0)
        arrivals.add(10)
        #expect(arrivals.rate() == 0)
        arrivals.add(10.5)
        #expect(arrivals.rate() == 2)
        for time in [11.0, 11.5, 12.0, 12.25] { arrivals.add(time) }
        // Holds 11, 11.5, 12, 12.25: three intervals over 1.25 s.
        #expect(arrivals.rate() == 3 / 1.25)
    }
}
