// SPDX-License-Identifier: AGPL-3.0-only
@testable import Benchmarks
import Testing

struct BenchReportTests {
    @Test func directRunThatPresentsNothingFails() {
        let notes = BenchReport.missedTargets(
            generating: false, inputFPS: 60, presentedFPS: 0, generatedFPS: 0, intervalP95: 0, expectedIntervalMs: 16.7)
        #expect(notes == ["presented 0.0 fps < input 60.0"])
    }

    @Test func directRunThatShowsEverySourceFramePasses() {
        let notes = BenchReport.missedTargets(
            generating: false, inputFPS: 30, presentedFPS: 29.9, generatedFPS: 0, intervalP95: 34, expectedIntervalMs: 33.3)
        #expect(notes.isEmpty)
    }

    @Test func generatingRunNeedsSixtyPresentsWithHalfGenerated() {
        let notes = BenchReport.missedTargets(
            generating: true, inputFPS: 30, presentedFPS: 45, generatedFPS: 15, intervalP95: 17, expectedIntervalMs: 16.7)
        #expect(notes == ["presented 45.0 fps < 59", "generated 15.0 fps < 28"])
    }
}
