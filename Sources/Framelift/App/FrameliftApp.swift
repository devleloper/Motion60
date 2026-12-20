// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Darwin
import SwiftUI

final class FrameliftAppDelegate: NSObject, NSApplicationDelegate {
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
enum Motion60Entry {
    static func main() {
        if QualityBench.requested(CommandLine.arguments) {
            QualityBench.main()
        } else if UpscaleBench.requested(CommandLine.arguments) {
            UpscaleBench.main()
        } else if BenchOptions.requested(CommandLine.arguments) { BenchApp.main() } else { FrameliftApp.main() }
    }
}

struct FrameliftApp: App {
    @NSApplicationDelegateAdaptor(FrameliftAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        Window("Motion60", id: "main") {
            ConsoleListView()
                .environmentObject(model)
                .environmentObject(model.consoles)
                .environmentObject(model.coordinator)
                .environmentObject(model.input)
        }
        .defaultSize(width: 740, height: 580)
        .commands {
            CommandGroup(after: .appInfo) {
                if let license = Bundle.main.url(forResource: "LICENSE", withExtension: nil),
                    let notices = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")
                {
                    Button("Показать лицензии в Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([license, notices])
                    }
                }
            }
            CommandMenu("Трансляция") {
                Button(model.coordinator.isRecording ? "Остановить запись" : "Начать запись") { model.coordinator.toggleRecording() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(!model.coordinator.isRecording && model.coordinator.phase != .streaming)
                Button("Сохранить снимок экрана") { model.coordinator.saveScreenshot() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.coordinator.phase != .streaming)
                Button(model.coordinator.microphoneRequested ? "Выключить микрофон PS5" : "Включить микрофон PS5") {
                    model.coordinator.toggleMicrophone()
                }
                .disabled(model.coordinator.phase != .streaming)
                Divider()
                Button("Отключиться") { model.coordinator.stop() }
                    .keyboardShortcut("q", modifiers: [.command, .shift])
                    .disabled(!model.coordinator.isActive)
                Toggle("Генерация кадров", isOn: $model.settings.generateFrames)
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Сменить масштабирование · Sharp / MetalFX") {
                    model.settings.upscaler = model.settings.upscaler == .metalFX ? .sharp : .metalFX
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                Toggle("Статистика на экране", isOn: $model.settings.showOverlay)
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Button("Проверка задержки кнопкой Options") {
                    model.coordinator.streamWindowToggledLatencyProbe()
                    model.settings.showOverlay = true  // the probe reports in the overlay
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!model.coordinator.isActive || !model.coordinator.debugLogs)
                Divider()
                Button("Найти консоли") { Task { await model.discover() } }
                    .keyboardShortcut("r")
                    .disabled(model.isDiscovering)
                Divider()
                Button("Показать записи в Finder") { model.revealRecordings() }
                Button("Показать журналы в Finder") { model.revealLogs() }
                Button("Экспорт журналов…") { model.exportLogs() }
            }
        }

        Settings {
            SettingsView()
                .environmentObject(model)
        }
    }
}
