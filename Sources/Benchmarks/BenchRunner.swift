// SPDX-License-Identifier: AGPL-3.0-only
// On-screen benchmark of the production video path without a PS5:
//   synthetic HEVC stream -> (simulated network timing) -> VideoDecoder -> PresentationEngine
//   -> MetalPresenterView in the real StreamWindowController (fullscreen, refresh matching).
// Every number comes from the drawables' presentedTime, not from command submission.
//
//   Slipstream.app/Contents/MacOS/Framelift --bench --mode balanced --scene mixed --seconds 30 --out DIR
import AppKit
import CoreVideo
import Foundation
import Presentation
import QuartzCore
import RemotePlay

package struct BenchOptions {
    var scene: BenchScene = .mixed
    var cadence: BenchCadence = .source30
    var seconds: Double = 30
    var warmup: Double = 4
    var mode: PictureMode = .balanced
    /// Overrides of the mode's settings (nil: the mode decides).
    var generate: Bool?
    var upscaler: Upscaler?
    var outputHeight: Int?
    var buffering: DisplayBuffering = .triple
    var lockSixty = false
    /// Apple ML's second, warm session; `--warm 0` turns it off for A/B runs.
    var keepWarm = true
    /// Overrides for A/B runs of the generation helpers (nil keeps the mode's value).
    var protectSubtitles: Bool?
    var interpolator: InterpolatorKind?
    var fullscreen = true
    var displayID: UInt32?
    var jitterMs: Double = 0
    var lossRate: Double = 0
    var burstRate: Double = 0
    var codec: VideoCodecKind = .hevc
    var bitrateKbps = 20000
    var overlay = false
    var label = ""
    var out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("slipstream-bench")
    var seed: UInt64 = 1

    package static func requested(_ args: [String]) -> Bool { args.contains("--bench") }

    static func parse(_ args: [String]) throws -> BenchOptions {
        var o = BenchOptions()
        var i = args.firstIndex(of: "--bench").map { $0 + 1 } ?? args.count
        func value() throws -> String {
            guard i + 1 < args.count else { throw BenchError.invalid("missing value for \(args[i])") }
            i += 1
            return args[i]
        }
        func number(_ s: String) throws -> Double {
            guard let d = Double(s), d.isFinite else { throw BenchError.invalid("not a number: \(s)") }
            return d
        }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--scene": o.scene = try BenchScene(rawValue: value()).orThrow("unknown scene")
            case "--cadence": o.cadence = try BenchCadence(rawValue: value()).orThrow("unknown cadence")
            case "--seconds": o.seconds = try number(value())
            case "--warmup": o.warmup = try number(value())
            case "--mode": o.mode = try PictureMode(rawValue: value()).orThrow("unknown mode")
            case "--generate": o.generate = try value() != "0"
            case "--upscaler": o.upscaler = try Upscaler(rawValue: value()).orThrow("unknown upscaler")
            case "--output-height": o.outputHeight = Int(try number(value()))
            case "--buffers": o.buffering = try value() == "2" ? .double : .triple
            case "--windowed": o.fullscreen = false
            case "--display": o.displayID = UInt32(try number(value()))
            case "--jitter-ms": o.jitterMs = try number(value())
            case "--loss": o.lossRate = try number(value())
            case "--burst": o.burstRate = try number(value())
            case "--codec": o.codec = try value() == "h264" ? .h264 : .hevc
            case "--bitrate": o.bitrateKbps = Int(try number(value()))
            case "--lock60": o.lockSixty = try value() != "0"
            case "--warm": o.keepWarm = try value() != "0"
            case "--interp":
                let v = try value()
                o.interpolator = try (InterpolatorKind(rawValue: v) ?? (v == "apple" ? .appleML : v == "metal" ? .metalMotion : nil)).orThrow("--interp apple|metal")
            case "--subtitles": o.protectSubtitles = try value() != "0"
            case "--overlay": o.overlay = true
            case "--label": o.label = try value()
            case "--out": o.out = URL(fileURLWithPath: try value())
            case "--seed": o.seed = UInt64(try number(value()))
            default: throw BenchError.invalid("unknown option \(a)")
            }
            i += 1
        }
        guard o.seconds >= 3, o.warmup >= 0 else { throw BenchError.invalid("--seconds must be at least 3") }
        return o
    }

    /// The stream and picture settings this run uses (the same mapping the app applies).
    func streamSettings() -> StreamSettings {
        var s = StreamSettings()
        mode.apply(to: &s)
        s.streamFPS = UInt32(cadence.transportFPS)
        s.codec = codec
        s.width = 1920
        s.height = 1080
        if let generate { s.generateFrames = generate }
        if let upscaler { s.upscaler = upscaler }
        s.fullscreen = fullscreen
        s.targetDisplayID = displayID
        s.showOverlay = overlay
        if let protectSubtitles { s.protectSubtitles = protectSubtitles }
        if let interpolator { s.interpolator = interpolator }
        if let outputHeight { s.outputResolution = OutputResolution(rawValue: outputHeight) ?? .automatic }
        s.displayBuffering = buffering
        s.lockSixtyHz = lockSixty
        return s
    }

    /// Transport frames between IDRs in the encoded clip (nil: one IDR at the start). The PS5 answers lost
    /// frames with a fresh reference; with a single IDR every frame after the first loss would decode
    /// against a missing picture for the rest of the run.
    var keyframeInterval: Int? { lossRate > 0 ? cadence.transportFPS / 2 : nil }
}

extension Optional {
    fileprivate func orThrow(_ message: String) throws -> Wrapped {
        guard let self else { throw BenchError.invalid(message) }
        return self
    }
}

/// Deterministic pseudo-random numbers for the network simulation.
struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }
    /// Half-normal network delay with scale `sigma`.
    mutating func halfNormal(_ sigma: Double) -> Double {
        let u1 = max(uniform(), 1e-12), u2 = uniform()
        return abs(sqrt(-2 * log(u1)) * cos(2 * .pi * u2)) * sigma
    }
}

/// Raw measurements of a run. The feed thread, decoder and engine callbacks (any thread) and the main-thread
/// sampler append to it; `lock` guards every field.
final class BenchRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var presents: [PresentRecord] = []
    private(set) var interpolations: [(time: Double, ms: Double)] = []
    /// Decoder sequence -> content time of the unit that produced it.
    private(set) var contentTimes: [Double] = []
    private(set) var fedTimes: [Double] = []
    private(set) var samples: [BenchSample] = []
    private(set) var keyframeRequests = 0

    func add(_ r: PresentRecord) { lock.withLock { presents.append(r) } }
    func addInterpolation(_ ms: Double) { lock.withLock { interpolations.append((CACurrentMediaTime(), ms)) } }
    func fed(contentTime: Double, at time: Double) { lock.withLock { contentTimes.append(contentTime); fedTimes.append(time) } }
    func add(_ s: BenchSample) { lock.withLock { samples.append(s) } }
    func keyframeRequested() { lock.withLock { keyframeRequests += 1 } }
    func snapshot() -> (
        presents: [PresentRecord], interpolations: [(time: Double, ms: Double)], contentTimes: [Double], fedTimes: [Double],
        samples: [BenchSample], keyframeRequests: Int
    ) {
        lock.withLock {
            (
                presents: presents, interpolations: interpolations, contentTimes: contentTimes, fedTimes: fedTimes, samples: samples,
                keyframeRequests: keyframeRequests
            )
        }
    }
}

struct BenchSample {
    var time: Double
    var cpuPercent: Double
    var footprintMB: Double
    var gpuPercent: Double?
    var telemetry: Telemetry.Snapshot
}

@MainActor
final class BenchRunner {
    private let options: BenchOptions
    private let recorder = BenchRecorder()
    private var window: StreamWindowController?
    private var engine: PresentationEngine?
    private var decoder: VideoDecoder?
    private var sampler: Timer?
    private var lastCPU: (wall: Double, cpu: Double)?
    private var clip: EncodedClip?
    private var feedStart: Double = 0

    init(options: BenchOptions) { self.options = options }

    func start() {
        // macOS presents nothing while the screen is locked, so every number would read zero.
        if Self.screenIsLocked { return fail("the screen is locked; unlock the Mac and run again") }
        let o = options
        print("\(AppIdentity.displayName) benchmark: scene=\(o.scene.rawValue) cadence=\(o.cadence.rawValue) mode=\(o.mode.rawValue) seconds=\(o.seconds)")
        print("  encoding \(Int(o.seconds + o.warmup + 1)) s of synthetic \(o.codec.label) at \(o.bitrateKbps / 1000) Mbps…")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try SyntheticClipEncoder.make(
                    scene: o.scene, cadence: o.cadence, seconds: o.seconds + o.warmup + 1, codec: o.codec, bitrateKbps: o.bitrateKbps,
                    keyframeInterval: o.keyframeInterval)
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let clip):
                    self.clip = clip
                    self.openWindow()
                case .failure(let e):
                    self.fail("could not build the test stream: \(e)")
                }
            }
        }
    }

    private func openWindow() {
        let settings = options.streamSettings()
        let window = StreamWindowController(settings: settings, title: AppIdentity.displayName + " Benchmark", debugTools: false, loginParent: nil)
        self.window = window
        let engine = PresentationEngine(view: window.presenterView, settings: settings, keepAppleMLWarm: options.keepWarm)
        engine.showFPSCounter = settings.showOverlay
        let recorder = self.recorder
        engine.onPresentRecord = { recorder.add($0) }
        engine.onInterpolationTiming = { recorder.addInterpolation($0) }
        self.engine = engine
        decoder = VideoDecoder(sink: engine, onNeedKeyframe: { recorder.keyframeRequested() }, onFirstFrame: {})
        window.show()
        // Fullscreen transition and a possible display mode change take ~1-2 s.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.beginFeeding() }
    }

    private func beginFeeding() {
        guard let clip, let decoder else { return }
        let o = options
        let recorder = self.recorder
        feedStart = CACurrentMediaTime() + 0.05
        let start = feedStart
        nonisolated(unsafe) let feedDecoder = decoder  // used only by the feed thread from here on
        let thread = Thread {
            Self.feed(clip: clip, decoder: feedDecoder, options: o, start: start, recorder: recorder)
        }
        thread.qualityOfService = .userInteractive
        thread.name = "slipstream.bench.feed"
        thread.start()
        sampler = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        let total = o.warmup + o.seconds
        DispatchQueue.main.asyncAfter(deadline: .now() + total + 0.6) { self.finish() }
    }

    /// Network-timed delivery on its own thread, like chiaki's video worker.
    nonisolated private static func feed(clip: EncodedClip, decoder: VideoDecoder, options o: BenchOptions, start: Double, recorder: BenchRecorder) {
        var rng = SplitMix64(state: o.seed)
        let period = 1 / Double(clip.transportFPS)
        var lastArrival = 0.0
        var lostBefore: Int32 = 0
        var heldBurst: (index: Int, unit: EncodedClip.Unit)?
        let endTime = start + o.warmup + o.seconds + 0.3
        for (i, unit) in clip.units.enumerated() {
            let sent = start + Double(i) * period
            if sent > endTime { break }
            // Loss: the unit never arrives, the next one carries the transport's loss flag.
            if i > 0, !unit.isKeyframe, o.lossRate > 0, rng.uniform() < o.lossRate {
                lostBefore += 1
                continue
            }
            // Burst: this unit is held back and arrives together with the next one.
            if heldBurst == nil, i > 0, o.burstRate > 0, rng.uniform() < o.burstRate {
                heldBurst = (i, unit)
                continue
            }
            var arrival = max(sent + (o.jitterMs > 0 ? rng.halfNormal(o.jitterMs / 1000) : 0), lastArrival)
            arrival = max(arrival, CACurrentMediaTime())
            mach_wait_until(HostClock.ticks(seconds: arrival))
            lastArrival = arrival
            var deliveries: [EncodedClip.Unit] = []
            if let held = heldBurst { deliveries.append(held.unit); heldBurst = nil }
            deliveries.append(unit)
            for u in deliveries {
                let now = HostClock.now()
                recorder.fed(contentTime: u.contentTime, at: HostClock.seconds(now))
                decoder.decode(
                    EncodedVideoUnit(data: u.data, codec: clip.codec, framesLost: lostBefore, recovered: false, arrivalHostTime: now))
                lostBefore = 0
            }
        }
    }

    private func sample() {
        let now = CACurrentMediaTime()
        let cpu = SystemSampler.processCPUSeconds()
        defer { lastCPU = (now, cpu) }
        guard let last = lastCPU, now > last.wall else { return }
        recorder.add(
            BenchSample(
                time: now, cpuPercent: (cpu - last.cpu) / (now - last.wall) * 100,
                footprintMB: Double(SystemSampler.physicalFootprint()) / 1_048_576, gpuPercent: SystemSampler.gpuUtilization(),
                telemetry: Telemetry.shared.snapshot))
    }

    private func finish() {
        sampler?.invalidate()
        let screen = window?.screen
        let view = window?.presenterView
        var output = BenchReport.Output()
        if let view {
            let backing = view.convertToBacking(view.bounds).size
            output.viewPixels = (Int(backing.width), Int(backing.height))
            output.drawable = (Int(view.metalLayer.drawableSize.width), Int(view.metalLayer.drawableSize.height))
        }
        if let screen, let id = DisplayCatalog.displayID(of: screen), let mode = CGDisplayCopyDisplayMode(id) {
            output.screenName = screen.localizedName
            output.screenPixels = (mode.pixelWidth, mode.pixelHeight)
            output.screenHz = mode.refreshRate > 0 ? mode.refreshRate : Double(screen.maximumFramesPerSecond)
        }
        let recorded = recorder.snapshot()
        let report = BenchReport.make(
            options: options, settings: options.streamSettings(), clip: clip, presents: recorded.presents,
            interpolations: recorded.interpolations, contentTimes: recorded.contentTimes, fedTimes: recorded.fedTimes,
            samples: recorded.samples, keyframeRequests: recorded.keyframeRequests,
            window: (feedStart + options.warmup, feedStart + options.warmup + options.seconds), output: output,
            gpuPresent: GPUTiming.shared.percentiles())
        do {
            try report.write(to: options.out, presents: recorded.presents)
            print(report.text)
            print("Results: \(options.out.path)")
        } catch {
            print("could not write results: \(error)")
        }
        decoder = nil
        engine?.stop()
        engine = nil
        window?.close()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(report.passed ? 0 : 3) }
    }

    private static var screenIsLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    private func fail(_ message: String) {
        FileHandle.standardError.write(Data("\(AppIdentity.displayName) benchmark: \(message)\n".utf8))
        exit(2)
    }
}

/// Runs the benchmark instead of the app UI.
package enum BenchApp {
    @MainActor private static var runner: BenchRunner?

    package static func main() {
        let options: BenchOptions
        do {
            options = try BenchOptions.parse(CommandLine.arguments)
        } catch {
            FileHandle.standardError.write(Data("\(AppIdentity.displayName) benchmark: \(error)\n".utf8))
            exit(2)
        }
        setvbuf(stdout, nil, _IOLBF, 0)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        MainActor.assumeIsolated {
            let r = BenchRunner(options: options)
            runner = r
            DispatchQueue.main.async {
                app.activate()
                r.start()
            }
        }
        app.run()
    }
}
