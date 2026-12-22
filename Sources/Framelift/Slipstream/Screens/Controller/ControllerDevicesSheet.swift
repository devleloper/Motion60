// SPDX-License-Identifier: AGPL-3.0-only
import Controllers
import SwiftUI

/// The DualSense controllers this Mac is paired with, to disconnect or forget them.
struct ControllerDevicesSheet: View {
    let openBluetoothSettings: () -> Void
    let didUnpair: @MainActor (PairedDualSense, [PairedDualSense]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var devices: [PairedDualSense] = []
    @State private var unpairing: PairedDualSense?
    @State private var busy = false
    @State private var message: String?
    @State private var offersSettings = false

    var body: some View {
        ControllerDevicesContent(devices: devices, busy: busy, message: message, disconnect: { perform(.disconnect, on: $0) },
                                 unpair: { unpairing = $0 }, openSettings: offersSettings ? openBluetoothSettings : nil, done: { dismiss() })
            .frame(width: 480)
            // Bluetooth has no notification for a pairing removed elsewhere. The loop ends with the sheet.
            .task {
                while !Task.isCancelled {
                    if !busy {
                        let snapshot = PairedDualSense.devices()
                        if devices != snapshot { devices = snapshot }
                    }
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
            .interactiveDismissDisabled(busy)
            .alert(L("Unpair controller?"), isPresented: Binding(get: { unpairing != nil }, set: { if !$0 { unpairing = nil } }),
                   presenting: unpairing) { device in
                Button(L("Unpair"), role: .destructive) { perform(.unpair, on: device) }
                Button(L("Cancel"), role: .cancel) {}
            } message: { device in
                Text(L("You'll need to pair %@ again to use it over Bluetooth.", ControllerDevicesContent.displayName(device, among: devices)))
            }
    }

    private func perform(_ action: PairedDualSense.Action, on device: PairedDualSense) {
        guard !busy else { return }
        busy = true
        message = nil
        offersSettings = false
        Task {
            defer { busy = false }
            do {
                try await device.perform(action)
                devices = PairedDualSense.devices()
                switch action {
                case .disconnect: message = L("Controller disconnected.")
                case .unpair:
                    message = L("Controller unpaired.")
                    didUnpair(device, devices)
                }
            } catch PairedDualSense.OperationError.unsupported {
                message = L("In-app unpairing is unavailable on this version of macOS.")
                offersSettings = true
            } catch {
                devices = PairedDualSense.devices()
                message = action == .disconnect ? L("Couldn't disconnect the controller.") : L("Couldn't unpair the controller.")
                offersSettings = true
            }
        }
    }
}

struct ControllerDevicesContent: View {
    let devices: [PairedDualSense]
    var busy = false
    var message: String?
    let disconnect: (PairedDualSense) -> Void
    let unpair: (PairedDualSense) -> Void
    var openSettings: (() -> Void)?
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("Paired controllers")).slipText(20, .semibold).accessibilityAddTraits(.isHeader)
            if devices.isEmpty {
                Text(L("No DualSense controllers are paired with this Mac.")).slipText(15, .regular, Slip.Palette.sub)
            } else {
                ScrollView {
                    VStack(spacing: 0) { ForEach(devices) { row($0) } }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
            }
            if let message { Text(message).slipText(14, .regular, Slip.Palette.sub).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if let openSettings {
                    Button(L("Bluetooth Settings…"), action: openSettings).buttonStyle(SlipLinkButtonStyle()).padding(.leading, -8)
                }
                Spacer()
                Button(L("Done"), action: done).buttonStyle(SlipPrimaryButtonStyle(minWidth: 110, height: 36)).keyboardShortcut(.defaultAction)
            }
            .focusEffectDisabled().disabled(busy)
        }
        .padding(24)
        .slipSheetGlass()
        .slipEscape { if !busy { done() } }
    }

    private func row(_ device: PairedDualSense) -> some View {
        let name = Self.displayName(device, among: devices)
        return SlipRow(title: name, detail: device.isConnected ? L("Connected") : L("Paired"), height: 58) {
            if device.isConnected {
                Button(L("Disconnect controller")) { disconnect(device) }.accessibilityLabel(L("Disconnect %@", name))
            }
            Button(L("Unpair…")) { unpair(device) }.accessibilityLabel(L("Unpair %@", name))
        }
        .buttonStyle(SlipLinkButtonStyle()).focusEffectDisabled().disabled(busy)
    }

    /// Two controllers with one name are told apart by the end of their address.
    static func displayName(_ device: PairedDualSense, among devices: [PairedDualSense]) -> String {
        let duplicate = devices.contains { $0.id != device.id && $0.name.caseInsensitiveCompare(device.name) == .orderedSame }
        return duplicate ? "\(device.name) (\(device.id.suffix(5)))" : device.name
    }
}
