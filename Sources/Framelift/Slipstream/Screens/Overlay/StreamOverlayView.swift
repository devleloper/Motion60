// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Controllers
import RemotePlay
import SwiftUI

/// The controls over the running stream, connected to the app. They act on the stream's real state and stored
/// settings only; what they look like is in StreamOverlayContent.
struct StreamOverlayView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var coordinator: StreamCoordinator
    @EnvironmentObject private var language: LanguageStore
    @EnvironmentObject private var input: InputManager
    @ObservedObject var overlay: StreamOverlayModel
    @StateObject private var devices = DefaultAudioDevices()

    var body: some View {
        StreamOverlayContent(
            state: state, notice: overlay.shownNotice, recordingSince: overlay.recordingSince, perform: perform, open: overlay.open, hide: coordinator.hideControls,
            engage: { overlay.engaged = $0 }, expire: overlay.clear
        ) { panel in
            switch panel {
            case .graphics:
                OverlayGraphicsPage(displays: model.displays, open: showMainWindow) {
                    GraphicsScreen(game: .init(advanced: $overlay.advancedGraphics, resume: close, compare: coordinator.streamWindowToggledCompare))
                }
            case .display:
                DisplayPanel(settings: $model.settings, displays: model.displays, close: close)
            case .controller:
                ConnectedControllerPanel(settings: $model.inputSettings, close: close)
            case .performance:
                OverlayReadings(readings: .current(coordinator), expanded: $overlay.expandedReadings, onPicture: $model.settings.showOverlay)
            case .leave:
                LeaveDialog(console: model.currentConsole?.nickname ?? "PS5", recording: coordinator.isRecording, resume: close) { coordinator.stop() }
            case .audio:
                SoundPanel(output: devices.output, volume: devices.volume.map { volume in Binding(get: { volume }, set: devices.setVolume) },
                           muted: Binding(get: { coordinator.isMuted }, set: { if $0 != coordinator.isMuted { coordinator.toggleMute() } }),
                           microphoneMuted: Binding(get: { !coordinator.microphoneRequested }, set: { muted in
                               if muted == coordinator.microphoneRequested { coordinator.toggleMicrophone() }
                           }),
                           streaming: coordinator.phase == .streaming, close: close)
            case .microphone:
                EmptyView()
            }
        }
        // The Mac's audio devices are followed only while the controls are up.
        .onChange(of: overlay.visible) { _, visible in if !visible { devices.stop() } }
        .onChange(of: model.settings.outputResolution) { _, output in
            guard overlay.visible else { return }
            overlay.show(output == .automatic ? L("Output to match the screen") : L("%@ output", SettingsLabels.output(output)),
                         detail: L("After reconnecting"), seconds: 3)
        }
        .id(language.language)
        .slipRootEnvironment()
    }

    private var state: OverlayState {
        OverlayState(
            visible: overlay.visible, panel: overlay.panel, streaming: coordinator.phase == .streaming,
            generating: model.settings.generateFrames,
            muted: coordinator.isMuted, microphone: coordinator.microphoneRequested, recording: coordinator.isRecording,
            fullscreen: coordinator.isFullscreen, pictureStatistics: model.settings.showOverlay, acted: overlay.shownNotice?.tool)
    }

    private func close() { overlay.panel = nil }

    /// The game keeps running; "Resume" on Home brings it back.
    private func showMainWindow(_ screen: MainScreen, _ section: SettingsSection?) {
        close()
        model.showMainWindow?(screen, section)
    }

    private func perform(_ tool: OverlayTool) {
        // The others open something and give no notice.
        overlay.acted = [.graphics, .performance, .leave].contains(tool) ? nil : tool
        switch tool {
        case .frames: toggleFrames()
        case .graphics: overlay.open(.graphics)
        case .display: summarize(.display, OverlaySummary.output(SessionReadings.current(coordinator).output, chosen: model.settings.outputResolution))
        case .performance: overlay.cycleReadings()
        case .controller: summarize(.controller, OverlaySummary.controller(input.controllerStatus))
        case .audio:
            devices.start()
            summarize(.audio, OverlaySummary.sound(devices.output, volume: devices.volume, muted: coordinator.isMuted))
        case .microphone: toggleMicrophone()
        case .capture: coordinator.saveScreenshot()
        case .record: coordinator.toggleRecording()
        case .window: coordinator.toggleFullscreen()
        case .leave: overlay.toggle(.leave)
        }
    }

    /// The first press says how things are, a second one, or a click on that line, opens the panel.
    private func summarize(_ panel: StreamOverlayModel.Panel, _ text: String) {
        if overlay.panel == panel {
            overlay.panel = nil
            // Closing gives no notice.
            overlay.acted = nil
        } else if overlay.notice?.opens == panel {
            overlay.open(panel)
        } else {
            if overlay.panel != .performance { overlay.panel = nil }
            overlay.show(text, opens: panel, seconds: 4)
        }
    }

    private func toggleMicrophone() {
        let stops = coordinator.microphoneRequested
        coordinator.toggleMicrophone()
        guard stops else { return }
        overlay.acted = .microphone
        overlay.show(L("Microphone muted"), pictureText: "PS5 microphone off", seconds: 3)
    }

    private func toggleFrames() {
        // Measured now: the switch starts the measurement again.
        let received = SessionReadings.current(coordinator).receivedFPS
        model.settings.generateFrames.toggle()
        guard !model.settings.generateFrames, let received else { return }
        overlay.acted = .frames
        overlay.show(L("Frame generation off"), detail: SlipFormat.fps(received), pictureText: "Frame generation off", seconds: 3)
    }

    static func hosted(model: AppModel) -> NSView {
        let overlay = model.coordinator.overlay
        overlay.recordingObserver = model.coordinator.$isRecording.removeDuplicates().sink { overlay.recordingChanged($0) }
        let view = NSHostingView(rootView: StreamOverlayView(overlay: model.coordinator.overlay)
            .environmentObject(model)
            .environmentObject(model.coordinator)
            .environmentObject(model.input)
            .environmentObject(LanguageStore.shared))
        // The stream window sets the size; the controls must not constrain it.
        view.sizingOptions = []
        // Menus opened from the controls match them.
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }
}

/// One line about what a button leads to.
enum OverlaySummary {
    static func output(_ measured: CGSize?, chosen: OutputResolution) -> String {
        L("Output   ·   %@   →   Change", measured == nil ? SettingsLabels.output(chosen) : ReadingText.shortSize(measured))
    }

    static func controller(_ status: ControllerStatus?) -> String {
        guard let pad = status?.connected else { return L("No controller") }
        return join([pad.shortName, status?.transport, status?.battery.map { SlipFormat.percent($0.level) }])
    }

    static func sound(_ output: String?, volume: Double?, muted: Bool) -> String {
        join([output ?? L("Sound"), muted ? L("Audio muted") : volume.map { SlipFormat.percent($0) }])
    }

    private static func join(_ parts: [String?]) -> String { parts.compactMap { $0 }.joined(separator: "   ·   ") }
}
