// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The menus and dialogs macOS adds itself (Edit, Window, save panels) take their language from this app's
/// `AppleLanguages`, read once at launch.
enum SystemMenuLanguage {
    static let defaultsKey = "AppleLanguages"

    /// The language those menus have in this run. Kept from before the first change.
    static let running: String? = Bundle.main.preferredLocalizations.first

    static func save(_ language: AppLanguage?, in defaults: UserDefaults = .standard) {
        _ = running
        if let language { defaults.set([language.rawValue], forKey: defaultsKey) } else { defaults.removeObject(forKey: defaultsKey) }
    }

    /// True while macOS's own menus still show another language than the app.
    static func needsRelaunch(_ language: AppLanguage, running: String? = running) -> Bool {
        guard let running else { return false }
        return Locale(identifier: running).language.languageCode?.identifier != language.rawValue
    }
}
