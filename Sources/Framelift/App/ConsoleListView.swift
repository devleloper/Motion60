// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

struct ConsoleListView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: ConsoleStore
    @EnvironmentObject private var coordinator: StreamCoordinator
    @EnvironmentObject private var input: InputManager
    @State private var pairing: PairRequest?
    @State private var removing: PairedConsole?
    @State private var internetConsole: PairedConsole?
    @State private var showCableSetup = false
    @AppStorage("framelift.hideCableTip") private var hideCableTip = true

    var body: some View {
        VStack(spacing: 0) {
            MotionPanel(busy: isBusy)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            List {
                if let status = input.controllerStatus {
                    Section("Контроллер") {
                        ControllerSetupView(status: status, didUnpair: input.didUnpairDualSense)
                    }
                }
                Section("Мои консоли") {
                    if store.consoles.isEmpty {
                        Text("Включи PS5 и нажми «+» для привязки консоли.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.consoles) { console in
                        PairedConsoleRow(console: console, found: model.match(console), busy: isBusy) {
                            Task { await model.wake(console) }
                        } connect: {
                            Task { await model.connect(console) }
                        } internet: {
                            internetConsole = console
                        }
                        .contextMenu {
                            if console.lastSettings != nil {
                                Button("Вернуть последние настройки") { model.useLastSettings(console) }
                            }
                            Button("Привязать заново…") { pairing = PairRequest(host: console.host) }
                            Button("Удалить…", role: .destructive) { removing = console }
                        }
                    }
                }
                if !model.unpairedDiscovered.isEmpty {
                    Section("В локальной сети") {
                        ForEach(model.unpairedDiscovered) { found in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(found.name)
                                    Text("\(found.address) · \(found.standby ? "Режим покоя" : "Включена")")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Привязать…") { pairing = PairRequest(host: found.address) }
                            }
                        }
                    }
                }
            }
            if showsCableTip {
                Divider()
                CableTip(showSetup: { showCableSetup = true }, hide: { hideCableTip = true })
            }
            Divider()
            StatusBar()
        }
        .frame(minWidth: 680, minHeight: 525)
        .toolbar {
            ToolbarItemGroup {
                Button {
                    Task { await model.discover() }
                } label: {
                    if model.isDiscovering {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Поиск", systemImage: "antenna.radiowaves.left.and.right")
                    }
                }
                .help("Найти PS5 в локальной сети")
                .disabled(model.isDiscovering)
                Button {
                    pairing = PairRequest(host: model.unpairedDiscovered.first?.address ?? "")
                } label: {
                    Label("Добавить PS5", systemImage: "plus")
                }
                .help("Привязать PS5 с помощью кода из настроек дистанционной игры")
                Button { showCableSetup = true } label: {
                    Label("Ethernet", systemImage: "cable.connector")
                }
                .help("Подключение PS5 по кабелю")
                SettingsLink {
                    Label("Настройки", systemImage: "gearshape")
                }
            }
        }
        .sheet(isPresented: $showCableSetup) { CableSetupSheet() }
        .sheet(item: $internetConsole) { console in
            InternetConsoleSheet(account: model.psn, console: console).environmentObject(model)
        }
        .sheet(item: $pairing) { request in
            PairSheet(initialHost: request.host)
                .environmentObject(model)
        }
        .confirmationDialog(
            "Удалить \(removing?.nickname ?? "консоль")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { console in
            Button("Удалить", role: .destructive) { store.remove(console.id) }
        } message: { _ in
            Text("Для повторной привязки потребуется новый код с PS5.")
        }
        .alert(item: $model.errorAlert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message))
        }
    }

    private var isBusy: Bool { coordinator.isActive || model.busyMessage != nil }

    private var showsCableTip: Bool { !hideCableTip }
}

private struct CableTip: View {
    var showSetup: () -> Void
    var hide: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "cable.connector")
                .foregroundStyle(.secondary)
            Text("Для стабильной связи подключи PS5 по Ethernet.")
                .font(.callout)
            Spacer()
            Button("Настроить", action: showSetup)
            Button("Больше не показывать", action: hide)
                .buttonStyle(.borderless)
                .font(.callout)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

private struct CableSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    private static let sharingSettings = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension")!

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Подключение по Ethernet").font(.title2.bold())
            VStack(alignment: .leading, spacing: 8) {
                Text("Подключить").font(.headline)
                Text("1. Соедини PS5 и Mac кабелем Ethernet. Для MacBook понадобится адаптер USB-C.")
                Text("2. На PS5 открой **Настройки › Сеть › Настройки › Установить соединение с Интернетом** и выбери проводную сеть.")
                Text("3. В Motion60 нажми **Поиск**, затем привяжи или подключи консоль.")
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Общий доступ к интернету с Mac (по желанию)").font(.headline)
                Text("1. Открой **Системные настройки › Основные › Общий доступ**.")
                Text("2. Нажми **ⓘ** рядом с пунктом **Общий интернет**. Выбери раздачу с **Wi-Fi** на Ethernet и нажми **Готово**.")
                Text("3. Включи **Общий интернет**.")
            }
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Открыть общий доступ") { NSWorkspace.shared.open(Self.sharingSettings) }
                Button("Готово") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 540)
    }
}

private struct PairRequest: Identifiable {
    let id = UUID()
    var host: String
}

private struct PairedConsoleRow: View {
    var console: PairedConsole
    var found: DiscoveredConsole?
    var busy: Bool
    var wake: () -> Void
    var connect: () -> Void
    var internet: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "playstation.logo")
                .font(.title2)
                .foregroundStyle(statusColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(console.nickname).font(.headline)
                Text("\(console.host) · \(statusText)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("В локальной сети", action: connect)
                Button("Через интернет…", action: internet)
                Divider()
                Button("Только разбудить", action: wake).disabled(found?.standby == false)
            } label: { Text("Подключить") } primaryAction: { connect() }
            .menuStyle(.borderedButton)
            .buttonStyle(.borderedProminent)
            .fixedSize()
            .disabled(busy)
            .help("Подключиться по локальной сети или выбрать в меню доступ через интернет")
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    private var statusText: String {
        guard let found else { return "Не найдена в локальной сети" }
        return found.standby ? "Режим покоя" : "Готова"
    }

    private var statusColor: Color {
        guard let found else { return .secondary }
        return found.standby ? .orange : .green
    }
}

private struct StatusBar: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var coordinator: StreamCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 16) {
                if let message = activity {
                    if coordinator.phase != .streaming { ProgressView().controlSize(.small) }
                    Text(message)
                } else {
                    Label(model.targetDisplayLabel, systemImage: "display")
                    Label(presetText, systemImage: "film")
                }
                Spacer()
                switch coordinator.phase {
                case .connecting:
                    Button("Отменить") { coordinator.stop() }
                if coordinator.isRecording { Button("Остановить запись") { coordinator.toggleRecording() } }
                case .streaming:
                    Button(coordinator.isRecording ? "Остановить запись" : "Запись") { coordinator.toggleRecording() }
                    Button("Отключиться") { coordinator.stop() }
                case .idle, .stopping:
                    if model.busyMessage != nil { Button("Отменить") { model.cancelPendingConnection() } }
                }
            }
            if let message = coordinator.recordingMessage {
                Text(message).font(.caption).textSelection(.enabled)
            }
            }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var activity: String? {
        if let busy = model.busyMessage { return busy }
        switch coordinator.phase {
        case .idle: return nil
        case .connecting(let text): return text
        case .streaming: return "Идёт трансляция"
        case .stopping: return "Завершаю сеанс…"
        }
    }

    private var presetText: String {
        StreamPreset(settings: model.settings)?.description(generating: model.settings.generateFrames) ?? "\(model.settings.height)p"
    }
}
