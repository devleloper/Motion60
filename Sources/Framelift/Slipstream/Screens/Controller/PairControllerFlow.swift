// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Controllers
import SwiftUI

/// Pairs a DualSense with this Mac over Bluetooth, or notices one plugged in by cable.
struct PairControllerFlow: View {
    @EnvironmentObject private var input: InputManager
    var step: (index: Int, count: Int)?
    let back: () -> Void
    let finished: () -> Void

    @StateObject private var pairing = DualSensePairing()
    /// The controller the user chose, to notice its connection while another one is in use.
    @State private var chosen: PairControllerPhase.Device?
    @State private var connected: PairControllerPhase?
    @State private var repairing: PairControllerPhase.Device?
    @State private var showsDevices = false

    var body: some View {
        PairControllerContent(phase: phase, step: step, actions: PairControllerActions(
            search: search, pair: pair, pairAgain: { repairing = $0 }, cancel: { pairing.cancel() }, openBluetooth: Self.openBluetoothSettings,
            showDevices: { showsDevices = true }, back: back, finish: finished))
            .onChange(of: input.controllerStatus?.connected) { _, controller in
                guard let controller else { return }
                pairing.cancel(connected: true)
                connected = .connected(name: controller.shortName, transport: input.controllerStatus?.transport, note: nil)
            }
            .task(id: secondController) { await waitForSecondController() }
            .onDisappear { pairing.cancel(connected: input.controllerStatus?.connected != nil) }
            .alert(L("Pair this controller again?"), isPresented: Binding(get: { repairing != nil }, set: { if !$0 { repairing = nil } }),
                   presenting: repairing) { device in
                Button(L("Pair Again"), role: .destructive) { pairAgain(device) }
                Button(L("Cancel"), role: .cancel) {}
            } message: { _ in
                Text(L("This removes only this controller's saved Bluetooth pairing from this Mac. Keep the controller unplugged and flashing in pairing mode while it pairs again."))
            }
            .sheet(isPresented: $showsDevices) {
                ControllerDevicesSheet(openBluetoothSettings: Self.openBluetoothSettings, didUnpair: input.didUnpairDualSense).slipRootEnvironment()
            }
    }

    private var phase: PairControllerPhase { connected ?? PairControllerPhase(pairing.state) }

    private func search() {
        connected = nil
        chosen = nil
        pairing.search()
    }

    private func pair(_ device: PairControllerPhase.Device) {
        guard let candidate = candidate(device) else { return }
        chosen = device
        pairing.pair(candidate)
    }

    private func pairAgain(_ device: PairControllerPhase.Device) {
        guard let candidate = candidate(device) else { return }
        chosen = device
        pairing.pairAgain(candidate)
    }

    private func candidate(_ device: PairControllerPhase.Device) -> DualSensePairing.Candidate? {
        switch pairing.state {
        case .found(let candidates): candidates.first { $0.id == device.id }
        case .needsRepair(let candidate, _): candidate.id == device.id ? candidate : nil
        default: nil
        }
    }

    // MARK: A second controller

    /// Input stays with the controller in use, so a second one never shows up in `controllerStatus`.
    private var secondController: String? {
        guard case .connecting = pairing.state, input.controllerStatus?.connected != nil else { return nil }
        return chosen?.id
    }

    private func waitForSecondController() async {
        guard let id = secondController else { return }
        while !Task.isCancelled {
            if let device = PairedDualSense.devices().first(where: { $0.id == id }), device.isConnected {
                pairing.cancel(connected: true)
                connected = .connected(name: device.name, transport: "Bluetooth",
                                       note: L("To play with it, disconnect the controller you're using now."))
                return
            }
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        }
    }

    static func openBluetoothSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") { NSWorkspace.shared.open(url) }
    }
}

extension PairControllerPhase {
    init(_ state: DualSensePairing.State) {
        self = switch state {
        case .idle: .ready
        case .searching: .searching
        case .found(let candidates): .found(candidates.map(Device.init))
        case .repairing: .working(L("Removing the old Mac pairing…"))
        case .pairing: .working(L("Pairing…"))
        case .connecting: .working(L("Connecting…"))
        case .needsRepair(let candidate, let message): .needsRepair(Device(candidate), reason: SlipMessages.localized(message))
        case .failed(let message): .failed(SlipMessages.localized(message))
        }
    }
}

private extension PairControllerPhase.Device {
    init(_ candidate: DualSensePairing.Candidate) {
        self.init(id: candidate.id, name: candidate.name, isPaired: candidate.isPaired)
    }
}
