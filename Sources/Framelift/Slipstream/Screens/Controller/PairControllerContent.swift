// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// Where pairing stands, in the view's own terms.
enum PairControllerPhase: Equatable {
    struct Device: Identifiable, Equatable {
        let id: String
        let name: String
        let isPaired: Bool
    }

    case ready
    case searching
    case found([Device])
    /// Pairing or connecting, with what it is doing.
    case working(String)
    case needsRepair(Device, reason: String)
    case failed(String)
    /// `note` tells what is left to do, if anything.
    case connected(name: String, transport: String?, note: String?)
}

struct PairControllerActions {
    var search: () -> Void = {}
    var pair: (PairControllerPhase.Device) -> Void = { _ in }
    var pairAgain: (PairControllerPhase.Device) -> Void = { _ in }
    var cancel: () -> Void = {}
    var openBluetooth: () -> Void = {}
    var showDevices: () -> Void = {}
    var back: () -> Void = {}
    var finish: () -> Void = {}
}

/// "Connect your controller": the whole window, on its own or as a step of the setup.
struct PairControllerContent: View {
    static let switchingHelp = URL(string: "https://www.playstation.com/en-au/support/hardware/pair-dualsense-controller-bluetooth/")!

    let phase: PairControllerPhase
    /// The step of the setup, from 0, and how many there are.
    var step: (index: Int, count: Int)?
    let actions: PairControllerActions
    @Environment(\.openURL) private var openURL

    var body: some View {
        SetupPage(chrome: SetupChrome(progress: step, back: actions.back), title: title, text: message, primary: primary, secondary: secondary,
                  links: links, more: more, space: space) { stage } detail: { state }
            .slipAnimation(Slip.Motion.panel, value: phase)
    }

    /// The two buttons to hold are marked until the controller is connected.
    private var stage: some View {
        ZStack {
            HardwareBackdrop(kind: .glow)
            HardwareView(layout: .gamepad, callouts: isConnected ? [] : [.create, .home], allowsRotation: false)
        }
    }

    private var isConnected: Bool { if case .connected = phase { true } else { false } }

    private var title: String {
        switch phase {
        case .connected: L("Controller connected")
        case .needsRepair, .failed: L("Couldn't connect")
        case .found: L("Choose your controller")
        default: L("Connect your DualSense")
        }
    }

    private var message: String {
        switch phase {
        case .ready, .searching, .working: L("Hold PS and Create until the controller light starts blinking.")
        case .found: L("Keep the light bar flashing while it pairs.")
        case .needsRepair(_, let reason): reason
        case .failed(let reason): reason
        case .connected(_, _, let note): note ?? L("It's ready to play.")
        }
    }

    // MARK: State

    /// The list of controllers brings its own buttons, up to three rows of them.
    private var space: CGFloat {
        if case .found(let devices) = phase { CGFloat(min(devices.count, 3)) * Self.rowHeight + 28 } else { SetupSpace.control }
    }

    private static let rowHeight: CGFloat = 48

    @ViewBuilder private var state: some View {
        switch phase {
        case .ready:
            hint(L("Turn the controller off first. A USB data cable works too."))
        case .searching:
            SlipAvailability(facts: [L("Searching for DualSense…")], busy: true).padding(.top, 32)
        case .working(let text):
            SlipAvailability(facts: [text], busy: true).padding(.top, 32)
        case .found(let devices):
            ScrollView {
                VStack(spacing: 0) { ForEach(devices) { row($0) } }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: 480).padding(.top, 18)
        case .needsRepair:
            hint(L("Turn the controller off or choose its Mac slot first. Pair Again resets this Mac's saved pairing."))
        case .failed:
            EmptyView()
        case .connected(let name, let transport, _):
            SlipAvailability(facts: [name, transport].compactMap { $0 }).frame(maxWidth: 480).padding(.top, 32)
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).slipText(13, .regular, Slip.Palette.muted).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 480).padding(.top, 38)
    }

    private func row(_ device: PairControllerPhase.Device) -> some View {
        SlipRow(title: device.name, height: Self.rowHeight) {
            Button(device.isPaired ? L("Reconnect") : L("Pair")) { actions.pair(device) }
                .buttonStyle(SlipPrimaryButtonStyle(minWidth: 110, height: 32)).focusEffectDisabled()
                .accessibilityLabel(device.isPaired ? L("Reconnect %@", device.name) : L("Pair %@", device.name))
        }
    }

    // MARK: Actions

    private var primary: SetupAction? {
        switch phase {
        case .ready: SetupAction(title: L("Connect (controller)"), perform: actions.search)
        case .needsRepair(let device, _): SetupAction(title: L("Reconnect")) { actions.pair(device) }
        case .failed: SetupAction(title: L("Try again"), perform: actions.search)
        case .connected: SetupAction(title: step == nil ? L("Done") : L("Continue"), perform: actions.finish)
        case .searching, .working, .found: nil
        }
    }

    private var secondary: SetupAction? {
        switch phase {
        case .searching, .working: SetupAction(title: L("Cancel"), perform: actions.cancel)
        case .needsRepair(let device, _): SetupAction(title: L("Pair Again…")) { actions.pairAgain(device) }
        case .ready, .found, .failed, .connected: nil
        }
    }

    private var links: [SetupLink] {
        switch phase {
        case .found: [SetupLink(title: L("Search again"), perform: actions.search)]
        case .needsRepair:
            [SetupLink(title: L("Switching between devices")) { openURL(Self.switchingHelp) }, SetupLink(title: L("Bluetooth Settings…"), perform: actions.openBluetooth)]
        case .failed: [SetupLink(title: L("Bluetooth Settings…"), perform: actions.openBluetooth)]
        case .ready: step == nil ? [SetupLink(title: L("Paired controllers…"), perform: actions.showDevices)] : [SetupLink(title: L("Set up later"), perform: actions.finish)]
        case .searching, .working, .connected: []
        }
    }

    private var more: [SetupLink] {
        step != nil && phase == .ready ? [SetupLink(title: L("Paired controllers…"), perform: actions.showDevices)] : []
    }
}
