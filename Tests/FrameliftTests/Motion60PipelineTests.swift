// SPDX-License-Identifier: AGPL-3.0-only
// Presentation timing, output sizing, picture modes and the Metal motion interpolator.
import CoreVideo
import Foundation
import Metal
import Testing
@testable import Presentation
@testable import RemotePlay

@Suite struct PresentTimingTests {
    private static let refresh = 1.0 / 120

    /// Presents two refreshes apart on a 120 Hz panel, as for a 60 fps stream.
    private struct PresentRun {
        let pacer = FramePacer()
        private(set) var target = 1.0

        init() { _ = pacer.tick(target: target, refresh: refresh) }

        var hold: Double { pacer.presentHold(panelRefresh: refresh) }

        /// Presents without a hold, each landing `lag` after its target.
        mutating func unheld(_ count: Int, lag: Double) {
            for _ in 0..<count {
                target += 2 * refresh
                pacer.notePresented(target: target, presented: target + lag)
            }
        }

        /// Presents held by the pacer's current hold, each landing `lag(index, hold)` after its target.
        mutating func held(_ count: Int, lag: (_ index: Int, _ hold: Double) -> Double) {
            for index in 0..<count {
                target += 2 * refresh
                let hold = self.hold
                pacer.notePresented(target: target, presented: target + lag(index, hold), hold: hold)
            }
        }
    }

    @Test func presentTimeFallsJustBeforeTheTargetVsyncWhateverTheCallbackRate() {
        // 120 Hz panel: 1.67 ms before the target, inside the vsync interval before it.
        let t120 = MetalPresenterView.presentTime(target: 10, panelRefresh: 1.0 / 120)
        #expect(abs((10 - t120) - 1.0 / 600) < 1e-9)
        #expect(10 - t120 < 1.0 / 120 / 2)
        // 60 Hz panel: capped at 2 ms, well clear of the previous vsync (16.7 ms earlier).
        let t60 = MetalPresenterView.presentTime(target: 10, panelRefresh: 1.0 / 60)
        #expect(abs((10 - t60) - 0.002) < 1e-9)
        // Half a 60 Hz callback period (8.3 ms) before the target is exactly the previous vsync of a
        // 120 Hz panel; deriving the lead from the panel period keeps it inside the right interval.
        #expect(10 - t120 < 1.0 / 120)
    }

    @Test func presentHoldIsTheLearnedLagInWholeRefreshes() {
        #expect(FramePacer().presentHold(panelRefresh: Self.refresh) == 0)  // nothing learned yet
        var run = PresentRun()
        run.unheld(FramePacer.lagLearnPresents + 5, lag: Self.refresh + 0.0002)
        #expect(abs(run.hold - Self.refresh) < 1e-9)
    }

    @Test func presentHoldIsZeroWhenPresentsLandOnTarget() {
        var run = PresentRun()
        run.unheld(FramePacer.lagLearnPresents + 5, lag: 0.0001)
        #expect(run.hold == 0)
    }

    /// Held presents land at target + hold or later. Learning from them would ratchet the hold to the
    /// 2-refresh cap (+16.7 ms on every frame) although the unheld lag is 1 refresh.
    @Test func heldPresentsDoNotRaiseTheHold() {
        var run = PresentRun()
        run.unheld(FramePacer.lagLearnPresents, lag: Self.refresh + 0.0002)
        #expect(abs(run.hold - Self.refresh) < 1e-9)
        // Held frames land most of a refresh after the time they were asked for (as on a
        // 60 Hz callback): every lag includes the hold, which must not grow from it.
        run.held(600) { _, hold in hold + 0.8 * Self.refresh }
        #expect(abs(run.hold - Self.refresh) < 1e-9)
    }

    /// A GPU busy with frame generation finishes some presents late: when held presents still
    /// land a refresh apart, the hold grows until they land evenly, and no further.
    @Test func unevenHeldPresentsRaiseTheHoldUntilEven() {
        var run = PresentRun()
        run.unheld(FramePacer.lagLearnPresents, lag: 0.0002)
        #expect(run.hold == 0)
        // 1 in 5 frames is ready a refresh late; a hold of one refresh absorbs it.
        run.held(600, lag: Self.everyFifthReadyARefreshLate)
        #expect(abs(run.hold - Self.refresh) < 1e-9)
    }

    @Test func extraHoldIsGivenBackAfterEvenPresents() {
        var run = PresentRun()
        run.unheld(FramePacer.lagLearnPresents, lag: 0.0002)
        run.held(300, lag: Self.everyFifthReadyARefreshLate)  // one bad stretch raises the hold
        #expect(abs(run.hold - Self.refresh) < 1e-9)
        let onTime = { (_: Int, hold: Double) in max(0.0002, hold) }
        run.held(FramePacer.holdDecayPresents - 400, lag: onTime)  // raised ~60 presents into the bad stretch
        #expect(abs(run.hold - Self.refresh) < 1e-9)  // not given back at once
        run.held(300, lag: onTime)
        #expect(run.hold == 0)
    }

    @Test func halfRefreshLagOnAVariableRefreshPanelIsNotHeld() {
        let refresh = Self.refresh
        #expect(FramePacer.holdRefreshes(lag: refresh / 2, panelRefresh: refresh) == 0)
        #expect(FramePacer.holdRefreshes(lag: refresh / 2 + 0.0004, panelRefresh: refresh) == 0)
        #expect(FramePacer.holdRefreshes(lag: refresh + 0.0002, panelRefresh: refresh) == 1)
        #expect(FramePacer.holdRefreshes(lag: 5 * refresh, panelRefresh: refresh) == 2)
    }

    /// A held present lands when its frame is ready or when the hold ends, whichever is later.
    private static func everyFifthReadyARefreshLate(_ index: Int, hold: Double) -> Double {
        max((index % 5 == 0 ? refresh : 0) + 0.0002, hold)
    }
}

@Suite struct OutputSizeTests {
    @Test func automaticOutputIsTheGlassPixels() {
        let glass = CGSize(width: 2560, height: 1440)
        #expect(MetalPresenterView.drawablePixels(fixed: nil, backing: glass) == glass)
    }

    @Test func fixedOutputThatDoesNotFitIsTheGlassPixelsExactly() {
        let drawable = MetalPresenterView.drawablePixels(fixed: CGSize(width: 3840, height: 2160), backing: CGSize(width: 2560, height: 1440))
        #expect(drawable == CGSize(width: 2560, height: 1440))
        let windowed = MetalPresenterView.drawablePixels(fixed: CGSize(width: 2560, height: 1440), backing: CGSize(width: 1600, height: 900))
        #expect(windowed == CGSize(width: 1600, height: 900))
        // MacBook Pro 14" full screen: the view is 3024x1700, not 16:9 to the pixel.
        let notched = CGSize(width: 3024, height: 1700)
        #expect(MetalPresenterView.drawablePixels(fixed: CGSize(width: 3840, height: 2160), backing: notched) == notched)
        #expect(MetalPresenterView.drawablePixels(fixed: CGSize(width: 2560, height: 1440), backing: CGSize(width: 2560, height: 1440)) == CGSize(width: 2560, height: 1440))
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
    @Test(arguments: PictureMode.completeModes) func eachModeIsRecognisedAfterApplying(mode: PictureMode) {
        var settings = StreamSettings()
        settings.outputResolution = .qhd
        mode.apply(to: &settings)
        #expect(settings.outputResolution == .automatic)
        #expect(PictureMode.matching(settings, among: PictureMode.completeModes) == mode)
        settings.outputResolution = .uhd
        #expect(PictureMode.matching(settings, among: PictureMode.completeModes) == nil)
    }

    @Test func eachButtonRowHighlightsItsOwnMode() {
        var settings = StreamSettings()
        PictureMode.balanced.apply(to: &settings)
        #expect(PictureMode.matching(settings, among: PictureMode.completeModes) == .balanced)
        #expect(PictureMode.matching(settings, among: PictureMode.streamModes) == .smooth)
        PictureMode.light.apply(to: &settings)
        #expect(PictureMode.matching(settings, among: PictureMode.completeModes) == nil)
        #expect(PictureMode.matching(settings, among: PictureMode.streamModes) == .light)
        #expect(settings.sharpness == 0.45 && settings.upscaler == .sharp)
    }

    @Test func modesSetGenerationGeneratorAndOutput() {
        var settings = StreamSettings()
        PictureMode.balanced.apply(to: &settings)
        #expect(settings.generateFrames && settings.streamFPS == 30 && settings.interpolator == .metalMotion)
        #expect(settings.upscaler == .metalFX && settings.fullscreen)
        #expect(settings.sharpness == PictureMode.metalFXSharpness)
        PictureMode.lowLatency.apply(to: &settings)
        #expect(!settings.generateFrames && settings.streamFPS == 60 && settings.upscaler == .metalFX)
        PictureMode.native.apply(to: &settings)
        #expect(!settings.generateFrames && settings.upscaler == .sharp && settings.sharpness == 0)
        PictureMode.quality.apply(to: &settings)
        #expect(settings.generateFrames && settings.upscaler == .metalFX)
        #expect(settings.interpolator == (AppleLLFIInterpolator.isSupported ? .appleML : .metalMotion))
    }

    @Test func storedSettingsWithoutAGeneratorDecodeToMetalMotion() throws {
        var settings = StreamSettings()
        settings.interpolator = .appleML
        let stored = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(StreamSettings.self, from: stored).interpolator == .appleML)
        var object = try #require(try JSONSerialization.jsonObject(with: stored) as? [String: Any])
        object.removeValue(forKey: "interpolator")
        let withoutGenerator = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(StreamSettings.self, from: withoutGenerator).interpolator == .metalMotion)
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
        let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for y in 0..<height {
            for x in 0..<width {
                luma[y * lumaStride + x] = UInt8(max(16, min(235, pattern(Double(x) - dx, Double(y)))))
            }
        }
        let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)).assumingMemoryBound(to: UInt8.self)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        for y in 0..<(height / 2) {
            for x in 0..<(width / 2) {
                chroma[y * chromaStride + 2 * x] = 128
                chroma[y * chromaStride + 2 * x + 1] = 128
            }
        }
        return buffer
    }

    private func meanAbsLuma(_ first: CVPixelBuffer, _ second: CVPixelBuffer, margin: Int) throws -> Double {
        CVPixelBufferLockBaseAddress(first, .readOnly); CVPixelBufferLockBaseAddress(second, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(first, .readOnly); CVPixelBufferUnlockBaseAddress(second, .readOnly) }
        let width = CVPixelBufferGetWidth(first), height = CVPixelBufferGetHeight(first)
        let firstLuma = try #require(CVPixelBufferGetBaseAddressOfPlane(first, 0)).assumingMemoryBound(to: UInt8.self)
        let secondLuma = try #require(CVPixelBufferGetBaseAddressOfPlane(second, 0)).assumingMemoryBound(to: UInt8.self)
        let firstStride = CVPixelBufferGetBytesPerRowOfPlane(first, 0), secondStride = CVPixelBufferGetBytesPerRowOfPlane(second, 0)
        var total = 0.0, count = 0.0
        for y in margin..<(height - margin) {
            for x in margin..<(width - margin) {
                total += abs(Double(firstLuma[y * firstStride + x]) - Double(secondLuma[y * secondStride + x])); count += 1
            }
        }
        return total / count
    }

    private func middleFrame(
        _ interpolator: MetalMotionInterpolator, _ previous: CVPixelBuffer, _ current: CVPixelBuffer
    ) throws -> CVPixelBuffer {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: InterpolationResult?
        interpolator.interpolate(previous: previous, current: current) { result = $0; done.signal() }
        #expect(done.wait(timeout: .now() + 5) == .success)
        let interpolation = try #require(result)
        #expect(interpolation.failure == nil)
        return try #require(interpolation.frame)
    }

    @Test(arguments: [4.0, 12.0, 20.0, 30.0, 40.0, 64.0]) func midFrameOfATranslationIsTheHalfwayImage(shift: Double) throws {
        let interpolator = try MetalMotionInterpolator(context: RenderContext.shared())
        let width = 640, height = 360
        interpolator.prepare(width: width, height: height)
        let previous = try frame(width: width, height: height, dx: 0)
        let current = try frame(width: width, height: height, dx: shift)
        let truth = try frame(width: width, height: height, dx: shift / 2)
        let middle = try middleFrame(interpolator, previous, current)
        let error = try meanAbsLuma(middle, truth, margin: Int(shift) + 8)
        let repeatError = try meanAbsLuma(previous, truth, margin: Int(shift) + 8)
        // Motion-compensated: within ~2 code values of the true halfway frame; repeating a frame
        // is an order of magnitude worse.
        #expect(error < 2.5, "mean abs luma error \(error)")
        #expect(repeatError > 5 * error)
    }

    @Test func staticFramesComeBackUnchanged() throws {
        let interpolator = try MetalMotionInterpolator(context: RenderContext.shared())
        interpolator.prepare(width: 320, height: 180)
        let still = try frame(width: 320, height: 180, dx: 0)
        let middle = try middleFrame(interpolator, still, still)
        #expect(try meanAbsLuma(middle, still, margin: 0) < 0.6)
    }

    @Test func resetWhileAPairIsOnTheGPUDropsItsFieldFromHistory() throws {
        let interpolator = try MetalMotionInterpolator(context: RenderContext.shared())
        interpolator.prepare(width: 640, height: 360)
        let previous = try frame(width: 640, height: 360, dx: 0), current = try frame(width: 640, height: 360, dx: 8)
        _ = try middleFrame(interpolator, previous, current)
        #expect(interpolator.hasMotionHistory)

        let done = DispatchSemaphore(value: 0)
        interpolator.interpolate(previous: previous, current: current) { _ in done.signal() }
        try #require(interpolator.isBusy)
        interpolator.reset()
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(!interpolator.hasMotionHistory)
    }

    @Test func refusesUnpreparedSizesAndConcurrentRequests() throws {
        let interpolator = try MetalMotionInterpolator(context: RenderContext.shared())
        let still = try frame(width: 320, height: 180, dx: 0)
        #expect(!interpolator.isReady(for: still))
        interpolator.prepare(width: 320, height: 180)
        #expect(interpolator.isReady(for: still))
        let firstDone = DispatchSemaphore(value: 0), secondDone = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var second: InterpolationResult?
        interpolator.interpolate(previous: still, current: still) { _ in firstDone.signal() }
        interpolator.interpolate(previous: still, current: still) { second = $0; secondDone.signal() }
        #expect(firstDone.wait(timeout: .now() + 5) == .success)
        #expect(secondDone.wait(timeout: .now() + 5) == .success)
        #expect(second?.failure == .busy || second?.frame != nil)
    }
}
