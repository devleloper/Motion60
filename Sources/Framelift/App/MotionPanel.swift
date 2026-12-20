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
                        Label("Отчёт", systemImage: "chart.xyaxis.line")
                    }
                }
                if !streaming {
                    Button { showCalibration = true } label: {
                        Label("Подобрать режим", systemImage: "gauge.with.dots.needle.67percent")
                    }
                    .disabled(busy)
                } else {
                    Toggle("Генерация", isOn: $model.settings.generateFrames)
                        .toggleStyle(.switch)
                }
            }
            if streaming {
                if history.live, let point = history.points.last {
                    if point.visible == false {
                        if let previous = history.lastVisiblePoint {
                            Text("Последний замер видимого окна · " + previous.dimensions).font(.caption)
                            MotionMetrics(point: previous)
                        }
                    } else {
                        MotionMetrics(point: point)
                        Text(point.dimensions).font(.caption.monospacedDigit())
                    }
                    Text(history.advice.title).font(.callout).foregroundStyle(accent)
                } else {
                    ProgressView("Собираю данные с экрана…").controlSize(.small)
                }
            } else {
                HStack {
                    Picker("Вывод Mac", selection: $outputHeight) {
                        ForEach(OutputResolution.allCases, id: \.rawValue) { option in
                            Text(option.label).tag(option.rawValue)
                        }
                    }.frame(width: 242)
                    Spacer()
                    Button("2K · 30 → 60 FPS") { qhd(interpolation: true) }
                    Button("2K · 60 FPS с PS5") { qhd(interpolation: false) }
                }.disabled(busy)
                pictureModes
                presets
                HStack(spacing: 12) {
                    displayPicker
                    Spacer(minLength: 0)
                    Toggle("Ритм 60", isOn: $lockCallback60)
                        .toggleStyle(.checkbox).disabled(busy)
                        .help("Запросить 60 вызовов в секунду на экране 120 Гц со следующего подключения")
                    Toggle("На весь экран", isOn: $model.settings.fullscreen)
                        .toggleStyle(.checkbox)
                        .disabled(busy)
                    Toggle("FPS", isOn: $model.settings.showOverlay)
                        .toggleStyle(.checkbox)
                        .help("Показать статистику во время игры  ⇧⌘O")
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
                .help(mode.help + "  ⇧⌘B в игре — сравнить до/после.")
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
            Button("Экран этого окна") { model.settings.targetDisplayID = nil }
            ForEach(model.displays) { display in
                Button(display.label) { model.settings.targetDisplayID = display.id }
            }
        } label: {
            Label(model.settings.targetDisplayID.flatMap { id in model.displays.first { $0.id == id }?.label }
                    ?? "Экран этого окна", systemImage: "display")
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
            metric("На экране", String(format: "%.0f FPS", point.displayed))
            metric("С консоли", String(format: "%.0f FPS", point.real))
            metric("Добавлено", String(format: "%.0f FPS", point.generated))
            metric("Масштаб", point.encodedScale.label)
            metric("Видео на Mac", point.videoMs > 0 ? String(format: "%.1f мс", point.videoMs) : "—")
            metric("Интервал p95", point.gapMs.map { String(format: "%.1f мс", $0) } ?? "—")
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
            Text("Плавность игры").font(.title2.bold())
            if let point = history.lastVisiblePoint ?? history.points.last {
                MotionMetrics(point: point)
                Text(point.dimensions).font(.headline.monospacedDigit())
                Text("Последний видимый замер при наличии · Задержка видео от получения на Mac до показа кадра, без времени отклика PS5.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let values = history.points.map(\.displayed)
            HStack {
                Text("Вывод на экран").font(.headline)
                Spacer()
                Text(String(format: "Среднее %.1f FPS · Минимум %.0f FPS", history.meanFPS ?? 0, values.min() ?? 0))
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
                .accessibilityLabel("Частота вывода кадров")
            }
            .frame(height: 92).padding(.vertical, 6)
            Text("Последние замеры (\(values.count) из 60) · примерно раз в секунду").font(.caption).foregroundStyle(.secondary)
            Text(history.advice.title).font(.callout)
            if let exportError { Text(exportError).foregroundStyle(.red) }
            HStack {
                Button("Сохранить CSV…", action: save)
                Spacer()
                Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction)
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
