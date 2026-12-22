// SPDX-License-Identifier: AGPL-3.0-only
import Controllers
import RemotePlay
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
    @AppStorage(DefaultsKey.hideCableTip) private var hideCableTip = true

    var body: some View {
        VStack(spacing: 0) {
            MotionPanel(busy: isBusy)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            List {
                if let status = input.controllerStatus {
                    Section("Controller") {
                        ControllerSetupView(status: status, didUnpair: input.didUnpairDualSense)
                    }
                }
                Section("My consoles") {
                    if store.consoles.isEmpty {
                        Text("Turn on your PS5 and click “+” to pair it.")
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
                            if model.hasLastSettings(console) {
                                Button("Restore Last Settings") { model.useLastSettings(console) }
                            }
                            Button("Pair Again…") { pairing = PairRequest(host: console.host) }
                            Button("Remove…", role: .destructive) { removing = console }
                        }
                    }
                }
                if !model.unpairedDiscovered.isEmpty {
                    Section("On local network") {
                        ForEach(model.unpairedDiscovered) { found in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(found.name)
                                    Text("\(found.address) · \(found.standby ? "Rest mode" : "On")")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Pair…") { pairing = PairRequest(host: found.address) }
                            }
                        }
                    }
                }
            }
            if !hideCableTip {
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
                        Label("Search", systemImage: "antenna.radiowaves.left.and.right")
                    }
                }
                .help("Find a PS5 on the local network")
                .disabled(model.isDiscovering)
                Button {
                    pairing = PairRequest(host: model.unpairedDiscovered.first?.address ?? "")
                } label: {
                    Label("Add PS5", systemImage: "plus")
                }
                .help("Pair a PS5 using the code from its Remote Play settings")
                Button { showCableSetup = true } label: {
                    Label("Ethernet", systemImage: "cable.connector")
                }
                .help("Connect a PS5 by cable")
                SettingsLink {
                    Label("Settings", systemImage: "gearshape")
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
            "Remove \(removing?.nickname ?? "console")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { console in
            Button("Remove", role: .destructive) { model.removeConsole(console) }
        } message: { _ in
            Text("To pair again, you will need a new code from the PS5.")
        }
        .alert(item: $model.errorAlert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message))
        }
    }

    private var isBusy: Bool { coordinator.isActive || model.busyMessage != nil }
}

private struct CableTip: View {
    var showSetup: () -> Void
    var hide: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "cable.connector")
                .foregroundStyle(.secondary)
            Text("For a stable connection, connect your PS5 with an Ethernet cable.")
                .font(.callout)
            Spacer()
            Button("Set Up", action: showSetup)
            Button("Don’t Show Again", action: hide)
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
            Text("Ethernet connection").font(.title2.bold())
            VStack(alignment: .leading, spacing: 8) {
                Text("Connect").font(.headline)
                Text("1. Connect the PS5 and the Mac with an Ethernet cable. A MacBook needs a USB-C adapter.")
                Text("2. On the PS5, open **Settings › Network › Settings › Set Up Internet Connection** and choose the wired network.")
                Text("3. In \(AppIdentity.displayName), click **Search**, then pair or connect the console.")
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Share the Mac’s internet connection (optional)").font(.headline)
                Text("1. Open **System Settings › General › Sharing**.")
                Text("2. Click **ⓘ** next to **Internet Sharing**. Share from **Wi-Fi** to Ethernet and click **Done**.")
                Text("3. Turn on **Internet Sharing**.")
            }
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Open Sharing") { NSWorkspace.shared.open(Self.sharingSettings) }
                Button("Done") { dismiss() }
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
                Button("On Local Network", action: connect)
                Button("Over the Internet…", action: internet)
                Divider()
                Button("Wake Only", action: wake).disabled(found?.standby == false)
            } label: { Text("Connect") } primaryAction: { connect() }
            .menuStyle(.borderedButton)
            .buttonStyle(.borderedProminent)
            .fixedSize()
            .disabled(busy)
            .help("Connect over the local network, or choose internet access from the menu")
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    private var statusText: String {
        guard let found else { return "Not found on local network" }
        return found.standby ? "Rest mode" : "Ready"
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
                    Button("Cancel") { coordinator.stop() }
                    if coordinator.isRecording { Button("Stop Recording") { coordinator.toggleRecording() } }
                case .streaming:
                    Button(coordinator.isRecording ? "Stop Recording" : "Record") { coordinator.toggleRecording() }
                    Button("Disconnect") { coordinator.stop() }
                case .idle, .stopping:
                    if model.busyMessage != nil { Button("Cancel") { model.cancelPendingConnection() } }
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
        case .streaming: return "Streaming"
        case .stopping: return "Ending session…"
        }
    }

    private var presetText: String {
        StreamPreset(settings: model.settings)?.description(generating: model.settings.generateFrames) ?? "\(model.settings.height)p"
    }
}
