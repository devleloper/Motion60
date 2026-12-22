// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Presentation
import RemotePlay
import Testing
@testable import Framelift

@MainActor
struct OptimizeModelTests {
    private struct Stub: Error {}

    /// Notes which step is shown whenever work is asked for.
    @MainActor private final class Recorder {
        weak var model: OptimizeModel?
        var phases: [OptimizeModel.Phase] = []
        var heights: [Int] = []
        var running = 0, mostRunning = 0
        func note() { if let model { phases.append(model.phase) } }
    }

    private func model(_ recorder: Recorder, supported: Bool = true, trial: @escaping (Int) async throws -> MotionTrial) -> OptimizeModel {
        let model = OptimizeModel(work: .init(
            isSupported: { MainActor.assumeIsolated { recorder.note() }; return supported },
            trial: { height in
                await MainActor.run { recorder.note(); recorder.heights.append(height) }
                return try await trial(height)
            },
            display: {
                MainActor.assumeIsolated { recorder.note() }
                return OptimizeDisplay(pixels: CGSize(width: 2560, height: 1440), refreshHz: 60)
            },
            minimumStep: .zero))
        recorder.model = model
        return model
    }

    private func wait(for phase: OptimizeModel.Phase, in model: OptimizeModel) async throws {
        for _ in 0..<500 where model.phase != phase { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.phase == phase)
    }

    private static func passed(_ height: Int) -> MotionTrial { MotionTrial(height: height, attempted: 60, onTime: 60, p95: 12) }

    @Test func eachStepIsShownWhileItsWorkRuns() async throws {
        let recorder = Recorder()
        let model = model(recorder) { Self.passed($0) }
        model.start()
        try await wait(for: .recommendation, in: model)
        #expect(recorder.phases == [.scanning(.mac), .scanning(.trial1080), .scanning(.trial720), .scanning(.display)])
        #expect(recorder.heights == [1080, 720])
        #expect(model.result.mode == .smooth && model.result.display?.refreshHz == 60)
    }

    @Test func failedAndMissingMeasurementsAreNotInvented() async throws {
        let failing = Recorder()
        let first = model(failing) { height in
            if height == 1080 { throw Stub() }
            return Self.passed(height)
        }
        first.start()
        try await wait(for: .recommendation, in: first)
        #expect(first.result.trials == [MotionTrial(height: 1080, attempted: 0, onTime: 0, p95: nil), Self.passed(720)])
        #expect(first.result.mode == .light)

        let unsupported = Recorder()
        let second = model(unsupported, supported: false) { Self.passed($0) }
        second.start()
        try await wait(for: .recommendation, in: second)
        #expect(unsupported.heights.isEmpty)
        #expect(second.result.mode == .direct && second.result.trials.allSatisfy { $0.p95 == nil })
    }

    @Test func cancellingReturnsToTheStartAndARestartWaitsForTheOldTrial() async throws {
        let recorder = Recorder()
        let model = model(recorder) { height in
            // A separate task ignores the cancellation, as a frame in flight does.
            await Task { @MainActor in
                recorder.running += 1
                recorder.mostRunning = max(recorder.mostRunning, recorder.running)
                try? await Task.sleep(for: .milliseconds(40))
                recorder.running -= 1
            }.value
            return Self.passed(height)
        }
        model.start()
        try await wait(for: .scanning(.trial1080), in: model)
        model.cancel()
        #expect(model.phase == .intro)
        model.start()
        try await wait(for: .recommendation, in: model)
        #expect(recorder.mostRunning == 1 && model.result.trials.count == 2)
    }

    @Test func applyingWritesOnceAndKeepsWhatTheCheckDoesNotOwn() async throws {
        let recorder = Recorder()
        let model = model(recorder) { Self.passed($0) }
        var settings = StreamSettings(), writes = 0
        settings.bitrateKbps = 34_000
        settings.codec = .h264
        settings.targetDisplayID = 7
        settings.audioOffsetMs = -25
        settings.outputResolution = .uhd
        settings.fullscreen = false
        let before = settings
        let write: @MainActor (OptimizeResult) -> Void = { settings = $0.applied(to: settings); writes += 1 }
        model.apply(write)
        #expect(writes == 0) // There is nothing to apply before a check.
        model.start()
        try await wait(for: .recommendation, in: model)
        model.apply(write)
        model.apply(write)
        #expect(model.phase == .applying)
        try await wait(for: .applied, in: model)
        #expect(writes == 1)
        #expect(settings.generateFrames && settings.streamFPS == 30 && settings.height == 1080)
        var kept = settings
        PictureMode.smooth.apply(to: &kept)
        #expect(kept == settings)
        #expect(settings.bitrateKbps == before.bitrateKbps && settings.codec == before.codec && settings.targetDisplayID == 7)
        #expect(settings.audioOffsetMs == -25 && settings.outputResolution == .uhd && !settings.fullscreen)
    }

    @Test func cancellingTheSavingKeepsTheOldSettings() async throws {
        let recorder = Recorder()
        let model = model(recorder) { Self.passed($0) }
        var writes = 0
        model.start()
        try await wait(for: .recommendation, in: model)
        model.apply { _ in writes += 1 }
        model.cancel()
        #expect(model.phase == .recommendation)
        try await Task.sleep(for: .milliseconds(30))
        #expect(writes == 0 && model.phase == .recommendation)
        model.apply { _ in writes += 1 }
        try await wait(for: .applied, in: model)
        #expect(writes == 1)
    }

    @Test func theSummaryNamesTargetsAndMeasurementsApart() {
        let display = OptimizeDisplay(pixels: CGSize(width: 2560, height: 1440), refreshHz: 60)
        let good = OptimizeSummary(result: .init(trials: [Self.passed(1080)], display: display), settings: StreamSettings())
        #expect(good.target == L("Target") + "   ·   " + L("%@ at %@", "1440p", "60 FPS") && good.note == nil)
        #expect(good.measurements.count == 1 && good.enhancement.hasSuffix("MetalFX"))
        let slow = OptimizeSummary(result: .init(trials: [MotionTrial(height: 1080, attempted: 60, onTime: 9, p95: 40)], display: display),
                                   settings: StreamSettings())
        #expect(slow.note != nil)
        let dimDisplay = OptimizeDisplay(pixels: display.pixels, refreshHz: 30)
        #expect(OptimizeSummary(result: .init(trials: [Self.passed(1080)], display: dimDisplay), settings: StreamSettings()).note != nil)
    }
}
