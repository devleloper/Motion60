// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import RemotePlay

package struct ControllerIdentity: Codable, Equatable, Sendable {
    package enum Kind: String, Codable, CaseIterable, Sendable {
        case dualSense, dualShock, xbox, other
    }

    package var name: String
    package var kind: Kind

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

package struct ControllerStatus: Equatable {
    package var connected: ControllerIdentity?
    package var lastConnected: ControllerIdentity?
    package var connectionDetail: String? = nil
}
