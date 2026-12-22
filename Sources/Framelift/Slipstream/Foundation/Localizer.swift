// SPDX-License-Identifier: AGPL-3.0-only
// The app's languages. Strings are keyed by their English text, so a message without a translation, such as
// one from the remote-play core, still reads as English instead of as a key.
import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case russian = "ru", english = "en"

    static let defaultsKey = "slipstream.language.v1"

    var id: String { rawValue }
    /// In the language itself, so it can be found from either one.
    var title: String { self == .russian ? "Русский" : "English" }
    var locale: Locale { Locale(identifier: rawValue) }

    /// What macOS itself is set to, whatever this app has chosen.
    static var system: AppLanguage {
        let languages = CFPreferencesCopyValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser,
                                               kCFPreferencesAnyHost) as? [String]
        return matching(languages ?? Locale.preferredLanguages)
    }

    private static func matching(_ preferred: [String]) -> AppLanguage { preferred.first?.hasPrefix("ru") == true ? .russian : .english }

    static func stored(in defaults: UserDefaults = .standard, preferred: [String] = Locale.preferredLanguages) -> AppLanguage {
        if let saved = defaults.string(forKey: defaultsKey).flatMap(AppLanguage.init) { return saved }
        return matching(preferred)
    }
}

/// Main-thread owner of the language in use; views observe it so a change shows at once.
@MainActor
final class LanguageStore: ObservableObject {
    static let shared = LanguageStore()
    private let defaults: UserDefaults

    @Published var language: AppLanguage {
        didSet { Localizer.current = language }
    }

    /// The language chosen in the app; nil follows macOS. macOS's own menus take it at the next launch.
    var choice: AppLanguage? {
        get { defaults.string(forKey: AppLanguage.defaultsKey).flatMap(AppLanguage.init) }
        set {
            defaults.set(newValue?.rawValue, forKey: AppLanguage.defaultsKey)
            SystemMenuLanguage.save(newValue, in: defaults)
            language = newValue ?? .system
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        language = AppLanguage.stored(in: defaults)
        Localizer.current = language
    }
}

enum Localizer {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored = AppLanguage.stored()

    static var current: AppLanguage {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    private static let bundles: [AppLanguage: Bundle] = Dictionary(uniqueKeysWithValues: AppLanguage.allCases.compactMap { language in
        AppResourceFolder.url.flatMap { Bundle(url: $0.appendingPathComponent("\(language.rawValue).lproj")) }.map { (language, $0) }
    })

    static func string(_ key: String, language: AppLanguage = current) -> String {
        let text = bundles[language]?.localizedString(forKey: key, value: key, table: nil) ?? key
        return text.range(of: "##").map { String(text[..<$0.lowerBound]) } ?? text
    }

    static func string(_ key: String, language: AppLanguage = current, arguments: [CVarArg]) -> String {
        String(format: string(key, language: language), locale: language.locale, arguments: arguments)
    }
}

/// The text for `key` in the app's language. Use `%@` / `%d` in the key for arguments. Where one English text needs
/// different translations, "##" and the place follow it: "Output##overlay". They are never shown.
func L(_ key: String) -> String { Localizer.string(key) }
func L(_ key: String, _ arguments: CVarArg...) -> String { Localizer.string(key, arguments: arguments) }

/// Numbers as the app's language writes them.
enum SlipFormat {
    static func number(_ value: Double, digits: Int = 0) -> String {
        value.formatted(.number.precision(.fractionLength(digits)).grouping(.never).locale(Localizer.current.locale))
    }

    static func milliseconds(_ value: Double, digits: Int = 0) -> String { L("%@ ms", number(value, digits: digits)) }
    static func fps(_ value: Double, digits: Int = 0) -> String { number(value, digits: digits) + " FPS" }
    static func hertz(_ value: Double) -> String { L("%@ Hz", number(value, digits: abs(value - value.rounded()) < 0.05 ? 0 : 2)) }
    static func megabits(_ kbps: Double) -> String { L("%@ Mbps", number(kbps / 1000, digits: kbps < 10_000 ? 1 : 0)) }
    static func percent(_ fraction: Double, digits: Int = 0) -> String { number(fraction * 100, digits: digits) + "%" }
    static func size(_ width: Int, _ height: Int) -> String { "\(width) × \(height)" }
}
