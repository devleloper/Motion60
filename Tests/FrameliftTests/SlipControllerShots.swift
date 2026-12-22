// SPDX-License-Identifier: AGPL-3.0-only
// The Controller screen and the pairing window with invented controllers, named after the Figma frames.
import SwiftUI
import Testing
@testable import Controllers
@testable import Framelift
@testable import RemotePlay

@Suite(.enabled(if: SlipShots.folder != nil), .serialized)
@MainActor
struct SlipControllerShots {
    private static let compact = CGSize(width: 820, height: 560)
    private static let pad = ControllerStatus(connected: ControllerIdentity(name: "DualSense Wireless Controller", kind: .dualSense),
                                              transport: "Bluetooth", battery: ControllerBattery(level: 0.82, charging: false))

    private func settings(_ vibration: ControllerEffectIntensity = .medium, _ change: (inout InputSettings) -> Void = { _ in }) -> InputSettings {
        var settings = InputSettings()
        settings.vibration = vibration
        settings.triggers = .medium
        change(&settings)
        return settings
    }

    private func screen(_ name: String, _ section: ControllerSection, _ settings: InputSettings, status: ControllerStatus? = pad,
                        hasMotion: Bool? = true, size: CGSize = Slip.Size.window, languages: [AppLanguage] = AppLanguage.allCases) async throws {
        for language in languages {
            try await SlipShots.take((language == .russian ? "RU_" : "EN_") + name, size: size, language: language, wait: 1.2) {
                HStack(spacing: 0) {
                    Sidebar(screen: .constant(.controller), compact: size.width < Slip.Size.compactBelow, display: "Studio Display") {}
                    ControllerContent(summary: ControllerSummary(status), hasMotion: hasMotion, view: HardwareViewControl(),
                                      section: .constant(section), settings: .constant(settings), pairAnother: {})
                }
            }
        }
    }

    @Test func effects() async throws {
        // The setup has a frame named Controller too; this one goes by its Figma id.
        try await screen("Controller__13-4840", .vibration, settings(), languages: [.russian])
        try await screen("Controller__13-4298", .vibration, settings(), languages: [.english])
        try await screen("Trigger", .triggers, settings())
        try await screen("Haptic_low", .vibration, settings(.weak), languages: [.russian])
        try await screen("Haptic_high", .vibration, settings(.strong), languages: [.russian])
        try await screen("Haptic_off", .vibration, settings(.off), languages: [.russian])
        try await screen("Controller_small", .vibration, settings(), size: Self.compact)
        try await screen("Controller_large", .triggers, settings(), size: CGSize(width: 1280, height: 800), languages: [.russian])
    }

    @Test func touchpadAndMapping() async throws {
        try await screen("Touch", .touchpad, settings())
        try await screen("Mapping", .mapping, settings())
        let swapped = settings { $0.mapping.swapCrossAndCircle() }
        try await screen("Map_swap", .mapping, swapped, languages: [.russian])
        try await screen("Map_custom", .mapping, settings { $0.mapping.assign(.create, to: .touchpad) })
        try await screen("Map_paused", .mapping, settings { $0.mapping.swapCrossAndCircle(); $0.mapping.enabled = false }, languages: [.russian])
        for language in AppLanguage.allCases {
            try await SlipShots.take((language == .russian ? "RU_" : "EN_") + "Map_editor", size: CGSize(width: 480, height: 540), language: language) {
                ControllerMappingEditor(mapping: .constant(swapped.mapping)) {}
            }
        }
        try await screen("Touch_small", .touchpad, settings(), size: Self.compact)
    }

    @Test func otherControllers() async throws {
        try await screen("No_controller", .vibration, settings(), status: ControllerStatus(), languages: [.russian])
        try await screen("Last_controller", .vibration, settings(), status: ControllerStatus(lastConnected: Self.pad.connected),
                         size: Self.compact, languages: [.russian])
        try await screen("Other_controller", .triggers, settings(),
                         status: ControllerStatus(connected: ControllerIdentity(name: "Example Pro Gamepad With A Long Name", kind: .other),
                                                  battery: ControllerBattery(level: 0.4, charging: true)),
                         hasMotion: false, languages: [.russian])
    }

    private func pairing(_ name: String, _ phase: PairControllerPhase, step: (index: Int, count: Int)? = nil, size: CGSize = Slip.Size.window,
                         languages: [AppLanguage] = [.russian]) async throws {
        for language in languages {
            try await SlipShots.take((language == .russian ? "RU_" : "EN_") + name, size: size, language: language, wait: 1.2) {
                PairControllerContent(phase: phase, step: step, actions: PairControllerActions())
            }
        }
    }

    @Test func pairing() async throws {
        let one = PairControllerPhase.Device(id: "00-00-00-00-00-01", name: "DualSense Wireless Controller", isPaired: false)
        let two = PairControllerPhase.Device(id: "00-00-00-00-00-02", name: "DualSense Edge Wireless Controller", isPaired: true)
        try await pairing("Pair_pad", .ready, step: (4, 8), languages: AppLanguage.allCases)
        try await pairing("Pair_pad_own", .ready)
        try await pairing("Pair_pad_small", .ready, step: (4, 8), size: Self.compact)
        try await pairing("Pair_pad_search", .searching)
        try await pairing("Pair_pad_found", .found([one, two]))
        LanguageStore.shared.language = .russian
        let reason = SlipMessages.localized("Couldn’t reconnect. The controller may still be connected to the PS5, or its saved Mac pairing may be outdated.")
        try await pairing("Pair_pad_repair", .needsRepair(two, reason: reason))
        try await pairing("Pair_pad_repair_small", .needsRepair(two, reason: reason), size: Self.compact)
        try await pairing("Pair_pad_failed", .failed(SlipMessages.localized("Turn on Bluetooth and try again.")))
        try await pairing("Pair_pad_connected", .connected(name: "DualSense", transport: "Bluetooth", note: nil), step: (4, 8))
        try await SlipShots.take("RU_Pad_devices", size: CGSize(width: 480, height: 300)) {
            ControllerDevicesContent(devices: [PairedDualSense(id: one.id, name: one.name, isConnected: true),
                                               PairedDualSense(id: two.id, name: one.name, isConnected: false)],
                                     disconnect: { _ in }, unpair: { _ in }, done: {})
        }
    }
}
