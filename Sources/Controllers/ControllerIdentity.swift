// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import GameController
import RemotePlay

package struct ControllerIdentity: Codable, Equatable, Sendable {
    package enum Kind: String, Codable, CaseIterable, Sendable {
        case dualSense, dualShock, xbox, other
    }

    package var name: String
    package var kind: Kind

    package init(name: String, kind: Kind) {
        self.name = name
        self.kind = kind
    }

    static func stored(in defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: DefaultsKey.lastController) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: DefaultsKey.lastController)
    }

    func save(in defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: DefaultsKey.lastController)
    }
}

package struct ControllerBattery: Equatable, Sendable {
    /// 0...1
    package var level: Double
    package var charging: Bool

    package init(level: Double, charging: Bool) {
        self.level = level
        self.charging = charging
    }

    /// Nil when the pad doesn't report a charge.
    init?(_ battery: GCDeviceBattery?) {
        guard let battery, battery.batteryState != .unknown else { return nil }
        self.init(level: min(1, max(0, Double(battery.batteryLevel))), charging: battery.batteryState != .discharging)
    }
}

package struct ControllerStatus: Equatable {
    package var connected: ControllerIdentity?
    package var lastConnected: ControllerIdentity?
    package var connectionDetail: String? = nil
    /// "USB" or "Bluetooth" when the pad's HID device could be read.
    package var transport: String? = nil
    package var battery: ControllerBattery? = nil

    package init(connected: ControllerIdentity? = nil, lastConnected: ControllerIdentity? = nil, connectionDetail: String? = nil,
                 transport: String? = nil, battery: ControllerBattery? = nil) {
        self.connected = connected
        self.lastConnected = lastConnected
        self.connectionDetail = connectionDetail
        self.transport = transport
        self.battery = battery
    }
}
