// SPDX-License-Identifier: AGPL-3.0-only
// Benchmark metrics from presented (on-glass) frames. Pure computation plus file output.
import Foundation
import Presentation
import RemotePlay

struct BenchReport: Codable {
    struct Output {
        var drawable = (0, 0)
        var viewPixels = (0, 0)
        var screenPixels = (0, 0)
        var screenHz = 0.0
        var screenName = ""
    }

    struct Percentiles: Codable {
        var p50: Double, p95: Double, p99: Double, max: Double
        static let zero = Percentiles(p50: 0, p95: 0, p99: 0, max: 0)
        init(p50: Double, p95: Double, p99: Double, max: Double) { (self.p50, self.p95, self.p99, self.max) = (p50, p95, p99, max) }
        init(_ values: [Double]) {
            guard !values.isEmpty else { self = .zero; return }
            let sorted = values.sorted()
            self.init(
                p50: sorted.nearestRankPercentile(0.5), p95: sorted.nearestRankPercentile(0.95),
                p99: sorted.nearestRankPercentile(0.99), max: sorted.nearestRankPercentile(1))
        }
    }

    var label: String
    var scene: String
    var cadence: String
    var mode: String
    var generation: Bool
    var upscaler: String
    var jitterMs: Double
    var lossRate: Double
    var burstRate: Double
    /// Decoder requests for an IDR: the picture stays frozen until the clip's next IDR.
    var keyframeRequests: Int
    var seconds: Double

    // Rates (per second over the measured window).
    var inputFPS: Double
    var uniqueSourceFPS: Double
    var presentedFPS: Double
    var realFPS: Double
    var generatedFPS: Double
    /// Worst 1-second window of presented frames.
    var minPresentedFPS1s: Double

    // Frame pacing (presentedTime deltas, ms).
    var expectedIntervalMs: Double
    var interval: Percentiles
    /// Intervals longer than 1.5x the expected one, per minute (visible hitches).
    var hitchesPerMinute: Double
    /// Display slots the cadence expected new content in but got none (repeats), total.
    var repeatedSlots: Int
    /// Real frames decoded but never shown.
    var droppedReal: Int
    /// Presents that never reached the glass.
    var unpresented: Int

    // Latency (ms).
    var decode: Percentiles
    var interpolation: Percentiles
    var realArrivalToGlass: Percentiles
    var generatedArrivalToGlass: Percentiles
    var commitToGlass: Percentiles
    var gpuPresentP50: Double
    var gpuPresentP95: Double

    // Resources.
    var cpuPercentMean: Double
    var footprintMBMax: Double
    var gpuPercentMean: Double?
    var gpuPercentMax: Double?

    // Resolution.
    var inputSize: String
    var drawableSize: String
    var glassSize: String
    var screen: String
    var screenHz: Double
    var lastScaler: String

    var passed: Bool
    var notes: [String]

    static func make(
        options o: BenchOptions, settings: StreamSettings, clip: EncodedClip?, presents: [PresentRecord],
        interpolations: [(time: Double, ms: Double)], contentTimes: [Double], fedTimes: [Double], samples: [BenchSample],
        keyframeRequests: Int, window: (Double, Double), output: Output, gpuPresent: (p50: Double, p95: Double)
    ) -> BenchReport {
        let (t0, t1) = window
        let duration = max(0.001, t1 - t0)
        let shown = presents.filter { $0.presented > 0 && $0.presented >= t0 && $0.presented < t1 }.sorted { $0.presented < $1.presented }
        let real = shown.filter { !$0.generated }, generated = shown.filter(\.generated)
        let fedInWindow = fedTimes.filter { $0 >= t0 - 0.05 && $0 < t1 - 0.05 }.count

        func content(_ seq: UInt64) -> Double? { Int(seq) < contentTimes.count ? contentTimes[Int(seq)] : nil }
        let uniqueContent = Set(real.compactMap { content($0.sequence) }.map { Int(($0 * 1000).rounded()) })

        // Expected output cadence: 60 when generating a 30 fps source, else the content rate.
        let generating = settings.generateFrames && !generated.isEmpty
        let contentFPS = Double(clip?.contentFPS ?? Int(settings.streamFPS))
        let expectedFPS = generating ? min(60, 2 * contentFPS) : contentFPS
        let expected = 1 / expectedFPS
        var intervals: [Double] = []
        for i in 1..<max(1, shown.count) { intervals.append((shown[i].presented - shown[i - 1].presented) * 1000) }
        let hitches = intervals.filter { $0 > expected * 1000 * 1.5 }
        var repeated = 0
        for v in hitches { repeated += max(0, Int((v / (expected * 1000)).rounded()) - 1) }

        // Worst 1 s window (stepping by presents).
        var minFPS = Double.infinity
        var j = 0
        for i in shown.indices {
            while j < shown.count, shown[j].presented < shown[i].presented + 1 { j += 1 }
            if shown[i].presented + 1 <= t1 { minFPS = min(minFPS, Double(j - i)) }
        }
        if !minFPS.isFinite { minFPS = Double(shown.count) / duration }

        // Source pictures that arrived in the window but never reached the glass as a real frame
        // (deliberately discarded duplicates of a repeated-60 stream are the same picture, so not counted).
        let key = { (t: Double) in Int((t * 1000).rounded()) }
        var arrivedContent = Set<Int>()
        for (i, t) in fedTimes.enumerated() where t >= t0 + 0.1 && t < t1 - 0.15 && i < contentTimes.count { arrivedContent.insert(key(contentTimes[i])) }
        let shownContent = Set(presents.filter { !$0.generated && $0.presented > 0 }.compactMap { content($0.sequence) }.map(key))
        let dropped = arrivedContent.subtracting(shownContent).count
        let unpresented = presents.filter { $0.presented == 0 && $0.committed >= t0 && $0.committed < t1 }.count

        let ms = { (a: Double, b: Double) in (a - b) * 1000 }
        let inWindowSamples = samples.filter { $0.time >= t0 && $0.time <= t1 + 0.5 }
        let gpu = inWindowSamples.compactMap(\.gpuPercent)
        let lastTelemetry = inWindowSamples.last?.telemetry ?? samples.last?.telemetry

        var r = BenchReport(
            label: o.label, scene: o.scene.rawValue, cadence: o.cadence.rawValue, mode: o.mode.rawValue,
            generation: settings.generateFrames, upscaler: settings.upscaler.rawValue,
            jitterMs: o.jitterMs, lossRate: o.lossRate, burstRate: o.burstRate, keyframeRequests: keyframeRequests, seconds: duration,
            inputFPS: Double(fedInWindow) / duration,
            uniqueSourceFPS: Double(uniqueContent.count) / duration,
            presentedFPS: Double(shown.count) / duration,
            realFPS: Double(real.count) / duration,
            generatedFPS: Double(generated.count) / duration,
            minPresentedFPS1s: minFPS,
            expectedIntervalMs: expected * 1000,
            interval: Percentiles(intervals),
            hitchesPerMinute: Double(hitches.count) / duration * 60,
            repeatedSlots: repeated,
            droppedReal: dropped,
            unpresented: unpresented,
            decode: Percentiles(real.map { ms($0.decoded, $0.arrival) }),
            interpolation: Percentiles(interpolations.filter { $0.time >= t0 && $0.time < t1 }.map(\.ms)),
            realArrivalToGlass: Percentiles(real.map { ms($0.presented, $0.arrival) }),
            generatedArrivalToGlass: Percentiles(generated.map { ms($0.presented, $0.arrival) }),
            commitToGlass: Percentiles(shown.filter { $0.committed > 0 }.map { ms($0.presented, $0.committed) }),
            gpuPresentP50: gpuPresent.p50, gpuPresentP95: gpuPresent.p95,
            cpuPercentMean: inWindowSamples.isEmpty ? 0 : inWindowSamples.map(\.cpuPercent).reduce(0, +) / Double(inWindowSamples.count),
            footprintMBMax: samples.map(\.footprintMB).max() ?? 0,
            gpuPercentMean: gpu.isEmpty ? nil : gpu.reduce(0, +) / Double(gpu.count),
            gpuPercentMax: gpu.max(),
            inputSize: "\(clip?.width ?? 0)x\(clip?.height ?? 0)",
            drawableSize: "\(output.drawable.0)x\(output.drawable.1)",
            glassSize: "\(output.viewPixels.0)x\(output.viewPixels.1)",
            screen: "\(output.screenName) \(output.screenPixels.0)x\(output.screenPixels.1)",
            screenHz: output.screenHz,
            lastScaler: lastTelemetry?.encodedScale.label ?? "?",
            passed: true, notes: [])
        r.evaluate(generating: settings.generateFrames && contentFPS < 50)
        return r
    }

    private mutating func evaluate(generating: Bool) {
        notes = Self.missedTargets(
            generating: generating, inputFPS: inputFPS, presentedFPS: presentedFPS, generatedFPS: generatedFPS,
            intervalP95: interval.p95, expectedIntervalMs: expectedIntervalMs)
        passed = notes.isEmpty
    }

    /// Why a run missed its targets; empty when it passed.
    static func missedTargets(
        generating: Bool, inputFPS: Double, presentedFPS: Double, generatedFPS: Double, intervalP95: Double, expectedIntervalMs: Double
    ) -> [String] {
        var notes: [String] = []
        if generating {
            if presentedFPS < 59 { notes.append(String(format: "presented %.1f fps < 59", presentedFPS)) }
            if generatedFPS < 28 { notes.append(String(format: "generated %.1f fps < 28", generatedFPS)) }
        } else if presentedFPS < inputFPS * 0.95 {
            // Without generation every source frame is shown once, so fewer presents mean frames never reached the glass.
            notes.append(String(format: "presented %.1f fps < input %.1f", presentedFPS, inputFPS))
        }
        if intervalP95 > max(18, expectedIntervalMs * 1.08) { notes.append(String(format: "interval p95 %.1f ms > 18 ms", intervalP95)) }
        return notes
    }

    var text: String {
        func f(_ v: Double) -> String { String(format: "%.1f", v) }
        func p(_ x: Percentiles) -> String { "\(f(x.p50)) / \(f(x.p95)) / \(f(x.p99)) (max \(f(x.max)))" }
        return """
            ── \(AppIdentity.displayName) benchmark \(label.isEmpty ? "" : "[\(label)] ")─────────────────────────────
            scene \(scene) · \(cadence) · mode \(mode) · generation \(generation ? "on" : "off") · scaler \(upscaler)
            network jitter \(f(jitterMs)) ms · loss \(f(lossRate * 100))% · bursts \(f(burstRate * 100))% · keyframe requests \(keyframeRequests)
            screen \(screen) @ \(f(screenHz)) Hz · input \(inputSize) · drawable \(drawableSize) · glass \(glassSize) · scaler used \(lastScaler)
            FPS     input \(f(inputFPS)) · unique source \(f(uniqueSourceFPS)) · presented \(f(presentedFPS)) (worst 1 s \(f(minPresentedFPS1s))) = real \(f(realFPS)) + generated \(f(generatedFPS))
            Pacing  interval p50/p95/p99 \(p(interval)) ms, expected \(f(expectedIntervalMs)) · hitches \(f(hitchesPerMinute))/min · repeated slots \(repeatedSlots) · dropped real \(droppedReal) · unpresented \(unpresented)
            Latency decode \(p(decode)) · interpolation \(p(interpolation))
                    arrival→glass real \(p(realArrivalToGlass)) · generated p50 \(f(generatedArrivalToGlass.p50)) · commit→glass p50 \(f(commitToGlass.p50)) · GPU present p50 \(String(format: "%.2f", gpuPresentP50)) ms
            Load    CPU \(f(cpuPercentMean))% of one core · memory \(f(footprintMBMax)) MB · GPU \(gpuPercentMean.map(f) ?? "n/a")% (max \(gpuPercentMax.map(f) ?? "n/a")%)
            Result  \(passed ? "PASS" : "FAIL: " + notes.joined(separator: "; "))
            """
    }

    func write(to dir: URL, presents: [PresentRecord]) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: dir.appendingPathComponent("summary.json"))
        try text.write(to: dir.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
        var csv = "sequence,generated,target_s,committed_s,presented_s,arrival_s,decoded_s\n"
        for r in presents {
            csv += String(
                format: "%llu,%d,%.6f,%.6f,%.6f,%.6f,%.6f\n", r.sequence, r.generated ? 1 : 0, r.target, r.committed, r.presented, r.arrival,
                r.decoded)
        }
        try csv.write(to: dir.appendingPathComponent("presents.csv"), atomically: true, encoding: .utf8)
    }
}
