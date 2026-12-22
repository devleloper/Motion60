// SPDX-License-Identifier: AGPL-3.0-only
import CoreVideo
import Foundation
import QuartzCore
import Testing
@testable import Presentation

@Suite struct OfflineReticleHarness {
    private struct Output: @unchecked Sendable { let buffer: CVPixelBuffer? }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["FRAMELIFT_RETICLE_CLIP"] != nil
                       && ProcessInfo.processInfo.environment["FRAMELIFT_RETICLE_OUT"] != nil,
                   "Needs a recording in FRAMELIFT_RETICLE_CLIP and an output folder in FRAMELIFT_RETICLE_OUT"))
    func compareRecordedReticlePairs() async throws {
        let env = ProcessInfo.processInfo.environment
        let clip = try #require(env["FRAMELIFT_RETICLE_CLIP"]), output = try #require(env["FRAMELIFT_RETICLE_OUT"])
        let first = Int(env["FRAMELIFT_RETICLE_START"] ?? "1605") ?? 1605
        let frames = try OfflineFrameGenHarness.decode(clip: clip, from: first, count: 40, width: 1920, height: 1080)
        try #require(frames.count >= 2)
        try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
        let protection = try ReticleProtection(context: RenderContext.shared())
        let apple = AppleLLFIInterpolator(keepWarm: false)
        defer { apple.reset() }
        apple.prepare(width: 1920, height: 1080)
        let limit = Date().addingTimeInterval(20)
        while !apple.isReady(for: frames[0]), Date() < limit { try await Task.sleep(for: .milliseconds(25)) }
        var rows = ["frame,fill_ms,interpolation_ms,restore_ms,total_ms"]
        for index in stride(from: 0, to: frames.count - 1, by: 3) {
            let begin = CACurrentMediaTime()
            let pair = await withCheckedContinuation { continuation in
                protection.prepare(previous: frames[index], current: frames[index + 1]) { continuation.resume(returning: $0) }
            }
            guard let pair else { continue }
            let filled = CACurrentMediaTime()
            let result = await withCheckedContinuation { continuation in
                apple.interpolate(previous: pair.filledPrevious, current: pair.filledCurrent) { continuation.resume(returning: $0) }
            }
            let middle = try #require(result.frame), interpolated = CACurrentMediaTime()
            let protected = await withCheckedContinuation { continuation in
                protection.restore(pair, generated: middle) { continuation.resume(returning: Output(buffer: $0)) }
            }
            let done = CACurrentMediaTime(), final = try #require(protected.buffer)
            rows.append("\(first + index),\((filled - begin) * 1000),\((interpolated - filled) * 1000),\((done - interpolated) * 1000),\((done - begin) * 1000)")
            if rows.count <= 4 {
                let plain = await withCheckedContinuation { continuation in
                    apple.interpolate(previous: frames[index], current: frames[index + 1]) { continuation.resume(returning: $0) }
                }
                try OfflineFrameGenHarness.png(try #require(plain.frame), "\(output)/\(first + index)-plain.png")
                try OfflineFrameGenHarness.png(final, "\(output)/\(first + index)-protected.png")
                try OfflineFrameGenHarness.png(frames[index], "\(output)/\(first + index)-a.png")
                try OfflineFrameGenHarness.png(frames[index + 1], "\(output)/\(first + index)-b.png")
            }
        }
        try rows.joined(separator: "\n").write(toFile: output + "/results.csv", atomically: true, encoding: .utf8)
        print("Recorded reticle pairs protected: \(rows.count - 1)")
        #expect(rows.count > 1, "No supported reticle found in this recording window")
    }
}
