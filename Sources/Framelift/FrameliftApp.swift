// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Benchmarks
import Darwin
import RemotePlay
import SwiftUI

final class FrameliftAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { AppearanceStore.shared.apply() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        // Also needed when the bare SwiftPM binary is run outside an .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        MainActor.assumeIsolated { AppModel.shared.appDidLaunch() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { AppModel.shared.appShouldTerminate() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.appWillTerminate() }
    }
}

/// `--bench` runs the on-screen benchmark (no PS5 needed) instead of the app; `--quality` and
/// `--upscale` run the offline generated-frame and upscaling benchmarks.
@main
enum SlipstreamEntry {
    static func main() {
        if QualityBench.requested(CommandLine.arguments) {
            QualityBench.main()
        } else if UpscaleBench.requested(CommandLine.arguments) {
            UpscaleBench.main()
        } else if BenchOptions.requested(CommandLine.arguments) {
            BenchApp.main()
        } else {
            FrameliftApp.main()
        }
    }
}

struct FrameliftApp: App {
    @NSApplicationDelegateAdaptor(FrameliftAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared
    @StateObject private var navigation = AppNavigation()
    @StateObject private var language = LanguageStore.shared

    var body: some Scene {
        Window(Text(verbatim: AppIdentity.displayName), id: "main") {
            MainView()
                .environmentObject(model)
                .environmentObject(model.consoles)
                .environmentObject(model.coordinator)
                .environmentObject(model.input)
                .environmentObject(navigation)
                .environmentObject(language)
                .frame(minWidth: Slip.Size.minimum.width, maxWidth: .infinity, minHeight: Slip.Size.minimum.height, maxHeight: .infinity)
                .background(MainWindowStyle())
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(Slip.Size.window)
        .commands { SlipCommands(model: model, coordinator: model.coordinator, navigation: navigation, language: language) }
    }
}

/// The window drags by its title bar area only.
private struct MainWindowStyle: NSViewRepresentable {
    final class Probe: NSView {
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            SlipWindowChrome.apply(to: window)
            window.title = AppIdentity.displayName
            PadFocus.shared.root = window
            // In full screen the toolbar, which is there for the corners only, would cover the top of the page.
            observers = [(NSWindow.willEnterFullScreenNotification, false), (NSWindow.didExitFullScreenNotification, true)].map { name, shown in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                    MainActor.assumeIsolated { window?.toolbar?.isVisible = shown }
                }
            }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

struct SlipCommands: Commands {
    @ObservedObject var model: AppModel
    /// Not observed: it changes every second while streaming. What the menus show arrives through `model`.
    let coordinator: StreamCoordinator
    @ObservedObject var navigation: AppNavigation
    @ObservedObject var language: LanguageStore
    @ObservedObject var appearance = AppearanceStore.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(L("Settings…")) { show(.settings) }.keyboardShortcut(",").disabled(navigation.covered)
            Picker(L("Appearance"), selection: $appearance.choice) {
                ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
            }
            Picker(L("Language"), selection: $language.choice) {
                Text(L("System##choice")).tag(AppLanguage?.none)
                ForEach(AppLanguage.allCases) { Text(verbatim: $0.title).tag(AppLanguage?.some($0)) }
            }
        }
        CommandGroup(replacing: .appInfo) {
            Button(L("About Slipstream")) {
                openWindow(id: "main")
                navigation.open(.about)
            }
            .disabled(navigation.covered)
            if let license = Bundle.main.url(forResource: "LICENSE", withExtension: nil),
                let notices = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")
            {
                Button(L("Show Licenses in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([license, notices]) }
            }
        }
        CommandGroup(replacing: .help) {
            Button(L("Slipstream Help")) {
                openWindow(id: "main")
                navigation.open(.about)
                navigation.aboutPage = .help
            }
            .keyboardShortcut("?")
            .disabled(navigation.covered)
        }
        CommandGroup(before: .toolbar) {
            ForEach([MainScreen.home, .graphics, .performance, .controller, .profile]) { screen in
                Button(screen.title) { show(screen) }.keyboardShortcut(screen.shortcut).disabled(navigation.covered)
            }
            Divider()
        }
        CommandMenu(L("Stream")) {
            Button(coordinator.isRecording ? L("Stop Recording") : L("Start Recording")) { coordinator.toggleRecording() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!coordinator.isRecording && !streaming)
            Button(L("Save Screenshot")) { coordinator.saveScreenshot() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!streaming)
            Button(coordinator.microphoneRequested ? L("Turn Off PS5 Microphone") : L("Turn On PS5 Microphone")) { coordinator.toggleMicrophone() }
                .disabled(!streaming)
            Button(coordinator.isMuted ? L("Turn Sound On") : L("Mute Sound")) { coordinator.toggleMute() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!coordinator.isActive)
            Divider()
            Button(L("Disconnect")) { coordinator.stop() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!coordinator.isActive)
            Toggle(L("Frame Generation"), isOn: $model.settings.generateFrames)
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Button(L("Switch Upscaling · Sharp / MetalFX")) {
                model.settings.upscaler = model.settings.upscaler == .metalFX ? .sharp : .metalFX
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            Toggle(L("On-Screen Statistics"), isOn: $model.settings.showOverlay)
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button(L("Latency Test with Options Button")) {
                coordinator.streamWindowToggledLatencyProbe()
                model.settings.showOverlay = true  // the probe reports in the overlay
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(!coordinator.isActive || !coordinator.debugLogs)
            Divider()
            Button(L("Find Consoles")) { Task { await model.discover() } }
                .keyboardShortcut("r")
                .disabled(model.isDiscovering)
            Button(L("Add Console…")) {
                openWindow(id: "main")
                navigation.pairing = PairingRequest()
            }
            .disabled(model.isBusy || navigation.covered)
            Divider()
            Button(L("Show Recordings in Finder")) { model.revealRecordings() }
            Button(L("Show Logs in Finder")) { model.revealLogs() }
            Button(L("Export Logs…")) { LogExportPanel.run(model) }
        }
    }

    private var streaming: Bool { coordinator.phase == .streaming }

    private func show(_ screen: MainScreen) {
        openWindow(id: "main")
        navigation.screen = screen
    }
}
