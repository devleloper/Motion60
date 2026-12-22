// SPDX-License-Identifier: AGPL-3.0-only
// Settings persistence: one JSON document in UserDefaults.
import Controllers
import Foundation
import Presentation
import RemotePlay

/// Everything the app keeps about how to stream, saved as one document: each network profile's settings,
/// the profile chosen, the settings last used with each console and the controller options. The screen
/// options (overlay, output size, buffering, 60 Hz pacing, colour) are stored in every copy but always taken
/// from the settings in use: they describe this Mac's display, not a network or a console.
struct SavedSettings: Codable, Equatable {
    var selection: ConnectionProfile = .automatic
    /// The profile whose settings were saved last: they are the settings in use, and the starting
    /// point of a profile that has none yet.
    var active: ConnectionProfile = .custom
    /// By `ConnectionProfile.rawValue`; never `.automatic`, which resolves to another profile.
    var profiles: [String: StreamSettings] = [:]
    /// "Restore last picture settings", by console id.
    var lastUsed: [String: StreamSettings] = [:]
    /// The controller's options are the same on every network, so profiles don't carry them.
    var input = InputSettings()

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        selection = (try? container.decodeIfPresent(ConnectionProfile.self, forKey: .selection)) ?? selection
        active = (try? container.decodeIfPresent(ConnectionProfile.self, forKey: .active)) ?? active
        profiles = Self.decodeEach(in: container, forKey: .profiles)
        lastUsed = Self.decodeEach(in: container, forKey: .lastUsed)
        input = (try? container.decodeIfPresent(InputSettings.self, forKey: .input)) ?? input
    }

    /// An entry a newer version wrote and this one can't read is dropped alone; the others stay.
    private static func decodeEach<Key>(in container: KeyedDecodingContainer<Key>, forKey key: Key) -> [String: StreamSettings] {
        let entries = (try? container.decodeIfPresent([String: Readable].self, forKey: key)) ?? [:]
        return entries.compactMapValues(\.settings)
    }

    private struct Readable: Decodable {
        let settings: StreamSettings?
        init(from decoder: Decoder) { settings = try? StreamSettings(from: decoder) }
    }

    var inUse: StreamSettings { profiles[active.rawValue] ?? StreamSettings() }

    /// `profile`'s saved settings with `current`'s screen options, else its recommended settings on top of `current`.
    func settings(for profile: ConnectionProfile, preserving current: StreamSettings) -> StreamSettings {
        if let saved = profiles[profile.rawValue] { return saved.keepingScreenOptions(of: current) }
        return profile == .custom ? current : profile.defaults(preserving: current)
    }

    /// "Restore last picture settings" for a console, with `current`'s screen options.
    func lastSettings(for consoleID: String, preserving current: StreamSettings) -> StreamSettings? {
        lastUsed[consoleID]?.keepingScreenOptions(of: current)
    }

    mutating func remember(_ settings: StreamSettings, for profile: ConnectionProfile) {
        guard profile != .automatic else { return }
        profiles[profile.rawValue] = SettingsStore.sanitized(settings)
        active = profile
    }
}

/// Loads and saves `SavedSettings` as JSON in UserDefaults. Corrupt data falls back to what earlier
/// versions stored, else to the defaults.
struct SettingsStore {
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The first load moves what earlier versions stored into one document and saves it at once: the
    /// paired console list drops its copy of the last settings the next time it is saved. A document
    /// that can't be read at all is kept under a key of its own before it is replaced.
    func load() -> SavedSettings {
        let data = defaults.data(forKey: DefaultsKey.settings)
        if let data, var saved = try? JSONDecoder().decode(SavedSettings.self, from: data) {
            saved.profiles = saved.profiles.mapValues(Self.sanitized)
            saved.lastUsed = saved.lastUsed.mapValues(Self.sanitized)
            return saved
        }
        if let data { defaults.set(data, forKey: DefaultsKey.unreadableSettings) }
        let saved = migrated()
        save(saved)
        return saved
    }

    func save(_ saved: SavedSettings) {
        guard let data = try? JSONEncoder().encode(saved) else { return }
        defaults.set(data, forKey: DefaultsKey.settings)
    }

    /// Earlier versions kept the settings in use, each profile's settings and each console's last
    /// settings as separate copies, and the playback and controller options in keys of their own that
    /// applied to all of them. The old keys are left as they were.
    func migrated() -> SavedSettings {
        var saved = SavedSettings()
        saved.selection = defaults.string(forKey: DefaultsKey.connectionProfile).flatMap(ConnectionProfile.init(rawValue:)) ?? .automatic
        let inUse = legacySettingsInUse()
        saved.profiles = (decoded([String: StreamSettings].self, forKey: DefaultsKey.connectionProfiles) ?? [:])
            .filter { ConnectionProfile(rawValue: $0.key).map { $0 != .automatic } ?? false }
            .mapValues(Self.sanitized)
        if saved.profiles[ConnectionProfile.custom.rawValue] == nil {
            saved.profiles[ConnectionProfile.custom.rawValue] = inUse
        }
        // Every change was saved both as the settings in use and under the active profile.
        saved.active = [ConnectionProfile.wifi, .ethernet, .internet, .custom].first { saved.profiles[$0.rawValue] == inUse } ?? .custom
        for console in decoded([LegacyConsole].self, forKey: DefaultsKey.pairedConsoles) ?? [] {
            guard let last = console.lastSettings else { continue }
            saved.lastUsed[console.id] = Self.sanitized(last)
        }
        saved.profiles = saved.profiles.mapValues(applyingLegacyPlayback)
        saved.lastUsed = saved.lastUsed.mapValues(applyingLegacyPlayback)
        saved.input = InputSettings(
            touchpad: defaults.string(forKey: DefaultsKey.touchpad).flatMap(TouchpadMode.init(rawValue:)) ?? .touchAndClick,
            feedback: defaults.string(forKey: DefaultsKey.dualSenseFeedback).flatMap(DualSenseFeedbackMode.init(rawValue:)) ?? .automatic,
            mapping: decoded(ControllerMapping.self, forKey: DefaultsKey.controllerMapping) ?? ControllerMapping())
        return saved
    }

    /// A new install starts in the Balanced picture mode (1080p30 -> 60 with Metal Motion, MetalFX to the screen).
    private func legacySettingsInUse() -> StreamSettings {
        guard let data = defaults.data(forKey: DefaultsKey.streamSettings) else {
            var settings = Self.sanitized(StreamSettings())
            PictureMode.balanced.apply(to: &settings)
            return settings
        }
        return Self.sanitized((try? JSONDecoder().decode(StreamSettings.self, from: data)) ?? StreamSettings())
    }

    private func applyingLegacyPlayback(_ settings: StreamSettings) -> StreamSettings {
        var result = settings
        result.outputResolution = OutputResolution(rawValue: defaults.integer(forKey: DefaultsKey.outputHeight)) ?? .automatic
        result.displayBuffering = defaults.string(forKey: DefaultsKey.displayBuffering).flatMap(DisplayBuffering.init(rawValue:)) ?? .triple
        result.lockSixtyHz = defaults.bool(forKey: DefaultsKey.lockCallback60)
        result.colourMode = defaults.string(forKey: DefaultsKey.colour).flatMap(ColourMode.init(rawValue:)) ?? .automatic
        return result
    }

    private func decoded<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    /// The part of an earlier version's paired console that held its last settings.
    private struct LegacyConsole: Decodable {
        var id: String
        var lastSettings: StreamSettings?
    }

    /// Clamps stored values to what the app offers: a PS5 preset, a bitrate and a sharpness in range.
    static func sanitized(_ settings: StreamSettings) -> StreamSettings {
        var result = settings
        if StreamPreset(settings: result) == nil { StreamPreset.p1080fps30.apply(to: &result) }
        let bitrateRange = StreamSettingsLimits.bitrateRangeKbps
        result.bitrateKbps = min(max(result.bitrateKbps, bitrateRange.lowerBound), bitrateRange.upperBound)
        let sharpnessRange = StreamSettingsLimits.sharpnessRange
        result.sharpness =
            result.sharpness.isFinite
            ? min(max(result.sharpness, sharpnessRange.lowerBound), sharpnessRange.upperBound) : StreamSettingsLimits.defaultSharpness
        result.audioOffsetMs = result.audioOffsetMs.isFinite ? min(250, max(-250, result.audioOffsetMs)) : 0
        return result
    }

    /// The target display if it is still connected (a TV may have been unplugged), else nil = main window's screen.
    static func resolvedDisplayID(_ requested: UInt32?, available: [UInt32]) -> UInt32? {
        guard let requested, available.contains(requested) else { return nil }
        return requested
    }
}

extension StreamSettings {
    /// These settings with `current`'s overlay, output size, buffering, 60 Hz pacing and colour.
    func keepingScreenOptions(of current: StreamSettings) -> StreamSettings {
        var result = self
        result.showOverlay = current.showOverlay
        result.outputResolution = current.outputResolution
        result.displayBuffering = current.displayBuffering
        result.lockSixtyHz = current.lockSixtyHz
        result.colourMode = current.colourMode
        return result
    }

    /// These settings with the ones that apply mid-stream taken from `stored`. Resolution, frame rate,
    /// codec and bitrate are negotiated at connect; display, full screen, output resolution
    /// and 60 Hz pacing set up the window.
    func withLiveSettings(from stored: StreamSettings) -> StreamSettings {
        var result = self
        result.generateFrames = stored.generateFrames
        result.sceneCutFallback = stored.sceneCutFallback
        result.showOverlay = stored.showOverlay
        result.protectSubtitles = stored.protectSubtitles
        result.reticleInputProtection = stored.reticleInputProtection
        result.hudRegions = stored.hudRegions
        result.audioOffsetMs = stored.audioOffsetMs
        result.sharpness = stored.sharpness
        result.upscaler = stored.upscaler
        result.interpolator = stored.interpolator
        result.displayBuffering = stored.displayBuffering
        result.colourMode = stored.colourMode
        return result
    }

    /// "Before" in the before/after comparison (Cmd+Shift+B): the source stream, plainly scaled.
    var comparisonBefore: StreamSettings {
        var plain = StreamSettings()
        plain.generateFrames = false
        plain.upscaler = .sharp
        plain.sharpness = 0
        return withComparedPicture(from: plain)
    }

    /// These settings with `other`'s choices for the fields the comparison switches.
    func withComparedPicture(from other: StreamSettings) -> StreamSettings {
        var result = self
        result.generateFrames = other.generateFrames
        result.upscaler = other.upscaler
        result.sharpness = other.sharpness
        return result
    }

    func hasSameComparedPicture(as other: StreamSettings) -> Bool {
        withComparedPicture(from: other) == self
    }
}
