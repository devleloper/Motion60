// SPDX-License-Identifier: AGPL-3.0-only
// The edits of the Graphics screen before "Apply profile". No view code, so every rule is testable.
import Foundation
import Presentation
import RemotePlay

struct GraphicsDraft: Equatable {
    /// The app's settings as last seen.
    private(set) var saved: StreamSettings
    /// The same settings with the edits.
    private(set) var settings: StreamSettings
    private(set) var profile: GraphicsProfile

    init(saved: StreamSettings) {
        self.saved = saved
        settings = saved
        profile = .matching(saved)
    }

    var hasChanges: Bool { settings != saved }

    mutating func select(_ profile: GraphicsProfile) {
        settings = profile.applied(to: settings)
        self.profile = profile
    }

    /// One of the picture modes the profiles don't cover.
    mutating func apply(_ mode: PictureMode) {
        mode.apply(to: &settings)
        profile = .matching(settings)
    }

    mutating func edit(_ change: (inout StreamSettings) -> Void) {
        change(&settings)
        settleProfile()
    }

    /// Follows a change made elsewhere, such as a menu command or another network profile: what was edited
    /// here stays, everything else becomes the new value.
    mutating func rebase(on current: StreamSettings) {
        guard current != saved else { return }
        var merged = current
        for field in Self.fields { field(saved, settings, &merged) }
        saved = current
        settings = merged
        settleProfile()
    }

    /// Custom stays open even when the values happen to equal a profile, so its controls don't disappear under the
    /// pointer. On a Mac without Apple ML, Quality has the values of Smooth; the one that was chosen stays selected.
    private mutating func settleProfile() {
        guard let mode = profile.mode, PictureMode.matching(settings, among: [mode]) == nil else { return }
        profile = .matching(settings)
    }

    private typealias Field = (_ saved: StreamSettings, _ edited: StreamSettings, _ merged: inout StreamSettings) -> Void

    private static func field<Value: Equatable>(_ path: WritableKeyPath<StreamSettings, Value>) -> Field {
        { saved, edited, merged in
            if edited[keyPath: path] != saved[keyPath: path] { merged[keyPath: path] = edited[keyPath: path] }
        }
    }

    private static let fields: [Field] = [
        field(\.width), field(\.height), field(\.streamFPS), field(\.generateFrames), field(\.bitrateKbps), field(\.codec),
        field(\.targetDisplayID), field(\.fullscreen), field(\.sceneCutFallback), field(\.showOverlay), field(\.protectSubtitles),
        field(\.reticleInputProtection), field(\.hudRegions), field(\.audioOffsetMs), field(\.sharpness), field(\.upscaler),
        field(\.interpolator), field(\.outputResolution), field(\.displayBuffering), field(\.lockSixtyHz), field(\.colourMode),
    ]
}

/// A setting that a running stream takes only when it connects again.
enum ReconnectSetting: String, CaseIterable {
    case stream, output, display, fullscreen, pacing, connection

    /// The ones that differ and `withLiveSettings` leaves alone.
    static func changed(from running: StreamSettings, to next: StreamSettings) -> [ReconnectSetting] {
        let reached = running.withLiveSettings(from: next)
        return allCases.filter { setting in
            switch setting {
            case .stream: reached.width != next.width || reached.height != next.height || reached.streamFPS != next.streamFPS
            case .output: reached.outputResolution != next.outputResolution
            case .display: reached.targetDisplayID != next.targetDisplayID
            case .fullscreen: reached.fullscreen != next.fullscreen
            case .pacing: reached.lockSixtyHz != next.lockSixtyHz
            case .connection: reached.bitrateKbps != next.bitrateKbps || reached.codec != next.codec
            }
        }
    }

    var title: String {
        switch self {
        case .stream: L("Source stream quality")
        case .output: L("Output resolution")
        case .display: L("Display")
        case .fullscreen: L("Start fullscreen")
        case .pacing: L("60 Hz sync")
        case .connection: L("Bitrate and codec")
        }
    }

    static func list(_ settings: [ReconnectSetting]) -> String {
        settings.map { $0.title.prefix(1).lowercased() + $0.title.dropFirst() }.joined(separator: ", ")
    }
}

/// The line beside the action: when a running game takes the changes.
enum GraphicsStatus: Equatable {
    case saved
    case unsaved
    /// A game is running and every change reaches it at once.
    case unsavedLive
    case unsavedReconnect([ReconnectSetting])
    case awaitingReconnect([ReconnectSetting])

    init(draft: GraphicsDraft, streaming: Bool, awaiting: [ReconnectSetting]) {
        guard draft.hasChanges else {
            self = streaming && !awaiting.isEmpty ? .awaitingReconnect(awaiting) : .saved
            return
        }
        guard streaming else {
            self = .unsaved
            return
        }
        let changes = ReconnectSetting.changed(from: draft.saved, to: draft.settings)
        self = changes.isEmpty ? .unsavedLive : .unsavedReconnect(changes)
    }

    /// `text` without the list of settings.
    var brief: String? {
        switch self {
        case .saved, .unsaved, .unsavedLive: text
        case .unsavedReconnect: L("Some changes will need a reconnect.")
        case .awaitingReconnect: L("Saved. Some changes work after a reconnect.")
        }
    }

    var text: String? {
        switch self {
        case .saved: nil
        case .unsaved: L("Not saved yet.")
        case .unsavedLive: L("The game will get the changes at once.")
        case .unsavedReconnect(let settings): L("Will need a reconnect: %@.", ReconnectSetting.list(settings))
        case .awaitingReconnect(let settings): L("Saved. After a reconnect: %@.", ReconnectSetting.list(settings))
        }
    }
}
