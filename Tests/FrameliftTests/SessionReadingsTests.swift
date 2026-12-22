// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import RemotePlay
import Testing
@testable import Framelift

struct SessionReadingsTests {
    @Test func nothingIsReadBeforeTheFirstSample() {
        let history = MotionHistory()
        let readings = SessionReadings(history: history, isStreaming: true, gpuMs: 4, bitrateKbps: 9000)
        #expect(readings == SessionReadings())
        #expect(PerformanceState(readings: readings, history: history, isStreaming: true, comparing: false).status == .collecting)
        let idle = PerformanceState(readings: readings, history: history, isStreaming: false, comparing: false)
        #expect(idle.status == .idle && idle.headline == "—" && !idle.hasReport)
        #expect(idle.rows.count == 7 && idle.rows.allSatisfy { $0.value == "—" })
        #expect(idle.subtitle == nil && idle.bars.isEmpty && idle.composition == L("Start a session to see live readings"))
    }

    @Test func liveReadingsKeepUnmeasuredValuesEmpty() {
        let history = history([point(visible: true)])
        let readings = SessionReadings(history: history, isStreaming: true, gpuMs: 0, bitrateKbps: 24_000)
        #expect(readings.freshness == .live)
        #expect(readings.presentedFPS == 60 && readings.receivedFPS == 31 && readings.generatedFPS == 29)
        #expect(readings.source == CGSize(width: 1920, height: 1080) && readings.output == CGSize(width: 2560, height: 1440))
        #expect(readings.gpuMs == nil && readings.videoMs == nil && readings.panelHz == nil && readings.intervalP95Ms == nil)
        #expect(readings.bitrateKbps == 24_000)
        let state = PerformanceState(readings: readings, history: history, isStreaming: true, comparing: false)
        #expect(state.rows.last?.value == "2560 × 1440" && state.rows.last?.help.contains("1920 × 1080") == true)
        #expect(state.rows[0].value == "—" && state.composition == L("%@ source   +   %@ generated", "31", "29"))
        // An interval that wasn't measured has no bar.
        #expect(state.bars.isEmpty)
    }

    @Test func aHiddenWindowShowsTheLastVisibleSample() {
        let history = history([point(visible: true), point(0, visible: false)])
        let readings = SessionReadings(history: history, isStreaming: true, gpuMs: 4, bitrateKbps: 24_000)
        #expect(readings.freshness == .lastVisible && readings.presentedFPS == 60)
        // These counters have no history, so a value now doesn't belong to that sample.
        #expect(readings.gpuMs == nil && readings.bitrateKbps == nil)
        #expect(PerformanceState(readings: readings, history: history, isStreaming: true, comparing: true).advice == .hidden)
    }

    @Test func anEndedStreamIsNeverLive() {
        let history = history([point(visible: true), point(visible: true), point(visible: true)])
        let readings = SessionReadings(history: history, isStreaming: false, gpuMs: 4, bitrateKbps: 24_000)
        #expect(readings.freshness == .lastVisible)
        let state = PerformanceState(readings: readings, history: history, isStreaming: false, comparing: true)
        #expect(state.status == .lastVisible && state.advice == nil && !state.comparing && state.hasReport)
    }

    @Test func samplesThatWereNeverVisibleAreNotShown() {
        let history = history([point(0, visible: false)])
        #expect(SessionReadings(history: history, isStreaming: true, gpuMs: 4, bitrateKbps: 1).freshness == .none)
    }

    @Test func barsCompareEachSecondWithTheUsualOne() {
        let bars = PerformanceState.bars([16.7, 16.7, 33.4, 16.7, .nan, 0] + Array(repeating: 16.7, count: 2))
        #expect(bars.map(\.uneven) == [false, false, true, false, false, false])
        #expect(bars[0].height < bars[2].height && bars.allSatisfy { (0.05...1).contains($0.height) })
        // A steady 30 FPS stream is even too.
        #expect(PerformanceState.bars([33.3, 33.3, 33.4]).allSatisfy { !$0.uneven })
        #expect(PerformanceState.bars(Array(repeating: 16.7, count: 60)).count == PerformanceState.barLimit)
    }

    private func history(_ points: [MotionHistory.Point]) -> MotionHistory {
        var history = MotionHistory()
        for (index, point) in points.enumerated() { history.append(point, measuredAt: Double(index + 1), now: Double(index + 1)) }
        return history
    }

    private func point(_ displayed: Double = 60, visible: Bool) -> MotionHistory.Point {
        var point = MotionHistory.Point(displayed: displayed, generated: displayed == 0 ? 0 : 29, videoMs: 0, gapMs: nil, linkHz: 60, lostFraction: 0,
                                        generationEnabled: true, source30: true)
        (point.inputWidth, point.inputHeight, point.outputWidth, point.outputHeight) = (1920, 1080, 2560, 1440)
        point.visible = visible
        return point
    }
}
