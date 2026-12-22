// SPDX-License-Identifier: AGPL-3.0-only
// Upscaler timing and pictures on a recorded stream (dev only). FRAMELIFT_CLIP + FRAMELIFT_UPSCALE_FRAME +
// FRAMELIFT_OUT: GPU time of the sharp pass and MetalFX at 1440p and 4K, alone and while Apple ML
// interpolates, and <out>/upscale-<method>-<height>.png.
import CoreVideo
import Foundation
import Metal
import Testing
@testable import Presentation
@testable import RemotePlay

@Suite struct OfflineUpscaleHarness {
    // The decoded buffers are read-only while the benchmark runs.
    private struct InputPair: @unchecked Sendable {
        let previous: CVPixelBuffer
        let current: CVPixelBuffer
    }

    @Test(.enabled(if: OfflineFrameGenHarness.hasClipAndOutput && ProcessInfo.processInfo.environment["FRAMELIFT_UPSCALE_FRAME"] != nil,
                   "Needs FRAMELIFT_CLIP, FRAMELIFT_OUT and FRAMELIFT_UPSCALE_FRAME"))
    func compareUpscalers() throws {
        let env = ProcessInfo.processInfo.environment
        let clip = try #require(env["FRAMELIFT_CLIP"]), out = try #require(env["FRAMELIFT_OUT"])
        let index = try #require(env["FRAMELIFT_UPSCALE_FRAME"].flatMap(Int.init))
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        let frames = try OfflineFrameGenHarness.decode(clip: clip, from: index, count: 2, width: 1920, height: 1080)
        try #require(frames.count == 2)
        let pair = InputPair(previous: frames[0], current: frames[1])
        let context = try RenderContext.shared()
        let encoder = try PresentEncoder(context: context)
        let interpolator = AppleLLFIInterpolator(keepWarm: false)
        interpolator.prepare(width: 1920, height: 1080)
        for _ in 0..<200 where !interpolator.isReady(for: pair.previous) { Thread.sleep(forTimeInterval: 0.05) }
        try #require(interpolator.isReady(for: pair.previous))

        for (width, height) in [(2560, 1440), (3840, 2160)] {
            let target = try OfflineFrameGenHarness.presentTarget(width: width, height: height, context: context)
            for upscaler in [Upscaler.sharp, .metalFX] {
                encoder.upscaler = upscaler
                var method = UpscaleMethod.bilinear
                func present() throws -> Double {
                    let presented = try OfflineFrameGenHarness.present(pair.previous, into: target, encoder: encoder, context: context)
                    method = presented.method
                    return presented.gpuMs
                }
                for _ in 0..<5 { _ = try present() }
                let alone = try (0..<60).map { _ in try present() }.sorted()

                // Presents and interpolations at the same time, as in a stream.
                let interpolationMs = Locked<[Double]>([])
                let running = Locked(true)
                let finished = DispatchSemaphore(value: 0)
                let worker = Thread {
                    defer { finished.signal() }
                    while running.value {
                        let interpolated = DispatchSemaphore(value: 0)
                        interpolator.interpolate(previous: pair.previous, current: pair.current) { result in
                            if result.failure == nil { interpolationMs.update { $0.append(result.wallMs) } }
                            interpolated.signal()
                        }
                        interpolated.wait()
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                }
                worker.start()
                let together: [Double]
                do {
                    defer {
                        running.value = false
                        finished.wait()
                    }
                    together = try (0..<60).map { _ in
                        let gpuMs = try present()
                        Thread.sleep(forTimeInterval: 0.008)
                        return gpuMs
                    }.sorted()
                }
                let interpolations = interpolationMs.value.sorted()
                print(
                    String(
                        format: "upscale %@ %dx%d (%@): GPU median %.2f ms, p95 %.2f ms; with Apple ML %.2f ms; Apple ML median %.1f ms (n=%d)",
                        upscaler.rawValue, width, height, method.rawValue, alone[30], alone[57], together[30],
                        interpolations.isEmpty ? 0 : interpolations[interpolations.count / 2], interpolations.count))
                try OfflineFrameGenHarness.png(target, "\(out)/upscale-\(upscaler.rawValue)-\(height).png")
            }
        }
        // Apple ML alone, for comparison.
        var appleMLAlone: [Double] = []
        for _ in 0..<40 {
            let interpolated = DispatchSemaphore(value: 0)
            interpolator.interpolate(previous: pair.previous, current: pair.current) { result in
                if result.failure == nil { appleMLAlone.append(result.wallMs) }
                interpolated.signal()
            }
            interpolated.wait()
            Thread.sleep(forTimeInterval: 0.02)
        }
        appleMLAlone.sort()
        print(String(format: "Apple ML alone: median %.1f ms (n=%d)",
                     appleMLAlone.isEmpty ? 0 : appleMLAlone[appleMLAlone.count / 2], appleMLAlone.count))
    }

    private final class Locked<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var protected: Value
        init(_ value: Value) { protected = value }
        var value: Value {
            get { lock.withLock { protected } }
            set { lock.withLock { protected = newValue } }
        }
        func update(_ change: (inout Value) -> Void) { lock.withLock { change(&protected) } }
    }
}
