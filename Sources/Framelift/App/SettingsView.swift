// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(DualSenseFeedbackMode.defaultsKey) private var feedback: DualSenseFeedbackMode = .automatic
    @AppStorage(TouchpadMode.defaultsKey) private var touchpad: TouchpadMode = .clickOnly
    @AppStorage(DebugLogs.defaultsKey) private var debugLogs = DebugLogs.enabledByDefault
    @AppStorage(VideoRecording.defaultsKey) private var recordVideo = false
    @AppStorage(DisplayBuffering.defaultsKey) private var buffering: DisplayBuffering = .triple
    @AppStorage(OutputResolution.key) private var outputHeight = 0
    @State private var hasSessionLogs = false
    @State private var confirmDeleteLogs = false
    @State private var deleteError: String?
    @State private var showFrameCheck = false

    var body: some View {
        TabView {
            streamSettings.tabItem { Label("Трансляция", systemImage: "network") }
            pictureSettings.tabItem { Label("Изображение", systemImage: "film") }
            soundSettings.tabItem { Label("Звук", systemImage: "speaker.wave.2") }
            advancedSettings.tabItem { Label("Дополнительно", systemImage: "slider.horizontal.3") }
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
        .confirmationDialog("Удалить журналы Motion60?", isPresented: $confirmDeleteLogs, titleVisibility: .visible) {
            Button("Удалить журналы", role: .destructive) {
                guard !model.coordinator.isActive else { return }
                do { try LogFolders.deleteLogs() } catch { deleteError = error.localizedDescription }
                refreshLogAvailability()
            }
        } message: {
            Text("Видеозаписи сохранятся.")
        }
        .alert("Не удалось удалить журналы", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
            Button("OK") { deleteError = nil }
        } message: {
            Text(deleteError ?? "")
        }
    }

    private var streamSettings: some View {
        Form {
            Section("Профиль сети") {
                Picker("Профиль", selection: Binding(get: { model.profileSelection }, set: { model.selectProfile($0) })) {
                    ForEach(ConnectionProfile.allCases) { Text($0.title).tag($0) }
                }
                .help("Локальная сеть или интернет выбираются в меню «Подключить».")
                LabeledContent("Соединение", value: model.localConnectionName)
                HStack {
                    Text("\(model.activeProfile.recommendedBitrate / 1000) Mbps · HEVC").foregroundStyle(.secondary)
                    Spacer()
                    Button("По умолчанию") { model.restoreProfileDefaults() }
                }
            }
            Section("Видеопоток") {
                Toggle("Генерация кадров 30 → 60", isOn: $model.settings.generateFrames)
                Picker("Вывод Mac", selection: $outputHeight) {
                    ForEach(OutputResolution.allCases, id: \.rawValue) { option in
                        Text(option.label).tag(option.rawValue)
                    }
                }
                Text("«Экран» — точное разрешение экрана, пиксель в пиксель (самая чёткая картинка). 2K/4K — фиксированный размер: если экран больше, macOS дорастянет кадр и он станет мягче. Применяется при подключении.").settingsHelp()
                Picker("Поток с PS5", selection: presetBinding) {
                    ForEach(Self.presets) { Text($0.description(generating: model.settings.generateFrames)).tag($0) }
                }
                LabeledContent("Битрейт до") {
                    HStack {
                        Slider(value: bitrateBinding, in: bitrateRange, step: 1)
                            .accessibilityLabel("Максимальный битрейт в мегабитах в секунду")
                        Text("\(model.settings.bitrateKbps / 1000) Mbps").monospacedDigit().frame(width: 72, alignment: .trailing)
                    }
                }
                if model.coordinator.isActive { Text("Для смены разрешения, частоты потока или битрейта подключись заново.").settingsHelp() }
            }
            Section("Игра через интернет") { InternetPlaySettings(account: model.psn) }
        }
        .formStyle(.grouped)
    }

    private var pictureSettings: some View {
        Form {
            Section("Экран") {
                Picker("Монитор", selection: $model.settings.targetDisplayID) {
                    Text("Экран этого окна").tag(UInt32?.none)
                    ForEach(model.displays) { Text($0.label + ($0.isBuiltIn ? " (встроенный)" : "")).tag(UInt32?.some($0.id)) }
                    if let missingDisplayID { Text("Монитор отключён").tag(UInt32?.some(missingDisplayID)) }
                }
                Toggle("На весь экран", isOn: $model.settings.fullscreen)
            }
            Section("Чёткость") {
                Picker("Генератор кадров", selection: $model.settings.interpolator) {
                    ForEach(InterpolatorKind.allCases) { kind in
                        Text(kind.title).tag(kind)
                            .disabled(kind == .appleML && !AppleLLFIInterpolator.isSupported)
                    }
                }
                .help("Metal Motion: компенсация движения на GPU, ≈3 мс на пару 1080p. Apple ML: VideoToolbox LLFI, ≈11 мс, лучше на сложном движении (частицы, дым).")
                Toggle("Защищать субтитры и интерфейс игры", isOn: $model.settings.protectSubtitles)
                Toggle("Уменьшать шлейф прицела (эксперимент)", isOn: $model.settings.reticleInputProtection)
                    .disabled(!model.settings.protectSubtitles)
                    .help("Защищает прицел до генерации. Возможны дополнительная задержка и искажения у прицела.")
                LabeledContent("Выбрано областей защиты", value: "\(model.settings.hudRegions.count)")
                Button("Проверить генерацию…") { showFrameCheck = true }
                    .disabled(model.coordinator.isActive)
                    .help("Проверь тестовый ролик или запись и выдели области защиты интерфейса.")
            }
            Section("Масштабирование") {
                Picker("Алгоритм", selection: $model.settings.upscaler) {
                    Text("Sharp").tag(Upscaler.sharp)
                    Text("Apple MetalFX").tag(Upscaler.metalFX)
                    if AppleMLUpscaler.isSupported || model.settings.upscaler == .appleML {
                        Text("Apple ML (720p)").tag(Upscaler.appleML)
                    }
                }
                if model.settings.upscaler == .appleML {
                    Text("Увеличивает подходящие кадры 720p до 1080p. Если времени мало, включается Sharp.").settingsHelp()
                }
                LabeledContent("Резкость") {
                    HStack {
                        Slider(value: $model.settings.sharpness, in: StreamSettingsLimits.sharpnessRange, step: 0.05)
                            .accessibilityLabel("Резкость")
                        Text(model.settings.sharpness, format: .number.precision(.fractionLength(2))).monospacedDigit().frame(width: 42)
                    }
                }
                .help("С MetalFX — адаптивная к контрасту резкость после масштабирования (без ореолов).")
            }
        }
        .formStyle(.grouped)
    }

    private var soundSettings: some View {
        Form {
            Section("Синхронизация звука") {
                LabeledContent("Режим", value: "Авто")
                LabeledContent("Сдвиг звука") {
                    HStack {
                        Slider(value: $model.settings.audioOffsetMs, in: -250...250, step: 10)
                            .accessibilityLabel("Сдвиг звука в миллисекундах")
                        Text("\(Int(model.settings.audioOffsetMs)) ms").monospacedDigit().frame(width: 62)
                    }
                }
                .help("Отрицательное значение сдвигает звук вперёд, положительное задерживает.")
                Button("Сбросить сдвиг") { model.settings.audioOffsetMs = 0 }
            }

        }
        .formStyle(.grouped)
    }

    private var advancedSettings: some View {
        Form {
            Section("Воспроизведение") {
                Picker("Буферы вывода", selection: $buffering) {
                    ForEach(DisplayBuffering.allCases.reversed()) { Text($0.title).tag($0) }
                }
            }
            Section("Контроллер") {
                Picker("Вибрация", selection: $feedback) {
                    ForEach(DualSenseFeedbackMode.allCases) { Text($0.title).tag($0) }
                }
                .help("В автоматическом режиме все эффекты доступны по USB, стандартная вибрация работает и по Bluetooth.")
                Picker("Сенсорная панель", selection: $touchpad) {
                    ForEach(TouchpadMode.allCases) { Text($0.title).tag($0) }
                }
                ControllerMappingView()
            }
            Section("Диагностика") {
                Toggle("Статистика на экране (⇧⌘O)", isOn: $model.settings.showOverlay)
                    .help("Задержка видео на Mac не учитывает контроллер, сеть и обработку на PS5.")
                Toggle("Писать журнал отладки", isOn: $debugLogs)
                HStack {
                    Button("Экспорт…") { model.exportLogs() }
                    Button("Показать") { model.revealLogs() }
                    Button("Удалить…") { confirmDeleteLogs = true }.disabled(!hasSessionLogs || model.coordinator.isActive)
                }
            }
            Section("Записи") {
                Toggle("Сохранять исходное видео", isOn: $recordVideo)
                    .help("До 5 минут без звука со следующего подключения.")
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

private extension Text {
    func settingsHelp() -> some View {
        font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
