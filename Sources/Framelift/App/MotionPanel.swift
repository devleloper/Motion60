// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Main-window controls, outside the frame presentation path.
struct MotionPanel: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var coordinator: StreamCoordinator
    @AppStorage(DisplayCadence.lockSixtyKey) private var lockCallback60 = false
    @AppStorage(OutputResolution.key) private var outputHeight = 0
    @State private var showCalibration = false
    @State private var showReport = false
    let busy: Bool

    private var streaming: Bool { coordinator.phase == .streaming }
    private var history: MotionHistory { coordinator.motionHistory }
    private var profile: MotionProfile? { MotionProfile.matching(model.settings) }
    private var accent: Color { Color(red: 0.42, green: 0.92, blue: 0.87) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: "waveform.path").font(.title2).foregroundStyle(accent)
                Text("Motion60").font(.title3.weight(.bold))
                Spacer()
                if !history.points.isEmpty {
                    Button { showReport = true } label: {
                        Label("Report", systemImage: "chart.xyaxis.line")
                    }
                }
                if !streaming {
                    Button { showCalibration = true } label: {
                        Label("Find best mode", systemImage: "gauge.with.dots.needle.67percent")
                    }
                    .disabled(busy)
                } else {
                    Toggle("Frame generation", isOn: $model.settings.generateFrames)
                        .toggleStyle(.switch)
                }
            }
            if streaming {
                if history.live, let point = history.points.last {
                    if point.visible == false {
                        if let previous = history.lastVisiblePoint {
                            Text("Last visible-window measurement · " + previous.dimensions).font(.caption)
                            MotionMetrics(point: previous)
                        }
                    } else {
                        MotionMetrics(point: point)
                        Text(point.dimensions).font(.caption.monospacedDigit())
                    }
                    Text(history.advice.title).font(.callout).foregroundStyle(accent)
                } else {
                    ProgressView("Collecting on-screen data…").controlSize(.small)
                }
            } else {
                HStack {
                    Picker("Mac output", selection: $outputHeight) {
                        ForEach(OutputResolution.allCases, id: \.rawValue) { option in
                            Text(option.label).tag(option.rawValue)
                        }
                    }.frame(width: 242)
                    Spacer()
                    Button("2K · 30 → 60 FPS") { qhd(interpolation: true) }
                    Button("2K · 60 FPS from PS5") { qhd(interpolation: false) }
                }.disabled(busy)
                pictureModes
                presets
                HStack(spacing: 12) {
                    displayPicker
                    Spacer(minLength: 0)
                    Toggle("60 Hz pacing", isOn: $lockCallback60)
                        .toggleStyle(.checkbox).disabled(busy)
                        .help("Request 60 callbacks per second on a 120 Hz display, starting with the next connection")
                    Toggle("Full screen", isOn: $model.settings.fullscreen)
                        .toggleStyle(.checkbox)
                        .disabled(busy)
                    Toggle("FPS", isOn: $model.settings.showOverlay)
                        .toggleStyle(.checkbox)
                        .help("Show stats during play  ⇧⌘O")
                }
            }
        }
        .padding(18)
        .foregroundStyle(.white)
        .tint(Color(red: 0.04, green: 0.44, blue: 0.48))
        .environment(\.colorScheme, .dark)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.06, green: 0.10, blue: 0.19),
                                             Color(red: 0.07, green: 0.21, blue: 0.26)],
                                     startPoint: .leading, endPoint: .trailing))
        }
        .sheet(isPresented: $showCalibration) { CalibrationSheet { apply($0) } }
        .sheet(isPresented: $showReport) { MotionReport(history: history) }
        .onChange(of: busy) { if busy { showCalibration = false } }
    }

    /// One click: stream, generation, generator, scaler and output for the whole session.
    private var pictureModes: some View {
        let current = PictureMode.matching(model.settings, outputHeight: outputHeight)
        return HStack(spacing: 6) {
            ForEach(PictureMode.allCases) { mode in
                let selected = current == mode
                Button { apply(mode) } label: {
                    Text(mode.label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(selected ? Color.black : Color.white)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 35)
                        .background(selected ? accent : Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(mode.help + "  ⇧⌘B in game compares before/after.")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(busy)
            }
        }
    }

    private func apply(_ mode: PictureMode) {
        guard !busy else { return }
        outputHeight = mode.outputResolution.rawValue
        var value = model.settings
        mode.apply(to: &value)
        model.settings = value
    }

    private var presets: some View {
        HStack(spacing: 6) {
            ForEach(MotionProfile.allCases) { option in
                let selected = profile == option
                let available = true  // Metal Motion generates on every Metal GPU
                Button { apply(option) } label: {
                    Text(option.label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(selected ? Color.black : Color.white)
                        .lineLimit(1).minimumScaleFactor(0.86)
                        .frame(maxWidth: .infinity, minHeight: 35)
                        .background(selected ? accent : Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(option.help)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(busy || !available)
                .opacity(available ? 1 : 0.4)
            }
        }
    }

    private var displayPicker: some View {
        Menu {
            Button("This window's display") { model.settings.targetDisplayID = nil }
            ForEach(model.displays) { display in
                Button(display.label) { model.settings.targetDisplayID = display.id }
            }
        } label: {
            Label(model.settings.targetDisplayID.flatMap { id in model.displays.first { $0.id == id }?.label }
                    ?? "This window's display", systemImage: "display")
                .lineLimit(1)
        }
        .frame(maxWidth: 300, alignment: .leading)
        .disabled(busy)
    }

    private func qhd(interpolation: Bool) {
        guard !busy else { return }
        outputHeight = OutputResolution.qhd.rawValue
        var value = model.settings
        OutputResolution.configureQHD60(&value, interpolation: interpolation)
        value.interpolator = .metalMotion
        model.settings = value
    }

    private func apply(_ option: MotionProfile) {
        guard !busy else { return }
        var value = model.settings
        option.apply(to: &value)
        model.settings = value
    }
}

private struct MotionMetrics: View {
    let point: MotionHistory.Point

    var body: some View {
        HStack(spacing: 14) {
            metric("Displayed", String(format: "%.0f FPS", point.displayed))
            metric("From console", String(format: "%.0f FPS", point.real))
            metric("Generated", String(format: "%.0f FPS", point.generated))
            metric("Scale", point.encodedScale.label)
            metric("Mac video", point.videoMs > 0 ? String(format: "%.1f ms", point.videoMs) : "—")
            metric("Interval p95", point.gapMs.map { String(format: "%.1f ms", $0) } ?? "—")
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.82)
            Text(value).font(.title3.weight(.medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.78)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MotionReport: View {
    let history: MotionHistory
    @Environment(\.dismiss) private var dismiss
    @State private var exportError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Game smoothness").font(.title2.bold())
            if let point = history.lastVisiblePoint ?? history.points.last {
                MotionMetrics(point: point)
                Text(point.dimensions).font(.headline.monospacedDigit())
                Text("Last visible measurement when available · Video latency from receipt on the Mac to frame display, excluding PS5 response time.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let values = history.points.map(\.displayed)
            HStack {
                Text("Display output").font(.headline)
                Spacer()
                Text(String(format: "Average %.1f FPS · Minimum %.0f FPS", history.meanFPS ?? 0, values.min() ?? 0))
                    .font(.callout).monospacedDigit()
            }
            HStack {
                VStack { Text("60"); Spacer(); Text("30"); Spacer(); Text("0") }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Canvas { context, size in
                    for row in 0...2 {
                        let y = size.height * CGFloat(row) / 2
                        var line = Path()
                        line.move(to: CGPoint(x: 0, y: y))
                        line.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(line, with: .color(.secondary.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }
                    var curve = Path()
                    for (i, value) in values.enumerated() {
                        let x = size.width * CGFloat(i) / CGFloat(max(1, values.count - 1))
                        let y = size.height * (1 - CGFloat(min(60, value)) / 60)
                        let point = CGPoint(x: x, y: y)
                        if i == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
                        context.fill(Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)), with: .color(.teal))
                    }
                    context.stroke(curve, with: .color(.teal), lineWidth: 2)
                }
                .accessibilityLabel("Displayed frame rate")
            }
            .frame(height: 92).padding(.vertical, 6)
            Text("Recent samples (\(values.count) of 60) · about once per second").font(.caption).foregroundStyle(.secondary)
            Text(history.advice.title).font(.callout)
            if let exportError { Text(exportError).foregroundStyle(.red) }
            HStack {
                Button("Save CSV…", action: save)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 635)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Motion60.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try history.csv.write(to: url, atomically: true, encoding: .utf8) }
        catch { exportError = error.localizedDescription }
    }
}
