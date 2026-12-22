// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import Framelift
@testable import Presentation
@testable import RemotePlay

struct MotionPanelTests {
    @Test func outputResolutionIsSeparateFromTransport() {
        #expect(OutputResolution.automatic.pixels == nil)
        #expect(OutputResolution.qhd.pixels == CGSize(width: 2560, height: 1440))
        #expect(OutputResolution.uhd.pixels == CGSize(width: 3840, height: 2160))
        var s = StreamSettings()
        s.targetDisplayID = 7
        for mode in PictureMode.qhdModes {
            mode.apply(to: &s)
            let interpolate = mode == .qhdGenerated
            #expect(s.height == 1080 && s.width == 1920)
            #expect(s.streamFPS == (interpolate ? 30 : 60))
            #expect(s.generateFrames == interpolate && s.upscaler == .metalFX && s.sharpness == 0.35)
            #expect(s.fullscreen && s.showOverlay && s.targetDisplayID == 7)
            #expect(s.outputResolution == .qhd && s.interpolator == .metalMotion)
        }
    }

    @Test func hiddenWindowRetainsVisibleReading() {
        var log = MotionHistory()
        var p = point()
        p.visible = true
        log.append(p, measuredAt: 1, now: 1)
        var hidden = point(0, generated: 0)
        hidden.visible = false
        log.append(hidden, measuredAt: 2, now: 2)
        #expect(log.lastVisiblePoint?.displayed == 60)
        #expect(log.advice == .hidden)
    }

    @Test func selectsHighestSustainableModeOrDirect() {
        let fast = MotionTrial(height: 720, attempted: 60, onTime: 60, p95: 12)
        let detailed = MotionTrial(height: 1080, attempted: 60, onTime: 59, p95: 21)
        let slow = MotionTrial(height: 1080, attempted: 60, onTime: 60, p95: 31)
        let unstable = MotionTrial(height: 1080, attempted: 60, onTime: 56, p95: 21)
        #expect(MotionTrial.recommendation([fast, detailed]) == .smooth)
        #expect(MotionTrial.recommendation([slow, fast]) == .light)
        #expect(MotionTrial.recommendation([unstable]) == .direct)
        #expect(MotionTrial.recommendation([MotionTrial(height: 1080, attempted: 60, onTime: 60, p95: .nan)]) == .direct)
        #expect(MotionTrial.recommendation([]) == .direct)
    }

    @Test func separateDisplayNetworkAndPictureSettings() throws {
        var s = StreamSettings()
        s.targetDisplayID = 42
        s.bitrateKbps = 34_000
        s.audioOffsetMs = -25
        s.hudRegions = [.init(x: 0.05, y: 0.6, width: 0.1, height: 0.28)]
        s.outputResolution = .uhd
        for mode in PictureMode.streamModes {
            mode.apply(to: &s)
            let saved = try JSONDecoder().decode(StreamSettings.self, from: JSONEncoder().encode(s))
            #expect(saved.targetDisplayID == 42 && saved.bitrateKbps == 34_000)
            #expect(saved.audioOffsetMs == -25 && saved.hudRegions.count == 1)
            #expect(saved.outputResolution == .uhd)
            #expect(PictureMode.matching(saved, among: PictureMode.streamModes) == mode)
        }
        #expect(!s.generateFrames && s.streamFPS == 60)
        let legacy = try JSONDecoder().decode(StreamSettings.self, from: Data("{}".utf8))
        #expect(legacy.generateFrames)
    }

    private func point(_ displayed: Double = 60, generated: Double = 30, loss: Double = 0,
                       hz: Double = 60, gap: Double = 16.7, enabled: Bool = true) -> MotionHistory.Point {
        MotionHistory.Point(displayed: displayed, generated: generated, videoMs: 42.4, gapMs: gap,
                            linkHz: hz, lostFraction: loss, generationEnabled: enabled, source30: true)
    }

    @Test func staleTelemetryNeverAppearsAsLivePerformance() {
        var log = MotionHistory()
        log.append(point(), measuredAt: 2, now: 3)
        #expect(log.visibleAverageFPS == nil)
        log.append(point(), measuredAt: 4, now: 4.2)
        log.append(point(22, generated: 1), measuredAt: 4, now: 4.3)
        #expect(log.points.count == 1 && log.visibleAverageFPS == 60)
        log.append(point(32, generated: 2), measuredAt: 12, now: 12.3)
        #expect(log.points.count == 1 && log.visibleAverageFPS == 32)
        #expect(log.advice == .warming)
    }

    @Test func interruptedRenderStopsReportingThePreviousFPS() {
        var log = MotionHistory()
        log.append(point(), measuredAt: 3, now: 3.1)
        #expect(log.live)
        log.append(point(), measuredAt: 3, now: 5.2)
        #expect(!log.live && log.points.count == 1)
        log.append(point(), measuredAt: 5.4, now: 5.5)
        #expect(log.live)
        log.suspendLive()
        #expect(!log.live)
    }

    @Test func automaticRequests60AndReportsActualFallbackSeparately() {
        var settings = StreamSettings()
        PictureMode.adaptive.apply(to: &settings)
        #expect(settings.generateFrames && settings.streamFPS == 60 && settings.upscaler == .metalFX)
        var log = MotionHistory()
        var sample = point()
        sample.requestedScale = settings.upscaler
        sample.encodedScale = .sharp
        log.append(sample, measuredAt: 9, now: 9.2)
        #expect(log.csv.contains(",1080,metalFX,sharp"))
    }

    @Test func distinguishesDisplayNetworkAndGenerationFailure() {
        func verdict(_ p: MotionHistory.Point) -> MotionHistory.Advice {
            var log = MotionHistory()
            for i in 1...4 { log.append(p, measuredAt: Double(i), now: Double(i)) }
            return log.advice
        }
        #expect(verdict(point(29, generated: 0, loss: 0.025, hz: 30)) == .display)
        #expect(verdict(point(32, generated: 2, loss: 0.05)) == .network)
        #expect(verdict(point(32, generated: 2)) == .generator)
        #expect(verdict(point(30, generated: 0, enabled: false)) == .direct)
        #expect(verdict(point(gap: 33.3)) == .pacing)
        #expect(verdict(point(hz: 59.94)) == .stable)
    }

    @Test func distinguishesHiddenAndVisibleStalls() {
        var log = MotionHistory()
        var sample = point(0, generated: 0)
        sample.inputWidth = 1920
        sample.inputHeight = 1080
        sample.outputWidth = 3840
        sample.outputHeight = 2160
        sample.visible = false
        log.append(sample, measuredAt: 1, now: 1.1)
        #expect(log.advice == .hidden)
        #expect(sample.dimensions == "1920×1080 → 3840×2160")
        sample.visible = true
        log.append(sample, measuredAt: 2, now: 2.1)
        log.append(sample, measuredAt: 3, now: 3.1)
        #expect(log.advice == .stalled)
        #expect(log.csv.contains(",1920,1080,3840,2160,1,"))
    }

    @Test func boundedReportPreservesRealGeneratedSplitAndCSVFormat() {
        var log = MotionHistory()
        for i in 1...85 { log.append(point(59, generated: 29), measuredAt: Double(i), now: Double(i) + 0.1) }
        #expect(log.points.count == 60 && log.visibleAverageFPS == 59)
        let csv = log.csv.split(separator: "\n")
        #expect(csv.count == 61)
        #expect(csv.allSatisfy { $0.split(separator: ",", omittingEmptySubsequences: false).count == 20 })
        #expect(csv[1].hasPrefix("1,59.000,30.000,29.000,42.400,16.700"))
    }
}
