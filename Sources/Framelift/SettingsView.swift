// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Controllers
import Presentation
import RemotePlay
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(DefaultsKey.debugLogs) private var debugLogs = DebugLogs.enabledByDefault
    @AppStorage(DefaultsKey.recordVideo) private var recordVideo = false
    @State private var hasSessionLogs = false
    @State private var confirmDeleteLogs = false
    @State private var deleteError: String?
    @State private var showFrameCheck = false

    var body: some View {
        TabView {
            streamSettings.tabItem { Label("Stream", systemImage: "network") }
            pictureSettings.tabItem { Label("Picture", systemImage: "film") }
            soundSettings.tabItem { Label("Sound", systemImage: "speaker.wave.2") }
            advancedSettings.tabItem { Label("Advanced", systemImage: "slider.horizontal.3") }
        }
        .frame(width: 600, height: 560)
        .onAppear {
            model.refreshDisplays()
            model.refreshConnectionProfile()
            refreshLogAvailability()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshConnectionProfile()
        }
        .onChange(of: model.coordinator.phase) {
            refreshLogAvailability()
            if model.coordinator.isActive { showFrameCheck = false }
        }
        .sheet(isPresented: $showFrameCheck) {
            FrameGenerationCheckView(regions: $model.settings.hudRegions, automatic: model.settings.protectSubtitles)
        }
        .confirmationDialog("Delete \(AppIdentity.displayName) logs?", isPresented: $confirmDeleteLogs, titleVisibility: .visible) {
            Button("Delete Logs", role: .destructive) {
                guard !model.coordinator.isActive else { return }
                do { try LogFolders.deleteLogs() } catch { deleteError = error.localizedDescription }
                refreshLogAvailability()
            }
        } message: {
            Text("Video recordings will be kept.")
        }
        .alert("Couldn't delete logs", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
            Button("OK") { deleteError = nil }
        } message: {
            Text(deleteError ?? "")
        }
    }

    private var streamSettings: some View {
        Form {
            Section("Network profile") {
                Picker("Profile", selection: Binding(get: { model.profileSelection }, set: { model.selectProfile($0) })) {
                    ForEach(ConnectionProfile.allCases) { Text($0.title).tag($0) }
                }
                .help("Choose local network or internet in the Connect menu.")
                LabeledContent("Connection", value: model.localConnectionName)
                HStack {
                    Text("\(model.activeProfile.recommendedBitrate / 1000) Mbps · HEVC").foregroundStyle(.secondary)
                    Spacer()
                    Button("Defaults") { model.restoreProfileDefaults() }
                }
            }
            Section("Video stream") {
                Toggle("Frame generation 30 → 60", isOn: $model.settings.generateFrames)
                Picker("Mac output", selection: $model.settings.outputResolution) {
                    ForEach(OutputResolution.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Text("“Screen” uses the display's exact resolution, pixel-exact (sharpest image). 2K/4K are fixed sizes: on a larger display macOS scales the frame up and it gets softer. Applies on connect.").settingsHelp()
                Picker("PS5 stream", selection: presetBinding) {
                    ForEach(Self.presets) { Text($0.description(generating: model.settings.generateFrames)).tag($0) }
                }
                LabeledContent("Max bitrate") {
                    HStack {
                        Slider(value: bitrateBinding, in: bitrateRange, step: 1)
                            .accessibilityLabel("Maximum bitrate in megabits per second")
                        Text("\(model.settings.bitrateKbps / 1000) Mbps").monospacedDigit().frame(width: 72, alignment: .trailing)
                    }
                }
                if model.coordinator.isActive { Text("Reconnect to change resolution, stream frame rate or bitrate.").settingsHelp() }
            }
            Section("Internet play") { InternetPlaySettings(account: model.psn) }
        }
        .formStyle(.grouped)
    }

    private var pictureSettings: some View {
        Form {
            Section("Display") {
                Picker("Monitor", selection: $model.settings.targetDisplayID) {
                    Text("This window's display").tag(UInt32?.none)
                    ForEach(model.displays) { Text($0.label + ($0.isBuiltIn ? " (built-in)" : "")).tag(UInt32?.some($0.id)) }
                    if let missingDisplayID { Text("Monitor disconnected").tag(UInt32?.some(missingDisplayID)) }
                }
                Toggle("Full screen", isOn: $model.settings.fullscreen)
            }
            Section("Clarity") {
                Picker("Frame generator", selection: $model.settings.interpolator) {
                    ForEach(InterpolatorKind.allCases) { kind in
                        Text(kind.title).tag(kind)
                            .disabled(kind == .appleML && !AppleLLFIInterpolator.isSupported)
                    }
                }
                .help("Metal Motion: GPU motion compensation, ≈3 ms per 1080p pair. Apple ML: VideoToolbox LLFI, ≈11 ms, better on complex motion (particles, smoke).")
                Toggle("Protect subtitles and game HUD", isOn: $model.settings.protectSubtitles)
                Toggle("Reduce crosshair ghosting (experimental)", isOn: $model.settings.reticleInputProtection)
                    .disabled(!model.settings.protectSubtitles)
                    .help("Protects the crosshair before frame generation. May add latency and artifacts around the crosshair.")
                LabeledContent("Protected regions selected", value: "\(model.settings.hudRegions.count)")
                Button("Check Frame Generation…") { showFrameCheck = true }
                    .disabled(model.coordinator.isActive)
                    .help("Check a test clip or recording and mark HUD regions to protect.")
            }
            Section("Upscaling") {
                Picker("Algorithm", selection: $model.settings.upscaler) {
                    Text("Sharp").tag(Upscaler.sharp)
                    Text("Apple MetalFX").tag(Upscaler.metalFX)
                    if AppleMLUpscaler.isSupported || model.settings.upscaler == .appleML {
                        Text("Apple ML (720p)").tag(Upscaler.appleML)
                    }
                }
                if model.settings.upscaler == .appleML {
                    Text("Upscales eligible 720p frames to 1080p. Falls back to Sharp when time is short.").settingsHelp()
                }
                LabeledContent("Sharpness") {
                    HStack {
                        Slider(value: $model.settings.sharpness, in: StreamSettingsLimits.sharpnessRange, step: 0.05)
                            .accessibilityLabel("Sharpness")
                        Text(model.settings.sharpness, format: .number.precision(.fractionLength(2))).monospacedDigit().frame(width: 42)
                    }
                }
                .help("With MetalFX: contrast-adaptive sharpening after upscaling (no halos).")
            }
        }
        .formStyle(.grouped)
    }

    private var soundSettings: some View {
        Form {
            Section("Audio sync") {
                LabeledContent("Mode", value: "Auto")
                LabeledContent("Audio offset") {
                    HStack {
                        Slider(value: $model.settings.audioOffsetMs, in: -250...250, step: 10)
                            .accessibilityLabel("Audio offset in milliseconds")
                        Text("\(Int(model.settings.audioOffsetMs)) ms").monospacedDigit().frame(width: 62)
                    }
                }
                .help("Negative values play audio earlier, positive values delay it.")
                Button("Reset Offset") { model.settings.audioOffsetMs = 0 }
            }
        }
        .formStyle(.grouped)
    }

    private var advancedSettings: some View {
        Form {
            Section("Playback") {
                Picker("Output buffers", selection: $model.settings.displayBuffering) {
                    ForEach(DisplayBuffering.allCases.reversed()) { Text($0.title).tag($0) }
                }
            }
            Section("Controller") {
                Picker("Haptics", selection: $model.inputSettings.feedback) {
                    ForEach(DualSenseFeedbackMode.allCases) { Text($0.title).tag($0) }
                }
                .help("In Auto mode all effects are available over USB; standard rumble also works over Bluetooth.")
                Picker("Touchpad", selection: $model.inputSettings.touchpad) {
                    ForEach(TouchpadMode.allCases) { Text($0.title).tag($0) }
                }
                ControllerMappingView(mapping: $model.inputSettings.mapping)
            }
            Section("Diagnostics") {
                Toggle("On-screen stats (⇧⌘O)", isOn: $model.settings.showOverlay)
                    .help("Mac video latency excludes the controller, network and PS5 processing.")
                Toggle("Write debug log", isOn: $debugLogs)
                HStack {
                    Button("Export…") { Self.exportLogs(model) }
                    Button("Show") { model.revealLogs() }
                    Button("Delete…") { confirmDeleteLogs = true }.disabled(!hasSessionLogs || model.coordinator.isActive)
                }
            }
            Section("Recordings") {
                Toggle("Save source video", isOn: $recordVideo)
                    .help("Up to 5 minutes, without audio, starting with the next connection.")
            }
        }
        .formStyle(.grouped)
    }

    private func refreshLogAvailability() {
        hasSessionLogs = !LogFolders.sessionsWithLogs().isEmpty
    }

    private var missingDisplayID: UInt32? {
        guard let id = model.settings.targetDisplayID, !model.displays.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    private var bitrateRange: ClosedRange<Double> {
        let limits = StreamSettingsLimits.bitrateRangeKbps
        return Double(limits.lowerBound) / 1000...Double(limits.upperBound) / 1000
    }

    private static let presets: [StreamPreset] = [.p1080fps30, .p1080fps60, .p720fps30, .p720fps60]

    private var presetBinding: Binding<StreamPreset> {
        Binding {
            StreamPreset(settings: model.settings) ?? .p1080fps30
        } set: { preset in
            preset.apply(to: &model.settings)
        }
    }

    private var bitrateBinding: Binding<Double> {
        Binding {
            Double(model.settings.bitrateKbps) / 1000
        } set: { value in
            model.settings.bitrateKbps = UInt32((value * 1000).rounded())
        }
    }
}

extension SettingsView {
    /// Save panel, then a redacted zip built off the main thread; revealed in Finder when done.
    /// Also the Export Logs menu command.
    static func exportLogs(_ model: AppModel) {
        let exporter = model.makeLogExporter()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = exporter.fileName
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try exporter.export(to: url) }
            DispatchQueue.main.async {
                switch result {
                case .success:
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                case .failure(let error):
                    let alert = NSAlert()
                    alert.messageText = "Couldn't export logs"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            }
        }
    }
}

private extension Text {
    func settingsHelp() -> some View {
        font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
