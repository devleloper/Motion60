// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import Presentation
@testable import RemotePlay

struct StatsOverlayTests {
    private func snapshot(displayed: Double, generated: Double) -> PresentationStats.Snapshot {
        PresentationStats.Snapshot(
            displayed: displayed, generated: generated, interpP50: 2, interpP99: 3, latencyP50: 30, generatedLatencyP50: 25,
            handoffMean: 1, handoffP95: 2, latencyMean: 30, latencyP95: 35, unpresented: 0, renderFailed: 0,
            submitted: displayed, presentation: PresentationTiming.Snapshot())
    }

    private func lines(_ overlay: inout StatsOverlay, displayed: Double, generated: Double, at now: Double,
                       gate: GenerationGate = .generating(.metalMotion)) -> [HUDLine] {
        overlay.lines(
            stats: snapshot(displayed: displayed, generated: generated), refresh: 1.0 / 60, now: now, gate: gate,
            generateFrames: true, effectiveFPS: 30, network: Telemetry.Snapshot(), upscale: .sharp, dimensions: (1920, 1080, 2560, 1440))
    }

    /// One reading off target is window-edge noise; two in a row turn the rate red and, while
    /// generating, say that generated frames miss their deadlines.
    @Test func rateTurnsRedOnlyAfterTwoReadingsOffTarget() {
        var overlay = StatsOverlay()
        let first = lines(&overlay, displayed: 45, generated: 15, at: 10)
        #expect(first[0].red == nil)
        #expect(first[0].text == "45 FPS  30 real + 15 gen  Metal")
        #expect(!first.contains { $0.text == "Generation missing deadlines" })

        let second = lines(&overlay, displayed: 45, generated: 15, at: 11)
        #expect(second[0].red == 0..<2)
        #expect(second.contains { $0.text == "Generation missing deadlines" })

        let recovered = lines(&overlay, displayed: 60, generated: 30, at: 12)
        #expect(recovered[0].red == nil)
    }

    @Test func gateStatusReplacesTheDeadlineWarning() {
        var overlay = StatsOverlay()
        _ = lines(&overlay, displayed: 30, generated: 0, at: 10, gate: .loading(.appleML))
        let shown = lines(&overlay, displayed: 30, generated: 0, at: 11, gate: .loading(.appleML))
        #expect(shown[0].text.hasSuffix("none"))
        #expect(shown.last?.text == "Frame generation is loading")
        #expect(!shown.contains { $0.text == "Generation missing deadlines" })
    }
}
