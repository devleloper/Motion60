// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// "Remember last console": which paired console Home opens with. Off, it opens with the first one in the list.
enum RememberedConsole {
    static let enabledKey = "slipstream.rememberConsole.v1"
    static let idKey = "slipstream.selectedConsole.v1"

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    static func load(in defaults: UserDefaults = .standard) -> String? {
        isEnabled(in: defaults) ? defaults.string(forKey: idKey) : nil
    }

    static func save(_ id: String, in defaults: UserDefaults = .standard) {
        guard isEnabled(in: defaults) else { return }
        defaults.set(id, forKey: idKey)
    }

    /// Off forgets the saved console; on saves the one chosen now.
    static func setEnabled(_ enabled: Bool, current: String?, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: enabledKey)
        if enabled, let current { defaults.set(current, forKey: idKey) } else { defaults.removeObject(forKey: idKey) }
    }
}
