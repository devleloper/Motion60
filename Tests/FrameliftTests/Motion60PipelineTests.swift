// SPDX-License-Identifier: AGPL-3.0-only
// Presentation timing, output sizing, picture modes and the Metal motion interpolator.
import CoreVideo
import Foundation
import Metal
import Testing
@testable import Framelift

@Suite struct PresentTimingTests {
    @Test func presentTimeFallsJustBeforeTheTargetVsyncWhateverTheCallbackRate() {
        // 120 Hz panel: 1.67 ms before the target, inside the vsync interval before it.
        let t120 = MetalPresenterView.presentTime(target: 10, panelRefresh: 1.0 / 120)
        #expect(abs((10 - t120) - 1.0 / 600) < 1e-9)
        #expect(10 - t120 < 1.0 / 120 / 2)
        // 60 Hz panel: capped at 2 ms, well clear of the previous vsync (16.7 ms earlier).
        let t60 = MetalPresenterView.presentTime(target: 10, panelRefresh: 1.0 / 60)
        #expect(abs((10 - t60) - 0.002) < 1e-9)
        // A 60 Hz callback on a 120 Hz panel used to subtract half the callback period (8.3 ms):
        // exactly the previous vsync. The panel period keeps it inside the right interval.
        #expect(10 - t120 < 1.0 / 120)
    }

    @Test func presentHoldIsTheLearnedLagInWholeRefreshes() {
        let r = 1.0 / 120
        let pacer = FramePacer()
        #expect(pacer.presentHold(panelRefresh: r) == 0)  // nothing learned yet
        var target = 1.0
        _ = pacer.tick(target: target, refresh: r)
        for _ in 0..<(FramePacer.lagLearnPresents + 5) {
            target += 2 * r
            pacer.notePresented(target: target, presented: target + r + 0.0002)
        }
        #expect(abs(pacer.presentHold(panelRefresh: r) - r) < 1e-9)
    }

    @Test func presentHoldIsZeroWhenPresentsLandOnTarget() {
        let r = 1.0 / 120
        let pacer = FramePacer()
        var target = 1.0
        _ = pacer.tick(target: target, refresh: r)
        for _ in 0..<(FramePacer.lagLearnPresents + 5) {
            target += 2 * r
            pacer.notePresented(target: target, presented: target + 0.0001)
        }
        #expect(pacer.presentHold(panelRefresh: r) == 0)
    }
}

@Suite struct OutputSizeTests {
    @Test func automaticOutputIsTheGlassPixels() {
        let glass = CGSize(width: 2560, height: 1440)
        #expect(MetalPresenterView.drawablePixels(fixed: nil, backing: glass) == glass)
    }

    @Test func fixedOutputLargerThanTheGlassIsClampedToIt() {
        let drawable = MetalPresenterView.drawablePixels(fixed: CGSize(width: 3840, height: 2160), backing: CGSize(width: 2560, height: 1440))
        #expect(drawable == CGSize(width: 2560, height: 1440))
        let windowed = MetalPresenterView.drawablePixels(fixed: CGSize(width: 2560, height: 1440), backing: CGSize(width: 1600, height: 900))
        #expect(windowed == CGSize(width: 1600, height: 900))
    }

    @Test func fixedOutputSmallerThanTheGlassIsKeptAsACap() {
        let drawable = MetalPresenterView.drawablePixels(fixed: CGSize(width: 2560, height: 1440), backing: CGSize(width: 3840, height: 2160))
        #expect(drawable == CGSize(width: 2560, height: 1440))
    }

    @Test func metalFXSharpeningFollowsTheSlider() {
        #expect(PresentEncoder.metalFXSharpening(0) == 0)
        #expect(PresentEncoder.metalFXSharpening(1.5) == 1)
        #expect(PresentEncoder.metalFXSharpening(9) == 1)
        #expect(PresentEncoder.metalFXSharpening(.nan) == 0)
    }
}

@Suite struct PictureModeTests {
    @Test(arguments: PictureMode.allCases) func eachModeIsRecognisedAfterApplying(mode: PictureMode) {
        var settings = StreamSettings()
        mode.apply(to: &settings)
        #expect(PictureMode.matching(settings, outputHeight: mode.outputResolution.rawValue) == mode)
    }

    @Test func modesSetGenerationGeneratorAndOutput() {
        var s = StreamSettings()
        PictureMode.balanced.apply(to: &s)
        #expect(s.generateFrames && s.streamFPS == 30 && s.interpolator == .metalMotion && s.upscaler == .metalFX)
        #expect(PictureMode.balanced.outputResolution == .qhd)
        PictureMode.lowLatency.apply(to: &s)
        #expect(!s.generateFrames && s.streamFPS == 60 && s.upscaler == .metalFX)
        PictureMode.native.apply(to: &s)
        #expect(!s.generateFrames && s.upscaler == .sharp && s.sharpness == 0)
        PictureMode.quality.apply(to: &s)
        #expect(s.generateFrames && PictureMode.quality.outputResolution == .uhd)
        #expect(s.interpolator == (AppleLLFIInterpolator.isSupported ? .appleML : .metalMotion))
    }

    @Test func storedSettingsWithoutAGeneratorDecodeToMetalMotion() throws {
        var s = StreamSettings()
        s.interpolator = .appleML
        let data = try JSONEncoder().encode(s)
        #expect(try JSONDecoder().decode(StreamSettings.self, from: data).interpolator == .appleML)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "interpolator")
        let old = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(StreamSettings.self, from: old).interpolator == .metalMotion)
    }
}

@Suite struct MetalMotionInterpolatorTests {
    /// Textured 4:2:0 frame (deterministic noise + diagonal stripes) shifted `dx` pixels right.
    private func frame(width: Int, height: Int, dx: Double) throws -> CVPixelBuffer {
        let pool = try #require(PixelFormats.makePool(width: width, height: height, minimum: 1))
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        let buffer = try #require(out)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        // Smooth value noise (non-periodic): a periodic pattern has true alias vectors.
        func hash(_ i: Int, _ j: Int) -> Double {
            var h = UInt64(bitPattern: Int64(i &* 73_856_093 ^ j &* 19_349_663)) &* 0x9E37_79B9_7F4A_7C15
            h ^= h >> 29
            return Double(h % 1000) / 1000
        }
        func noise(_ x: Double, _ y: Double, _ cell: Double) -> Double {
            let fx = x / cell, fy = y / cell
            let i = Int(floor(fx)), j = Int(floor(fy))
            let tx = fx - floor(fx), ty = fy - floor(fy)
            let sx = tx * tx * (3 - 2 * tx), sy = ty * ty * (3 - 2 * ty)
            let top = hash(i, j) * (1 - sx) + hash(i + 1, j) * sx
            let bottom = hash(i, j + 1) * (1 - sx) + hash(i + 1, j + 1) * sx
            return top * (1 - sy) + bottom * sy
        }
        func pattern(_ x: Double, _ y: Double) -> Double {
            40 + 90 * noise(x, y, 37) + 60 * noise(x + 11, y - 5, 13) + 25 * noise(x, y, 6)
        }
        let y0 = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
        let ys = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for y in 0..<height {
            for x in 0..<width {
                y0[y * ys + x] = UInt8(max(16, min(235, pattern(Double(x) - dx, Double(y)))))
            }
        }
        let c0 = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
        let cs = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        for y in 0..<(height / 2) {
            for x in 0..<(width / 2) {
                c0[y * cs + 2 * x] = 128
                c0[y * cs + 2 * x + 1] = 128
            }
        }
        return buffer
    }

    private func meanAbsLuma(_ a: CVPixelBuffer, _ b: CVPixelBuffer, margin: Int) -> Double {
        CVPixelBufferLockBaseAddress(a, .readOnly); CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(a, .readOnly); CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let w = CVPixelBufferGetWidth(a), h = CVPixelBufferGetHeight(a)
        let pa = CVPixelBufferGetBaseAddressOfPlane(a, 0)!.assumingMemoryBound(to: UInt8.self)
        let pb = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self)
        let sa = CVPixelBufferGetBytesPerRowOfPlane(a, 0), sb = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
        var total = 0.0, n = 0.0
        for y in margin..<(h - margin) {
            for x in margin..<(w - margin) {
                total += abs(Double(pa[y * sa + x]) - Double(pb[y * sb + x])); n += 1
            }
        }
        return total / n
    }

    private func run(_ g: MetalMotionInterpolator, _ a: CVPixelBuffer, _ b: CVPixelBuffer) throws -> CVPixelBuffer {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: InterpolationResult?
        g.interpolate(previous: a, current: b) { result = $0; done.signal() }
        #expect(done.wait(timeout: .now() + 5) == .success)
        let r = try #require(result)
        #expect(r.error == nil)
        return try #require(r.frames.first)
    }

    @Test(arguments: [4.0, 12.0, 20.0, 30.0, 40.0, 64.0]) func midFrameOfATranslationIsTheHalfwayImage(shift: Double) throws {
        let ctx = try RenderContext.shared()
        let g = try MetalMotionInterpolator(context: ctx)
        let w = 640, h = 360
        g.prepare(width: w, height: h)
        let a = try frame(width: w, height: h, dx: 0), b = try frame(width: w, height: h, dx: shift)
        let truth = try frame(width: w, height: h, dx: shift / 2)
        let mid = try run(g, a, b)
        let error = meanAbsLuma(mid, truth, margin: Int(shift) + 8)
        let blendError = meanAbsLuma(a, truth, margin: Int(shift) + 8)
        // Motion-compensated: within ~2 code values of the true halfway frame; repeating a frame
        // is an order of magnitude worse.
        #expect(error < 2.5, "mean abs luma error \(error)")
        #expect(blendError > 5 * error)
    }

    @Test func staticFramesComeBackUnchanged() throws {
        let ctx = try RenderContext.shared()
        let g = try MetalMotionInterpolator(context: ctx)
        g.prepare(width: 320, height: 180)
        let a = try frame(width: 320, height: 180, dx: 0)
        let mid = try run(g, a, a)
        #expect(meanAbsLuma(mid, a, margin: 0) < 0.6)
    }

    @Test func refusesUnpreparedSizesAndConcurrentRequests() throws {
        let ctx = try RenderContext.shared()
        let g = try MetalMotionInterpolator(context: ctx)
        let a = try frame(width: 320, height: 180, dx: 0)
        #expect(!g.isReady(for: a))
        g.prepare(width: 320, height: 180)
        #expect(g.isReady(for: a))
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var second: InterpolationResult?
        g.interpolate(previous: a, current: a) { _ in done.signal() }
        g.interpolate(previous: a, current: a) { second = $0 }
        _ = done.wait(timeout: .now() + 5)
        #expect(second?.error == "busy" || second?.frames.count == 1)
    }
}
