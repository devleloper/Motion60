// SPDX-License-Identifier: AGPL-3.0-only
import CoreGraphics
import Foundation
import Testing
@testable import Framelift
@testable import Presentation
@testable import RemotePlay

struct GraphicsDraftTests {
    /// Settings of no profile, with every choice a profile must leave alone set to something unusual.
    private static let custom: StreamSettings = {
        var settings = StreamSettings()
        PictureMode.light.apply(to: &settings)
        settings.bitrateKbps = 34_000
        settings.targetDisplayID = 7
        settings.audioOffsetMs = -30
        settings.showOverlay = true
        settings.fullscreen = false
        settings.lockSixtyHz = true
        settings.colourMode = .bt1886
        settings.hudRegions = [HUDRegion(x: 0.1, y: 0.8, width: 0.2, height: 0.1)]
        return settings
    }()

    @Test func everyProfileComesBackFromItsSettings() throws {
        for profile in GraphicsProfile.allCases {
            // Without Apple ML the Quality profile has the values of Smooth.
            if profile == .quality, !AppleLLFIInterpolator.isSupported { continue }
            let applied = profile.applied(to: Self.custom)
            #expect(GraphicsProfile.matching(applied) == profile)
            let stored = try JSONDecoder().decode(StreamSettings.self, from: JSONEncoder().encode(applied))
            #expect(GraphicsProfile.matching(SettingsStore.sanitized(stored)) == profile)
            #expect(profile.applied(to: applied) == applied)
        }
    }

    @Test func profilesKeepNetworkDisplaySoundAndWindow() {
        for profile in GraphicsProfile.allCases {
            let applied = profile.applied(to: Self.custom)
            #expect(applied.bitrateKbps == 34_000 && applied.targetDisplayID == 7 && applied.audioOffsetMs == -30)
            #expect(applied.showOverlay && !applied.fullscreen && applied.lockSixtyHz && applied.colourMode == .bt1886)
            #expect(applied.hudRegions == Self.custom.hudRegions)
        }
        #expect(GraphicsProfile.custom.applied(to: Self.custom) == Self.custom)
    }

    @Test func choosingCustomKeepsTheValuesAndStaysOpen() {
        var draft = GraphicsDraft(saved: GraphicsProfile.auto.applied(to: Self.custom))
        #expect(draft.profile == .auto && !draft.hasChanges)
        draft.select(.custom)
        #expect(draft.profile == .custom && !draft.hasChanges)
        draft.edit { $0.generateFrames = false }
        // Those are now the values of Low latency, but the custom controls stay.
        #expect(GraphicsProfile.matching(draft.settings) == .lowLatency && draft.profile == .custom && draft.hasChanges)
        draft.edit { $0.generateFrames = true }
        #expect(!draft.hasChanges)
    }

    @Test func editingAProfileLeavesItOnlyWhenItsPictureChanges() {
        var draft = GraphicsDraft(saved: GraphicsProfile.auto.applied(to: Self.custom))
        draft.edit { $0.sharpness = 1.2; $0.fullscreen = true }
        #expect(draft.profile == .auto && draft.hasChanges)
        draft.edit { $0.outputResolution = .uhd }
        #expect(draft.profile == .custom)
    }

    @Test func chosenQualityStaysSelected() {
        var draft = GraphicsDraft(saved: Self.custom)
        draft.select(.quality)
        draft.edit { $0.fullscreen.toggle() }
        #expect(draft.profile == .quality)
    }

    @Test func changesMadeElsewhereDontUndoTheEdits() {
        var draft = GraphicsDraft(saved: Self.custom)
        draft.edit { $0.outputResolution = .uhd }
        var elsewhere = Self.custom
        elsewhere.bitrateKbps = 50_000
        elsewhere.upscaler = .metalFX
        draft.rebase(on: elsewhere)
        #expect(draft.saved == elsewhere && draft.hasChanges)
        #expect(draft.settings.outputResolution == .uhd && draft.settings.bitrateKbps == 50_000 && draft.settings.upscaler == .metalFX)
        draft.rebase(on: draft.settings)
        #expect(!draft.hasChanges)
    }

    /// A field added to StreamSettings fails here until the draft carries it over a change made elsewhere.
    @Test func everyEditedFieldSurvivesAChangeElsewhere() {
        var edited = StreamSettings()
        edited.width = 1280; edited.height = 720; edited.streamFPS = 60; edited.generateFrames = false
        edited.bitrateKbps = 9000; edited.codec = .h264; edited.targetDisplayID = 7; edited.fullscreen = false
        edited.sceneCutFallback = false; edited.showOverlay = true; edited.protectSubtitles = false; edited.reticleInputProtection = true
        edited.hudRegions = [HUDRegion(x: 0.1, y: 0.8, width: 0.3, height: 0.1)]
        edited.audioOffsetMs = 30; edited.sharpness = 1; edited.upscaler = .metalFX; edited.interpolator = .appleML
        edited.outputResolution = .qhd; edited.displayBuffering = .double; edited.lockSixtyHz = true; edited.colourMode = .bt1886
        let pairs = zip(Mirror(reflecting: StreamSettings()).children, Mirror(reflecting: edited).children)
        #expect(pairs.allSatisfy { String(describing: $0.value) != String(describing: $1.value) })

        var draft = GraphicsDraft(saved: StreamSettings())
        draft.edit { $0 = edited }
        var elsewhere = StreamSettings()
        elsewhere.bitrateKbps = 20_000
        draft.rebase(on: elsewhere)
        #expect(draft.settings == edited)
    }

    @Test func statusSaysWhatNeedsAReconnect() {
        var draft = GraphicsDraft(saved: Self.custom)
        #expect(GraphicsStatus(draft: draft, streaming: true, awaiting: []) == .saved)
        #expect(GraphicsStatus(draft: draft, streaming: true, awaiting: [.output]) == .awaitingReconnect([.output]))
        #expect(GraphicsStatus(draft: draft, streaming: false, awaiting: [.output]) == .saved)
        draft.edit { $0.generateFrames.toggle(); $0.sharpness = 1; $0.upscaler = .metalFX }
        #expect(GraphicsStatus(draft: draft, streaming: true, awaiting: []) == .unsavedLive)
        #expect(GraphicsStatus(draft: draft, streaming: false, awaiting: []) == .unsaved)
        draft.edit { $0.streamFPS = 60; $0.outputResolution = .qhd; $0.lockSixtyHz.toggle() }
        #expect(GraphicsStatus(draft: draft, streaming: true, awaiting: []) == .unsavedReconnect([.stream, .output, .pacing]))
    }

    @Test func captionsNameTheRequestedPicture() {
        var settings = GraphicsProfile.smooth.applied(to: StreamSettings())
        let screen = CGSize(width: 2560, height: 1440)
        #expect(GraphicsLabels.source(settings) == "1080p · 30 FPS")
        #expect(GraphicsLabels.output(settings, screenPixels: screen) == "1440p" && GraphicsLabels.target(settings) == "60 FPS")
        settings.generateFrames = false
        #expect(GraphicsLabels.target(settings) == "30 FPS")
        // A window's size isn't known, so no number is claimed for it.
        settings.fullscreen = false
        #expect(GraphicsLabels.output(settings, screenPixels: screen) == L("Auto"))
        settings.outputResolution = .uhd
        #expect(GraphicsLabels.output(settings, screenPixels: screen) == "4K")
        settings.outputResolution = .fhd
        #expect(GraphicsLabels.output(settings, screenPixels: screen) == "1080p")
        #expect(settings.outputResolution.pixels == CGSize(width: 1920, height: 1080))
        // The quality profile names the size only when it is known.
        #expect(GraphicsLabels.summary(.quality, output: "1440p") == L("Prioritizes fine detail at %@.", "1440p"))
        #expect(GraphicsLabels.summary(.quality, output: L("Auto")) == L("Prioritizes fine detail."))
    }

    @Test func appleMLIsExplainedWhenItCantBeUsed() {
        var settings = StreamSettings()
        settings.upscaler = .appleML
        let able = GraphicsSupport(appleMLUpscaling: true, appleMLGeneration: true)
        let unable = GraphicsSupport(appleMLUpscaling: false, appleMLGeneration: true)
        #expect(GraphicsLabels.enhancementNote(settings, support: able) != nil)
        StreamPreset.p720fps30.apply(to: &settings)
        #expect(GraphicsLabels.enhancementNote(settings, support: able) == nil)
        #expect(GraphicsLabels.enhancementNote(settings, support: unable) != nil)
    }

    @Test func aDragBecomesAnAreaInsideThePicture() throws {
        let size = CGSize(width: 400, height: 200)
        let area = try #require(HUDRegion(from: CGPoint(x: 300, y: 150), to: CGPoint(x: 500, y: 50), in: size))
        #expect(area == HUDRegion(x: 0.75, y: 0.25, width: 0.25, height: 0.5))
        #expect(HUDRegion(from: .zero, to: CGPoint(x: 2, y: 100), in: size) == nil)
        #expect(HUDRegion(from: .zero, to: CGPoint(x: 10, y: 10), in: .zero) == nil)
    }

    /// Settings and Graphics show the same words.
    @Test func noMarkedAreasReadAsWords() {
        #expect(GraphicsLabels.hudAreas(0) == L("Areas aren't marked"))
        #expect(GraphicsLabels.hudAreas(2) == L("Areas: %@ of %@", "2", String(HUDRegion.limit)))
    }
}
