// SPDX-License-Identifier: AGPL-3.0-only
import Testing
@testable import Framelift
@testable import RemotePlay

struct LiveSettingsTests {
    /// Differs from the defaults in every field, so a field added to StreamSettings fails until it is listed here.
    private static let everyFieldChanged: StreamSettings = {
        var settings = StreamSettings()
        settings.width = 1280
        settings.height = 720
        settings.streamFPS = 60
        settings.generateFrames = false
        settings.bitrateKbps = 9000
        settings.codec = .h264
        settings.targetDisplayID = 7
        settings.fullscreen = false
        settings.sceneCutFallback = false
        settings.showOverlay = true
        settings.protectSubtitles = false
        settings.reticleInputProtection = true
        settings.hudRegions = [HUDRegion(x: 0.1, y: 0.8, width: 0.3, height: 0.1)]
        settings.audioOffsetMs = 30
        settings.sharpness = 1
        settings.upscaler = .metalFX
        settings.interpolator = .appleML
        settings.outputResolution = .qhd
        settings.displayBuffering = .double
        settings.lockSixtyHz = true
        settings.colourMode = .bt1886
        return settings
    }()

    private static func fieldsThatDiffer(_ a: StreamSettings, _ b: StreamSettings) -> Set<String> {
        Set(zip(Mirror(reflecting: a).children, Mirror(reflecting: b).children).compactMap { left, right in
            String(describing: left.value) == String(describing: right.value) ? nil : left.label
        })
    }

    @Test func everySettingIsEitherAppliedLiveOrAtConnect() {
        let defaults = StreamSettings()
        let allFields = Set(Mirror(reflecting: defaults).children.compactMap(\.label))
        #expect(Self.fieldsThatDiffer(defaults, Self.everyFieldChanged) == allFields)

        let live = Self.fieldsThatDiffer(defaults, defaults.withLiveSettings(from: Self.everyFieldChanged))
        #expect(live == [
            "generateFrames", "sceneCutFallback", "showOverlay", "protectSubtitles", "reticleInputProtection",
            "hudRegions", "audioOffsetMs", "sharpness", "upscaler", "interpolator", "displayBuffering", "colourMode",
        ])
    }

    @Test func overlayAndAudioChangesKeepTheComparedPicture() {
        var stored = StreamSettings()
        stored.upscaler = .metalFX
        var overlay = stored
        overlay.showOverlay.toggle()
        overlay.audioOffsetMs = 40
        #expect(overlay.hasSameComparedPicture(as: stored))

        var generation = stored
        generation.generateFrames.toggle()
        #expect(!generation.hasSameComparedPicture(as: stored))
        var sharpness = stored
        sharpness.sharpness = 1.2
        #expect(!sharpness.hasSameComparedPicture(as: stored))
    }

    @Test func comparisonBeforeShowsThePlainSourceStream() {
        var stored = StreamSettings()
        stored.upscaler = .metalFX
        stored.showOverlay = true
        let before = stored.comparisonBefore
        #expect(!before.generateFrames && before.upscaler == .sharp && before.sharpness == 0)
        #expect(before.showOverlay && before.width == stored.width)
    }
}

struct FeedbackGateTests {
    @Test func closedGateDropsLateFeedback() {
        let gate = FeedbackGate()
        var delivered = 0
        gate.pass { delivered += 1 }
        gate.close()
        gate.pass { delivered += 1 }
        #expect(delivered == 1)
    }
}
