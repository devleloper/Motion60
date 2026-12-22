// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Foundation
import RemotePlay
import SwiftUI
import Testing
@testable import Framelift

@Suite struct SlipResourceTests {
    @Test(arguments: SlipIcon.allCases) func everyIconIsPackaged(icon: SlipIcon) throws {
        let url = try #require(SlipAssets.url(icon.path))
        let image = try #require(NSImage(contentsOf: url))
        // A drawing that falls outside its box would leave an empty template.
        var box = CGRect(x: 0, y: 0, width: 48, height: 48)
        let drawn = NSBitmapImageRep(cgImage: try #require(image.cgImage(forProposedRect: &box, context: nil, hints: nil)))
        let inked = (0..<drawn.pixelsHigh).contains { y in (0..<drawn.pixelsWide).contains { (drawn.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.9 } }
        #expect(inked)
    }

    @Test func everyPackagedIconHasACase() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: try #require(SlipAssets.url("Icons")).path)
        #expect(Set(files) == Set(SlipIcon.allCases.map { "\($0.rawValue).svg" }))
    }

    @Test(arguments: ["Images/pad.jpg", "Images/phase.jpg", "Images/coast.jpg", "Models/Console.jpg", "Models/Console.usdz", "Models/Gamepad.usdz"])
    func artworkIsPackaged(path: String) { #expect(SlipAssets.url(path) != nil) }

    @Test func aMissingFileIsNilAndNotACrash() { #expect(SlipAssets.url("Images/none.jpg") == nil) }
}

@Suite struct LocalizerTests {
    private func table(_ language: AppLanguage) throws -> [String: String] {
        let url = try #require(AppResourceFolder.url?.appendingPathComponent("\(language.rawValue).lproj/Localizable.strings"))
        return try #require(NSDictionary(contentsOf: url) as? [String: String])
    }

    private func placeholders(_ text: String) -> Int { text.components(separatedBy: "%@").count - 1 }

    @Test func bothLanguagesHaveTheSameKeysAndPlaceholders() throws {
        let russian = try table(.russian), english = try table(.english)
        #expect(Set(russian.keys) == Set(english.keys))
        for (key, value) in russian {
            #expect(placeholders(key) == placeholders(value), "\(key)")
            #expect(!value.isEmpty, "\(key)")
        }
    }

    @Test(arguments: SlipMessages.templates) func messageTemplatesAreTranslated(template: String) throws {
        #expect(try table(.russian)[template] != nil)
    }

    @Test func filledMessagesAreTranslatedWithTheirParts() {
        #expect(SlipMessages.localized("Waking PS5…", language: .russian) == "Включаем PS5…")
        #expect(SlipMessages.localized("Connection lost. Retrying in 3 s (1/3)…", language: .russian) == "Соединение потеряно. Повтор через 3 с (1/3)…")
        // The part in front of the code is a message of its own.
        #expect(SlipMessages.localized("Network error. (error 12)", language: .russian) == "Ошибка сети. (ошибка 12)")
        #expect(SlipMessages.localized("Waking PS5…", language: .english) == "Waking PS5…")
    }

    @Test func anUnknownMessageStaysAsItCame() {
        #expect(SlipMessages.localized("Something new from the core", language: .russian) == "Something new from the core")
    }

    @Test func aPercentSignInANameIsNotAFormat() {
        #expect(SlipMessages.localized("Waking 100%@d…", language: .russian) == "Включаем 100%@d…")
    }

    @Test func theSystemLanguageIsTheDefaultUntilOneIsChosen() throws {
        let name = "slip-language-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AppLanguage.stored(in: defaults, preferred: ["ru-RU", "en-US"]) == .russian)
        #expect(AppLanguage.stored(in: defaults, preferred: ["de-DE"]) == .english)
        defaults.set("en", forKey: AppLanguage.defaultsKey)
        #expect(AppLanguage.stored(in: defaults, preferred: ["ru-RU"]) == .english)
    }

    /// The toolbar gives the window its corners and must not take the clicks meant for the page under it.
    @MainActor @Test func theToolbarLeavesClicksToThePage() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1040, height: 680),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        SlipWindowChrome.apply(to: window)
        let host = NSHostingView(rootView: Button("x") {}.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle()).ignoresSafeArea())
        window.contentView = host
        window.layoutIfNeeded()
        let frame = try #require(host.superview)
        for y in [648.0, 664.0] {
            let hit = try #require(frame.hitTest(CGPoint(x: 300, y: y)))
            #expect(hit.isDescendant(of: host), "\(type(of: hit)) takes the click at \(y)")
        }
    }
}
