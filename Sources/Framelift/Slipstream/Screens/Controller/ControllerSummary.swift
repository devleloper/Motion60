// SPDX-License-Identifier: AGPL-3.0-only
// The Controller screen's words and small decisions, apart from the views so they can be tested.
import Controllers
import Foundation
import RemotePlay

enum ControllerSection: String, CaseIterable, Identifiable {
    case vibration, triggers, touchpad, mapping
    var id: String { rawValue }

    var title: String {
        switch self {
        case .vibration: L("Haptics")
        case .triggers: L("Adaptive triggers (tab)")
        case .touchpad: L("Touchpad")
        case .mapping: L("Button mapping (tab)")
        }
    }

    var callouts: Set<GamepadCallout> {
        switch self {
        case .vibration: [.leftGrip, .rightGrip]
        case .triggers: [.leftTrigger, .rightTrigger]
        case .touchpad: [.touchpad]
        case .mapping: [.cross, .circle, .square, .triangle]
        }
    }
}

extension ControllerIdentity {
    /// "DualSense" for what the system calls "DualSense Wireless Controller"; other makers' names stay as they are.
    var shortName: String {
        switch kind {
        case .dualSense: name.localizedCaseInsensitiveContains("edge") ? "DualSense Edge" : "DualSense"
        case .dualShock: "DualShock 4"
        case .xbox, .other: name
        }
    }
}

/// What the screen says about the controller.
struct ControllerSummary: Equatable {
    let isConnected: Bool
    let name: String
    /// Under the name: how to connect it, while it isn't.
    let caption: String?
    /// The page's right corner: transport and charge, without the parts that aren't known.
    let facts: [String]
    /// False only for a connected pad that can't have adaptive triggers.
    let hasAdaptiveTriggers: Bool

    init(_ status: ControllerStatus?) {
        guard let controller = status?.connected else {
            isConnected = false
            hasAdaptiveTriggers = true
            facts = [L("Not connected")]
            if let last = status?.lastConnected {
                name = last.shortName
                caption = Self.reconnectHint(last.kind)
            } else {
                name = L("No controller")
                caption = L("Connect a DualSense by Bluetooth or USB.")
            }
            return
        }
        isConnected = true
        hasAdaptiveTriggers = controller.kind == .dualSense
        name = controller.shortName
        caption = nil
        var known = [status?.transport ?? L("Connected")]
        if let battery = status?.battery {
            let level = SlipFormat.percent(battery.level)
            known.append(battery.charging ? L("%@, charging", level) : level)
        }
        facts = known
    }

    private static func reconnectHint(_ kind: ControllerIdentity.Kind) -> String {
        switch kind {
        case .dualSense, .dualShock: L("Last connected. Press PS to reconnect.")
        case .xbox: L("Last connected. Press the Xbox button to reconnect.")
        case .other: L("Last connected. Turn it on to reconnect.")
        }
    }
}

extension ControllerEffectIntensity {
    /// What the slider offers, in rising order.
    static let limits: [Self] = [.weak, .medium, .strong]
    var percent: Double { (Double(scale) * 100).rounded() }
}

extension ControllerMapping {
    enum Layout { case standard, swapped, custom }

    /// What the buttons do now. A saved mapping that is switched off counts as the standard one.
    var layout: Layout { !enabled || !isCustomized ? .standard : onlySwapsCrossAndCircle ? .swapped : .custom }

    static var swappedCrossAndCircle: Self {
        var mapping = Self()
        mapping.swapCrossAndCircle()
        return mapping
    }

    var onlySwapsCrossAndCircle: Bool { Self.sources.allSatisfy { self[$0] == Self.swappedCrossAndCircle[$0] } }

    /// Some button does something other than its own job.
    var isCustomized: Bool { Self.sources.contains { self[$0] != $0 } }

    /// A change made by the user is meant to be used.
    mutating func assign(_ target: Control, to source: Control) {
        self[source] = target
        enabled = true
    }

    mutating func swapCrossAndCircle() {
        let cross = self[.cross]
        assign(self[.circle], to: .cross)
        assign(cross, to: .circle)
    }
}

extension ControllerMapping.Control {
    var localizedTitle: String {
        switch self {
        case .up: L("D-pad up")
        case .down: L("D-pad down")
        case .left: L("D-pad left")
        case .right: L("D-pad right")
        case .create: L("Create button")
        case .unassigned: L("Not assigned")
        case .cross, .circle, .square, .triangle, .options, .touchpad: L(title)
        case .l1, .r1, .l2, .r2, .l3, .r3: title
        }
    }

    /// What the PS5's menus use the button for.
    var consoleRole: String? {
        switch self {
        case .cross: L("Confirm")
        case .circle: L("Back")
        default: nil
        }
    }
}

extension DualSenseFeedbackMode {
    var shortTitle: String { usesRawHID ? L("Full") : L("Standard") }
}
