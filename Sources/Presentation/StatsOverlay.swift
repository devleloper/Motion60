// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import RemotePlay

/// The lines of the in-frame FPS/latency overlay. Render thread, refreshed with telemetry (<= 4x/s).
struct StatsOverlay {
    private var readingTime: Double = 0
    /// One-second readings in a row whose shown rate was off target.
    private var offReadings = 0

    mutating func lines(
        stats s: PresentationStats.Snapshot, refresh: Double, now: Double, gate: GenerationGate, generateFrames: Bool,
        effectiveFPS: Double, network: Telemetry.Snapshot, upscale: UpscaleMethod, dimensions d: (inputWidth: Int, inputHeight: Int, outputWidth: Int, outputHeight: Int)
    ) -> [HUDLine] {
        let shown = Int(s.displayed.rounded()), gen = Int(s.generated.rounded()), real = shown - gen
        let hz = refresh > 0 ? 1 / refresh : 0
        // Expected output: generation targets 60 fps, else the source rate; capped by the panel.
        let expected = min(hz.rounded(), generateFrames ? 60 : effectiveFPS.rounded())
        // Red only after two consecutive 1-second readings off target (window edges make a
        // single reading of 59 or 61 common even when nothing is wrong).
        if now - readingTime >= 1 {
            readingTime = now
            let off = s.displayed < expected - 2 || (abs(hz - expected) < 1 && shown != Int(expected))
            offReadings = off ? offReadings + 1 : 0
        }
        let red = offReadings >= 2
        let fps = "\(shown)"
        let backend = generateFrames ? gate.hudBackend : "direct"
        var lines = [
            HUDLine(text: "\(fps) FPS  \(real) real + \(gen) gen  \(backend)", red: red ? 0..<fps.count : nil),
            HUDLine(text: "Mac video \(Int(s.latencyP50.rounded())) ms  gen \(Int(s.interpP50.rounded())) ms"),
            HUDLine(text: String(format: "%.0f Mbps  lost %llu", network.bitrateKbps / 1000, network.packetsLost) + "  " + upscale.label),
        ]
        if d.outputWidth > 0 {
            lines.append(HUDLine(text: String(format: "%dx%d -> %dx%d  %.1f Hz", d.inputWidth, d.inputHeight, d.outputWidth, d.outputHeight, hz)))
        }
        if let p95 = s.presentation.p95Ms, let maximum = s.presentation.maximumMs {
            lines.append(HUDLine(text: String(format: "Submit %.0f  gaps p95 %.1f max %.1f ms", s.submitted, p95, maximum)))
        }
        if let low = s.presentation.lowFPS200ms {
            lines.append(HUDLine(text: String(format: "Shown 1%% low (200 ms) %.1f FPS", low)))
        }
        if let status = gate.hudStatus {
            lines.append(HUDLine(text: status))
        } else if generateFrames, case .generating = gate, red, s.generated < effectiveFPS - 2 {
            lines.append(HUDLine(text: "Generation missing deadlines"))
        }
        return lines
    }
}
