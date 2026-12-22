// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import Controllers
@testable import Framelift
@testable import Presentation
@testable import RemotePlay

final class SettingsStoreTests {
    /// A private defaults domain per test so nothing touches the real app's preferences.
    private let suite = testDefaultsSuite()
    private let defaults: UserDefaults
    private let store: SettingsStore

    init() {
        defaults = UserDefaults(suiteName: suite)!
        store = SettingsStore(defaults: defaults)
    }

    deinit { removeTestDefaults(suite) }

    /// Settings saved by an earlier version as the settings in use, read through a first load.
    private func loadLegacy(_ json: String) -> StreamSettings {
        defaults.set(Data(json.utf8), forKey: DefaultsKey.streamSettings)
        return store.load().inUse
    }

    /// The settings document as saved, to check which keys it still writes.
    private var savedDocument: String {
        String(data: defaults.data(forKey: DefaultsKey.settings) ?? Data(), encoding: .utf8) ?? ""
    }

    @Test func newInstallStartsInBalancedModeAndIsSavedAtOnce() {
        let saved = store.load()
        var balanced = StreamSettings()
        PictureMode.balanced.apply(to: &balanced)
        #expect(saved.selection == .automatic && saved.active == .custom)
        #expect(saved.inUse == balanced && saved.inUse.outputResolution == .automatic)
        #expect(saved.input == InputSettings() && saved.lastUsed.isEmpty)
        #expect(defaults.data(forKey: DefaultsKey.settings) != nil)
    }

    @Test func savedSettingsLoadBackUnchanged() {
        var settings = StreamSettings()
        StreamPreset.p720fps60.apply(to: &settings)
        settings.bitrateKbps = 9000
        settings.codec = .h264
        settings.targetDisplayID = 4_128_835
        settings.fullscreen = false
        settings.showOverlay = true
        settings.outputResolution = .qhd
        settings.displayBuffering = .double
        settings.lockSixtyHz = true
        settings.colourMode = .sRGB
        var saved = SavedSettings()
        saved.selection = .ethernet
        saved.remember(settings, for: .ethernet)
        saved.lastUsed["A1B2"] = settings
        saved.input.touchpad = .touchAndClick
        saved.input.feedback = .compatible
        saved.input.mapping.enabled = true
        saved.input.mapping[.cross] = .circle
        store.save(saved)
        #expect(store.load() == saved)
    }

    @Test func corruptDocumentFallsBackToEarlierSettingsAndIsKept() {
        defaults.set(Data("not json".utf8), forKey: DefaultsKey.settings)
        defaults.set(Data(#"{"bitrateKbps":9000}"#.utf8), forKey: DefaultsKey.streamSettings)
        #expect(store.load().inUse.bitrateKbps == 9000)
        #expect(defaults.data(forKey: DefaultsKey.unreadableSettings) == Data("not json".utf8))
    }

    /// One console's last settings from a newer version (an unknown codec, a field of another type)
    /// must not cost the other consoles and the profiles theirs.
    @Test func unreadableEntriesAreDroppedAlone() {
        let json = #"{"selection":"wifi","active":"wifi","profiles":{"wifi":{"bitrateKbps":20000},"ethernet":{"bitrateKbps":"fast"}},"lastUsed":{"AA":{"bitrateKbps":40000,"codec":3},"BB":{"bitrateKbps":30000}}}"#
        defaults.set(Data(json.utf8), forKey: DefaultsKey.settings)
        let saved = store.load()
        #expect(saved.selection == .wifi && saved.inUse.bitrateKbps == 20000)
        #expect(saved.profiles[ConnectionProfile.ethernet.rawValue] == nil)
        #expect(saved.lastUsed["AA"]?.bitrateKbps == 40000 && saved.lastUsed["AA"]?.codec == .hevc)
        #expect(saved.lastUsed["BB"]?.bitrateKbps == 30000)
        #expect(defaults.data(forKey: DefaultsKey.unreadableSettings) == nil)
    }

    @Test func corruptEarlierSettingsFallBackToDefaults() {
        #expect(loadLegacy("not json") == StreamSettings())
    }

    @Test func outOfRangeValuesAreSanitized() throws {
        var settings = StreamSettings()
        settings.width = 3840
        settings.height = 2160
        settings.bitrateKbps = 999_999
        var saved = SavedSettings()
        saved.profiles[ConnectionProfile.custom.rawValue] = settings
        defaults.set(try JSONEncoder().encode(saved), forKey: DefaultsKey.settings)
        let loaded = store.load().inUse
        #expect(StreamPreset(settings: loaded) == .p1080fps30)
        #expect(loaded.bitrateKbps == StreamSettingsLimits.bitrateRangeKbps.upperBound)
    }

    @Test func sharpnessIsClampedAndNaNResets() {
        var settings = StreamSettings()
        settings.sharpness = 7
        #expect(SettingsStore.sanitized(settings).sharpness == StreamSettingsLimits.sharpnessRange.upperBound)
        settings.sharpness = -1
        #expect(SettingsStore.sanitized(settings).sharpness == 0)
        settings.sharpness = .nan
        #expect(SettingsStore.sanitized(settings).sharpness == StreamSettingsLimits.defaultSharpness)
        settings.sharpness = 1.2
        #expect(SettingsStore.sanitized(settings).sharpness == 1.2)
    }

    @Test func bitrateUpTo100MbpsIsKept() {
        var settings = StreamSettings()
        settings.bitrateKbps = 100_000
        #expect(SettingsStore.sanitized(settings).bitrateKbps == 100_000)
    }

    @Test func legacyHDRPreferenceUsesHEVCWithoutResettingSettings() throws {
        let loaded = loadLegacy(
            #"{"width":1280,"height":720,"streamFPS":60,"bitrateKbps":23000,"codec":2,"targetDisplayID":42,"fullscreen":false,"sharpness":0.9,"upscaler":"metalFX","protectSubtitles":false,"audioOffsetMs":25}"#)
        #expect(loaded.codec == .hevc)
        #expect(StreamPreset(settings: loaded) == .p720fps60 && loaded.bitrateKbps == 23_000)
        #expect(loaded.targetDisplayID == 42 && !loaded.fullscreen)
        #expect(loaded.sharpness == 0.9 && loaded.upscaler == .metalFX)
        #expect(!loaded.protectSubtitles && loaded.audioOffsetMs == 25)
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(loaded)) as? [String: Any]
        #expect(saved?["codec"] as? Int == 1)
    }

    @Test func oldGenerationOffPreferenceCannotDisableInterpolation() {
        let loaded = loadLegacy(#"{"frameGeneration":false,"codec":2}"#)
        #expect(loaded.codec == .hevc)
        #expect(!savedDocument.isEmpty && !savedDocument.contains("frameGeneration"))
    }

    @Test func unknownUpscalerFallsBackToDefault() throws {
        let data = Data(#"{"upscaler":"lanczos","sharpness":0.8}"#.utf8)
        let decoded = try JSONDecoder().decode(StreamSettings.self, from: data)
        #expect(decoded.upscaler == .sharp && decoded.sharpness == 0.8)
    }

    @Test func unpluggedDisplayResolvesToMainWindowScreen() {
        #expect(SettingsStore.resolvedDisplayID(7, available: [1, 7]) == 7)
        #expect(SettingsStore.resolvedDisplayID(9, available: [1, 7]) == nil)
        #expect(SettingsStore.resolvedDisplayID(nil, available: [1]) == nil)
    }

    /// Settings saved before a field existed keep their values; the missing fields take their defaults.
    @Test func missingKeysTakeDefaults() {
        let loaded = loadLegacy(
            #"{"width":1280,"height":720,"streamFPS":60,"bitrateKbps":9000,"codec":0,"fullscreen":false,"sceneCutFallback":true}"#)
        #expect(StreamPreset(settings: loaded) == .p720fps60)
        #expect(loaded.bitrateKbps == 9000 && loaded.codec == .h264 && !loaded.fullscreen)
        #expect(loaded.showOverlay == false)
        #expect(loaded.sharpness == StreamSettingsLimits.defaultSharpness)
    }

    @Test func removedGhostingOptionsAreDroppedOnLoad() {
        let loaded = loadLegacy(#"{"bitrateKbps":50000,"keepStaticOverlays":true,"blendFallback":true}"#)
        #expect(loaded.bitrateKbps == 50_000)
        #expect(!savedDocument.contains("keepStaticOverlays") && !savedDocument.contains("blendFallback"))
    }

    @Test(arguments: [1, 2]) func consolesLastSettingsMoveIntoTheDocument(codec: Int) throws {
        let json =
            #"[{"id":"aa","nickname":"PS5","host":"192.168.1.2","lastSettings":{"width":1920,"height":1080,"streamFPS":30,"bitrateKbps":50000,"codec":\#(codec),"fullscreen":true,"sceneCutFallback":true,"showOverlay":false}},{"id":"BB","nickname":"PS5 Pro","host":"192.168.1.3"}]"#
        defaults.set(Data(json.utf8), forKey: DefaultsKey.pairedConsoles)
        let saved = store.load()
        let consoles = try JSONDecoder().decode([PairedConsole].self, from: Data(json.utf8))
        #expect(consoles.map(\.host) == ["192.168.1.2", "192.168.1.3"])
        // Keyed by the id the console list holds, so AppModel finds them under `console.id`.
        #expect(saved.lastUsed.count == 1)
        #expect(saved.lastUsed[consoles[0].id]?.bitrateKbps == 50000)
        #expect(saved.lastUsed[consoles[0].id]?.codec == .hevc)
    }

    /// Output size, buffering, 60 Hz pacing and colour were one setting for every profile and every
    /// console's last settings; each copy starts with that value.
    @Test func playbackOptionsReachEveryCopyOfTheSettings() {
        defaults.set(Data(#"{"bitrateKbps":30000}"#.utf8), forKey: DefaultsKey.streamSettings)
        defaults.set(Data(#"{"wifi":{"bitrateKbps":20000},"ethernet":{"bitrateKbps":90000}}"#.utf8), forKey: DefaultsKey.connectionProfiles)
        defaults.set(Data(#"[{"id":"aa","nickname":"PS5","host":"192.168.1.2","lastSettings":{"bitrateKbps":40000}}]"#.utf8), forKey: DefaultsKey.pairedConsoles)
        defaults.set(OutputResolution.qhd.rawValue, forKey: DefaultsKey.outputHeight)
        defaults.set(DisplayBuffering.double.rawValue, forKey: DefaultsKey.displayBuffering)
        defaults.set(true, forKey: DefaultsKey.lockCallback60)
        defaults.set(ColourMode.bt1886.rawValue, forKey: DefaultsKey.colour)
        let saved = store.load()
        let copies = Array(saved.profiles.values) + Array(saved.lastUsed.values)
        #expect(copies.count == 4)
        for settings in copies {
            #expect(settings.outputResolution == .qhd && settings.displayBuffering == .double)
            #expect(settings.lockSixtyHz && settings.colourMode == .bt1886)
        }
        #expect(saved.profiles[ConnectionProfile.custom.rawValue]?.bitrateKbps == 30000)
    }

    @Test func profileMatchingTheSettingsInUseIsActive() {
        defaults.set(Data(#"{"bitrateKbps":90000}"#.utf8), forKey: DefaultsKey.streamSettings)
        defaults.set(Data(#"{"wifi":{"bitrateKbps":20000},"ethernet":{"bitrateKbps":90000},"custom":{"bitrateKbps":5000}}"#.utf8), forKey: DefaultsKey.connectionProfiles)
        defaults.set(ConnectionProfile.wifi.rawValue, forKey: DefaultsKey.connectionProfile)
        let saved = store.load()
        #expect(saved.selection == .wifi)
        #expect(saved.active == .ethernet && saved.inUse.bitrateKbps == 90000)
        #expect(saved.profiles[ConnectionProfile.custom.rawValue]?.bitrateKbps == 5000)
    }

    @Test func controllerOptionsMoveIntoTheDocument() throws {
        var mapping = ControllerMapping()
        mapping.enabled = true
        mapping[.options] = .touchpad
        defaults.set(try JSONEncoder().encode(mapping), forKey: DefaultsKey.controllerMapping)
        defaults.set(TouchpadMode.touchAndClick.rawValue, forKey: DefaultsKey.touchpad)
        defaults.set(DualSenseFeedbackMode.compatible.rawValue, forKey: DefaultsKey.dualSenseFeedback)
        #expect(store.load().input == InputSettings(touchpad: .touchAndClick, feedback: .compatible, mapping: mapping))
    }

    @Test func corruptControllerMappingFallsBackToNone() {
        defaults.set(Data("bad".utf8), forKey: DefaultsKey.controllerMapping)
        defaults.set("unknown", forKey: DefaultsKey.dualSenseFeedback)
        #expect(store.load().input == InputSettings())
    }

    /// A profile this version doesn't know (written by a newer one) must not send the whole document
    /// back to the old keys, which no longer hold the consoles' last settings.
    @Test func unknownProfileInTheDocumentKeepsTheRest() {
        let json = #"{"selection":"cellular","active":"cellular","lastUsed":{"AA":{"bitrateKbps":40000}}}"#
        defaults.set(Data(json.utf8), forKey: DefaultsKey.settings)
        let saved = store.load()
        #expect(saved.selection == .automatic && saved.active == .custom)
        #expect(saved.lastUsed["AA"]?.bitrateKbps == 40000)
    }

    @Test func migrationRunsOnceAndLeavesTheOldKeys() {
        defaults.set(OutputResolution.uhd.rawValue, forKey: DefaultsKey.outputHeight)
        #expect(store.load().inUse.outputResolution == .uhd)
        defaults.set(OutputResolution.qhd.rawValue, forKey: DefaultsKey.outputHeight)
        #expect(store.load().inUse.outputResolution == .uhd)
        #expect(defaults.integer(forKey: DefaultsKey.outputHeight) == OutputResolution.qhd.rawValue)
    }

    @Test func debugLogsUseDefaultAndHonorSavedChoice() {
        #expect(DebugLogs.stored(defaults) == DebugLogs.enabledByDefault)
        defaults.set(false, forKey: DefaultsKey.debugLogs)
        #expect(DebugLogs.stored(defaults) == false)
        defaults.set(true, forKey: DefaultsKey.debugLogs)
        #expect(DebugLogs.stored(defaults))
    }
}

struct DefaultSettingsTests {
    @Test func newInstallUsesTheDefaultSettings() {
        let settings = StreamSettings()
        #expect(settings.width == 1920 && settings.height == 1080 && settings.streamFPS == 30)
        #expect(settings.bitrateKbps == 15000)
        #expect(settings.codec == .hevc)
        #expect(settings.showOverlay == false)
        #expect(settings.outputResolution == .automatic && !settings.lockSixtyHz && settings.colourMode == .automatic)
        #expect(settings.displayBuffering == .triple && settings.displayBuffering.drawableCount == 3)
    }

    /// Debug logs off: a stream start writes nothing to ~/Library/Logs/Framelift.
    @Test func diagnosticsOffByDefault() {
        let diagnostics = Diagnostics()
        #expect(diagnostics.enabled == false)
        diagnostics.beginSession(label: "test")
        diagnostics.event("not written")
        #expect(diagnostics.directory == nil)
    }
}
