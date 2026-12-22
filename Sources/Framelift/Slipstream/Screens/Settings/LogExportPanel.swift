// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import UniformTypeIdentifiers

@MainActor
enum LogExportPanel {
    /// Save panel, then a redacted zip built off the main thread; revealed in Finder when done.
    /// Also the Export Logs menu command.
    static func run(_ model: AppModel) {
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
                    alert.messageText = L("Couldn't export logs")
                    alert.informativeText = SlipMessages.localized(error.localizedDescription)
                    alert.runModal()
                }
            }
        }
    }
}
