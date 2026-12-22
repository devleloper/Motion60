// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import RemotePlay
import SwiftUI
import UniformTypeIdentifiers

struct PerformanceReportSheet: View {
    @EnvironmentObject private var coordinator: StreamCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var exportError: String?

    var body: some View {
        PerformanceReport(history: coordinator.motionHistory, exportError: exportError, save: save) { dismiss() }
    }

    private func save() {
        // Taken before the panel opens: the samples keep moving while it is up.
        let csv = coordinator.motionHistory.csv
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = AppIdentity.displayName + ".csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try csv.write(to: url, atomically: true, encoding: .utf8)
            exportError = nil
        } catch {
            exportError = error.localizedDescription
        }
    }
}

/// The last minute of frame rates and the CSV export.
struct PerformanceReport: View {
    let history: MotionHistory
    var exportError: String?
    let save: () -> Void
    let close: () -> Void

    var body: some View {
        // A hidden window shows no frames; those seconds say nothing about smoothness.
        let values = history.visibleFPS
        VStack(alignment: .leading, spacing: 0) {
            Text(L("Game smoothness")).slipText(24, .semibold).accessibilityAddTraits(.isHeader)
            Text(L("Average %@   ·   Minimum %@", ReadingText.fps(history.visibleAverageFPS), ReadingText.fps(values.min())))
                .slipText(15, .medium, Slip.Palette.ice).monospacedDigit().padding(.top, 10)
            HStack(spacing: 12) {
                VStack(alignment: .trailing) {
                    ForEach(["60", "30", "0"], id: \.self) { mark in
                        Text(verbatim: mark)
                        if mark != "0" { Spacer(minLength: 0) }
                    }
                }
                .slipText(13, .regular, Slip.Palette.sub).monospacedDigit().accessibilityHidden(true)
                SmoothnessChart(values: values).padding(.vertical, 7 - SmoothnessChart.inset)
            }
            .frame(height: 140).padding(.top, 22)
            Text(L("Frames on screen per second   ·   %@ of 60 samples, one per second", String(values.count)))
                .slipText(13, .regular, Slip.Palette.sub).monospacedDigit().padding(.top, 10)
            Text(L("Seconds with the game window hidden are left out here and kept in the CSV file."))
                .slipText(13, .regular, Slip.Palette.sub).lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            if let exportError {
                Text(L("Couldn't save the file. %@", exportError)).slipText(14, .regular, Slip.Palette.red)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 12)
            }
            HStack {
                Button(L("Save CSV…"), action: save).buttonStyle(SlipSecondaryButtonStyle()).disabled(history.points.isEmpty)
                Spacer()
                Button(L("Done"), action: close).buttonStyle(SlipPrimaryButtonStyle(minWidth: 130, height: 40)).keyboardShortcut(.defaultAction)
            }
            .focusEffectDisabled().padding(.top, 26)
        }
        .padding(28).frame(width: 580).slipSheetGlass()
        .onExitCommand(perform: close)
    }
}

private struct SmoothnessChart: View {
    /// Room for the end marker, which the canvas would cut.
    static let inset: CGFloat = 4
    let values: [Double]

    var body: some View {
        Canvas { context, canvas in
            let size = CGSize(width: canvas.width - Self.inset, height: canvas.height - 2 * Self.inset)
            context.translateBy(x: 0, y: Self.inset)
            for row in 0...2 {
                let y = size.height * CGFloat(row) / 2
                let line = Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }
                context.stroke(line, with: .color(Slip.Palette.line), lineWidth: 1)
            }
            let points = values.enumerated().map { index, value in
                CGPoint(x: size.width * CGFloat(index) / CGFloat(max(1, values.count - 1)),
                        y: size.height * (1 - CGFloat(min(60, max(0, value))) / 60))
            }
            context.stroke(Path { $0.addLines(points) }, with: .color(Slip.Palette.active),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            // One sample has no line to draw.
            if let last = points.last {
                context.fill(Path(ellipseIn: CGRect(x: last.x - 3, y: last.y - 3, width: 6, height: 6)), with: .color(Slip.Palette.ice))
            }
        }
        .accessibilityElement()
        .accessibilityLabel(L("Frames on screen per second"))
        .accessibilityValue(ReadingText.fps(values.last))
    }
}
