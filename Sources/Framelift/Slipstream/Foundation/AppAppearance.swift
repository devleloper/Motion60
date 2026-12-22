// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let defaultsKey = "slipstream.appearance.v1"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: L("System##choice")
        case .light: L("Light##appearance")
        case .dark: L("Dark##appearance")
        }
    }

    /// nil follows macOS.
    var native: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    static func stored(in defaults: UserDefaults = .standard) -> AppAppearance {
        defaults.string(forKey: defaultsKey).flatMap(AppAppearance.init) ?? .system
    }
}

/// Main-thread owner of the appearance in use. Setting it on the app reaches every window, menu and alert.
@MainActor
final class AppearanceStore: ObservableObject {
    static let shared = AppearanceStore()
    private let defaults: UserDefaults

    @Published var choice: AppAppearance {
        didSet {
            guard choice != oldValue else { return }
            defaults.set(choice.rawValue, forKey: AppAppearance.defaultsKey)
            apply()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        choice = AppAppearance.stored(in: defaults)
    }

    func apply() { NSApplication.shared.appearance = choice.native }
}
