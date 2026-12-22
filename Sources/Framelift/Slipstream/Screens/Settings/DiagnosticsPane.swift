// SPDX-License-Identifier: AGPL-3.0-only
import RemotePlay
import SwiftUI

struct DiagnosticsPane: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(DefaultsKey.debugLogs) private var debugLogs = DebugLogs.enabledByDefault
    @EnvironmentObject private var coordinator: StreamCoordinator
    @State private var hasLogs = false
    @State private var confirmsDelete = false
    @State private var deleteError: String?

    var body: some View {
        DiagnosticsPaneContent(
            showsOverlay: $model.settings.showOverlay, debugLogs: $debugLogs, streaming: coordinator.isActive, canDelete: hasLogs && !coordinator.isActive, deleteError: deleteError,
            exportLogs: { LogExportPanel.run(model) },
            showLogs: model.revealLogs, deleteLogs: { confirmsDelete = true })
        .onAppear(perform: refresh)
        .onChange(of: coordinator.phase, refresh)
        .confirmationDialog(L("Delete Slipstream logs?"), isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button(L("Delete logs"), role: .destructive, action: delete)
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("Video recordings will be kept."))
        }
    }

    private func refresh() { hasLogs = !LogFolders.sessionsWithLogs().isEmpty }

    private func delete() {
        guard !coordinator.isActive else { return }
        do { try LogFolders.deleteLogs(); deleteError = nil } catch { deleteError = error.localizedDescription }
        refresh()
    }
}

struct DiagnosticsPaneContent: View {
    @Binding var showsOverlay: Bool
    @Binding var debugLogs: Bool
    var streaming = false
    var canDelete = false
    var deleteError: String?
    var exportLogs: () -> Void = {}
    var showLogs: () -> Void = {}
    var deleteLogs: () -> Void = {}

    var body: some View {
        SettingsPane(section: .diagnostics) {
            SlipToggleRow(title: L("Performance overlay"), isOn: $showsOverlay).help("⇧⌘O")
            SlipToggleRow(title: L("Debug log"), detail: streaming ? L("Applies after reconnecting.") : nil, isOn: $debugLogs)
                .help(L("Applies after reconnecting."))
            SlipActionRow(title: L("Export logs"), detail: L("Names, accounts and addresses are replaced with placeholders."),
                          value: L("Save…"), action: exportLogs)
            SlipActionRow(title: L("Log folder"), value: L("Show in Finder"), action: showLogs)
            SlipActionRow(title: L("Delete logs"), value: L("Delete…"), action: deleteLogs).disabled(!canDelete)
            if let deleteError { SettingsError(text: L("Couldn't delete logs. %@", deleteError)) }
        }
    }
}
