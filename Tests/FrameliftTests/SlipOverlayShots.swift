// SPDX-License-Identifier: AGPL-3.0-only
// The stream controls over a still picture, with invented readings and devices. See SlipShots.
import Controllers
@testable import Presentation
import RemotePlay
import SwiftUI
import Testing
@testable import Framelift

@Suite(.enabled(if: SlipShots.folder != nil), .serialized)
@MainActor
struct SlipOverlayShots {
    private struct Fixture {
        var state = OverlayState()
        var notice: String?
        var recording: TimeInterval?
        var expanded = false
        var readings = SlipOverlayShots.readings()
        var controls = true
        var status: ControllerStatus? = ControllerStatus(
            connected: ControllerIdentity(name: "DualSense Wireless Controller", kind: .dualSense), transport: "Bluetooth",
            battery: ControllerBattery(level: 0.82, charging: false))
        var volume: Double? = 0.72
        var console = "PS5-621"
    }

    private nonisolated static func readings(live: Bool = true) -> SessionReadings {
        var value = SessionReadings()
        value.freshness = live ? .live : .lastVisible
        value.presentedFPS = 59.8
        value.receivedFPS = 30
        value.generatedFPS = 29.8
        value.videoMs = 38
        value.output = CGSize(width: 2560, height: 1440)
        return value
    }

    private static func view(_ fixture: Fixture, focused: Bool = false) -> some View {
        var settings = StreamSettings()
        settings.upscaler = .metalFX
        settings.outputResolution = .qhd
        return ZStack {
            // A test window focuses its first control by itself; the stream window doesn't.
            if !focused { Color.clear.frame(width: 1, height: 1).focusable(interactions: .edit).focusEffectDisabled() }
            Image(nsImage: SlipAssets.image("Images/coast.jpg")!).resizable()
            if fixture.controls {
                StreamOverlayContent(
                    state: fixture.state, notice: fixture.notice.map { .init(text: $0, tool: fixture.state.acted, until: .distantFuture) },
                    recordingSince: fixture.recording.map { Date(timeIntervalSinceNow: -$0) },
                    perform: { _ in }, hide: {}, engage: { _ in }, expire: { _ in }
                ) { panel in
                    switch panel {
                    case .graphics, .microphone: EmptyView()
                    case .display:
                        DisplayPanel(settings: .constant(settings), displays: [DisplayInfo(id: 7, name: "Living Room TV", refreshHz: 60, isBuiltIn: false)], close: {})
                    case .controller: ControllerPanel(status: fixture.status, settings: .constant(InputSettings()), close: {})
                    case .audio:
                        SoundPanel(output: "Studio Display", volume: fixture.volume.map { .constant($0) }, muted: .constant(false), microphoneMuted: .constant(true), close: {})
                    case .performance:
                        OverlayReadings(readings: fixture.readings, expanded: .constant(fixture.expanded), onPicture: .constant(fixture.state.pictureStatistics))
                    case .leave: LeaveDialog(console: fixture.console, recording: fixture.state.recording, resume: {}, leave: {})
                    }
                }
            }
        }
    }

    private static func state(_ change: (inout OverlayState) -> Void) -> OverlayState {
        var state = OverlayState()
        change(&state)
        return state
    }

    /// Named like the Figma frames.
    private static func frames(_ russian: Bool) -> [(String, Fixture)] {
        func answer(_ tool: OverlayTool, _ text: String, _ change: (inout OverlayState) -> Void = { _ in }) -> Fixture {
            Fixture(state: state { $0.acted = tool; change(&$0) }, notice: text)
        }
        let pad = Fixture().status
        return [
            ("Game", Fixture(controls: false)),
            ("StillGame", Fixture(controls: false)),
            ("Tools", Fixture()),
            ("StillTools", Fixture()),
            ("Compact", Fixture(state: state { $0.panel = .performance })),
            ("Expanded", Fixture(state: state { $0.panel = .performance }, expanded: true)),
            ("FrameOff", answer(.frames, L("Frame generation off") + "   ·   30 FPS") { $0.generating = false }),
            ("Resolution", answer(.display, OverlaySummary.output(CGSize(width: 2560, height: 1440), chosen: .qhd))),
            ("PadPanel", answer(.controller, OverlaySummary.controller(pad))),
            ("Audio", answer(.audio, OverlaySummary.sound(russian ? "Динамики Mac" : "Mac speakers", volume: 0.72, muted: false))),
            ("Muted", answer(.microphone, L("Microphone muted"))),
            ("Captured", answer(.capture, L("Screenshot saved"))),
            ("Recording", Fixture(state: state { $0.recording = true }, recording: 12)),
            ("Disconnect", Fixture(state: state { $0.panel = .leave })),
        ]
    }

    @Test(arguments: [("RU", AppLanguage.russian), ("EN", .english)])
    func everyFrame(prefix: String, language: AppLanguage) async throws {
        LanguageStore.shared.language = language
        for (name, fixture) in Self.frames(language == .russian) {
            try await SlipShots.take("\(prefix)_\(name)", language: language, wait: 0.4) { Self.view(fixture) }
        }
    }

    /// What the design doesn't draw: the panels behind the lines, and unusual states.
    @Test func panelsAndStates() async throws {
        LanguageStore.shared.language = .russian
        for (name, panel) in [("DisplayPanel", .display), ("ControllerPanel", .controller), ("SoundPanel", .audio)]
            as [(String, StreamOverlayModel.Panel)] {
            try await SlipShots.take("RU_More_\(name)", wait: 0.4) { Self.view(Fixture(state: Self.state { $0.panel = panel })) }
        }
        try await SlipShots.take("RU_More_States", wait: 0.4) {
            Self.view(Fixture(state: Self.state { $0.muted = true; $0.microphone = true; $0.generating = false; $0.fullscreen = false }, recording: 3_725))
        }
        try await SlipShots.take("RU_More_Contrast", wait: 0.4) {
            Self.view(Fixture(state: Self.state { $0.microphone = true })).environment(\._colorSchemeContrast, .increased)
        }
        try await SlipShots.take("RU_More_Focus", wait: 0.4) { Self.view(Fixture(), focused: true) }
        try await SlipShots.take("RU_More_Hints", wait: 0.4) {
            VStack { ForEach(OverlayTool.allCases) { OverlayHint(title: $0.title(OverlayState()), shortcut: $0.shortcut) } }
        }
    }

    @Test func otherSizes() async throws {
        LanguageStore.shared.language = .russian
        let small = Slip.Size.minimum, large = CGSize(width: 1280, height: 800)
        try await SlipShots.take("RU_820_Expanded", size: small, wait: 0.4) {
            var readings = Self.readings(live: false)
            readings.presentedFPS = 119.9
            readings.output = CGSize(width: 3840, height: 2160)
            readings.videoMs = 1_238
            readings.generatedFPS = nil
            return Self.view(Fixture(state: Self.state { $0.panel = .performance; $0.streaming = false; $0.pictureStatistics = true }, expanded: true, readings: readings))
        }
        try await SlipShots.take("RU_820_Compact", size: small, wait: 0.4) {
            Self.view(Fixture(state: Self.state { $0.panel = .performance; $0.streaming = false }, readings: SessionReadings()))
        }
        try await SlipShots.take("RU_820_Sound", size: small, wait: 0.4) { Self.view(Fixture(state: Self.state { $0.panel = .audio }, volume: nil)) }
        try await SlipShots.take("RU_820_NoController", size: small, wait: 0.4) {
            Self.view(Fixture(state: Self.state { $0.panel = .controller }, notice: L("Unstable connection. Lower the bitrate in Settings or use a wired connection."), status: nil))
        }
        try await SlipShots.take("RU_820_Disconnect", size: small, wait: 0.4) {
            Self.view(Fixture(state: Self.state { $0.panel = .leave; $0.recording = true }, console: "PlayStation 5 in the living room upstairs"))
        }
        try await SlipShots.take("RU_1280_Tools", size: large, wait: 0.4) { Self.view(Fixture()) }
        try await SlipShots.take("RU_1280_Disconnect", size: large, wait: 0.4) { Self.view(Fixture(state: Self.state { $0.panel = .leave })) }
    }
}
