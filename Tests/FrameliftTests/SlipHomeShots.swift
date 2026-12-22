// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Controllers
import SwiftUI
import Testing
@testable import Framelift

/// Home and the list of consoles from invented fixtures, named like the design's frames; see SlipShots.
@Suite(.enabled(if: SlipShots.folder != nil), .serialized)
@MainActor
struct SlipHomeShots {
    private static let pad = HomeController(name: "DualSense", battery: .init(level: 0.82, charging: false))
    private static let auto = (GraphicsProfile.auto, "1440p", "60 FPS")

    private func facts(_ state: HomeState, picture: (GraphicsProfile, String, String) = auto, console: String? = "PS5-621",
                       controller: HomeController? = pad, network: HomeNetwork? = .wifi(band: "5 GHz"), message: String? = nil) -> HomeFacts {
        .init(state: state, consoleName: console, controller: controller,
              picture: .init(profile: picture.0.title, output: picture.1, fps: picture.2), network: network, recordingMessage: message)
    }

    private func home(_ name: String, size: CGSize = Slip.Size.window, languages: [AppLanguage] = [.russian, .english],
                      panel: (() -> AnyView)? = nil, _ facts: () -> HomeFacts) async throws {
        for language in languages {
            LanguageStore.shared.language = language
            let facts = facts()
            try await SlipShots.take("\(language == .russian ? "RU" : "EN")_\(name)", size: size, language: language, wait: 1.6) {
                HStack(spacing: 0) {
                    Sidebar(screen: .constant(.home), compact: size.width < Slip.Size.compactBelow, display: "Studio Display") {}
                    HomeContent(facts: facts, isCovered: panel != nil).overlay {
                        if let panel { ConsolesPopover(close: {}) { height in ConsolesPanelFrame(maxHeight: height) { panel() } } }
                    }
                }
            }
        }
    }

    private static let failure = UserAlert(title: "Connection failed", message: "The PS5 is unreachable. (error 9)")
    private static let longFailure = UserAlert(
        title: "Couldn't wake Living Room PS5",
        message: "The PS5 didn't answer at 192.0.2.10. Check that it's in rest mode with \"Stay connected to the internet\" and \"Enable turning on PS5 from network\" on.")

    @Test func profiles() async throws {
        try await home("Home") { facts(.ready) }
        try await home("Reduce") { facts(.ready) }
        try await home("HQ") { facts(.ready, picture: (.quality, "4K", "60 FPS")) }
        try await home("HomeSmooth") { facts(.ready, picture: (.smooth, "1080p", "60 FPS")) }
        try await home("HomeLatency") { facts(.ready, picture: (.lowLatency, "1080p", "30 FPS")) }
        try await home("HomeCustom") { facts(.ready, picture: (.custom, "1440p", "60 FPS")) }
    }

    @Test func states() async throws {
        try await home("Connecting") { facts(.connecting("Connecting to PS5-621…")) }
        try await home("Live") { facts(.connecting("Waiting for video…")) }
        try await home("Wake") { facts(.rest) }
        try await home("Selected_PS5_482") { facts(.rest, console: "PS5-482") }
        try await home("Offline") { facts(.offline) }
        try await home("Resume") { facts(.playing) }
    }

    /// States the design has no frame for.
    @Test func otherStates() async throws {
        try await home("x_Waking") { facts(.preparing("Waiting for PS5-621 to power on… (4 s)")) }
        try await home("x_Failed") { facts(.failed(Self.failure)) }
        try await home("x_Empty") { facts(.empty, console: nil, controller: nil, network: nil) }
        try await home("x_Searching", languages: [.russian]) { facts(.searching, network: .wifi(band: nil)) }
        try await home("x_Reconnecting", languages: [.russian]) { facts(.reconnecting("Connection lost. Retrying in 3 s (2/5)…")) }
        try await home("x_Stopping", languages: [.russian]) { facts(.stopping) }
        try await home("x_Recording") { facts(.ready, network: .ethernet, message: "Saved 2026-01-02T03-04-05Z-ABC123.mp4") }
    }

    @Test func otherSizes() async throws {
        let small = Slip.Size.minimum, large = CGSize(width: 1280, height: 800)
        try await home("Size_820", size: small) { facts(.ready) }
        try await home("Size_1280", size: large) { facts(.ready) }
        try await home("Size_1440", size: CGSize(width: 1440, height: 860), languages: [.russian]) { facts(.ready) }
        try await home("Size_820_Failed", size: small) {
            facts(.failed(Self.longFailure), console: "Living Room PlayStation 5 with a Very Long Name", network: .ethernet,
                  message: "Saved 2026-01-02T03-04-05Z-ABC123.mp4")
        }
        try await home("Size_820_Extremes", size: small) {
            facts(.playing, picture: (.lowLatency, L("Screen size"), "60 FPS"),
                  controller: .init(name: "DualSense Edge Wireless Controller of a Guest", battery: .init(level: 0.05, charging: false)))
        }
        try await home("Size_820_Consoles", size: small, panel: { AnyView(ConsolesList(facts: .init(paired: Self.many, found: Self.found))) }) { facts(.ready) }
        try await home("Size_1040_Consoles", panel: { AnyView(ConsolesList(facts: .init(paired: Self.paired(selected: "A")))) }) { facts(.ready) }
    }

    private static func paired(selected: String) -> [ConsolesFacts.Paired] {
        [.init(id: "A", name: "PS5-621", address: "192.0.2.10", status: .on, selected: selected == "A", hasLastSettings: true),
         .init(id: "B", name: "PS5-482", address: "192.0.2.11", status: .rest, selected: selected == "B")]
    }
    private static let found = [ConsolesFacts.Found(address: "192.0.2.20", name: "PS5-104", standby: false)]
    private static let many = paired(selected: "A") + (1...5).map {
        .init(id: "\($0)", name: "Living Room PlayStation 5 with a Very Long Name \($0)", address: "192.0.2.1", status: .notFound)
    }

    private func panel(_ name: String, height: CGFloat = 284, languages: [AppLanguage] = [.russian, .english], @ViewBuilder _ view: () -> some View) async throws {
        for language in languages {
            LanguageStore.shared.language = language
            try await SlipShots.take("\(language == .russian ? "RU" : "EN")_\(name)", size: CGSize(width: 500, height: height), language: language) {
                ConsolesPanelFrame { view() }
            }
        }
    }

    @Test func consoles() async throws {
        for (id, name) in [("A", "PS5_621"), ("B", "PS5_482")] {
            let paired = Self.paired(selected: id)
            try await panel("All_consoles_\(name)") { ConsolesList(facts: .init(paired: paired)) }
            try await panel("Refreshing_\(name)") { ConsolesSearching {} }
            let console = try #require(paired.first { $0.id == id })
            // The design has each of these twice, numbered by language.
            for (language, copies) in [(AppLanguage.russian, [0, 1]), (.english, [2, 3])] {
                for copy in copies { try await panel("Actions_\(name)_\(copy)", height: 235, languages: [language]) { ConsoleActionsPage(console: console) } }
            }
        }
    }

    @Test func otherConsolePages() async throws {
        try await panel("y_Consoles_empty") { ConsolesList(facts: .init()) }
        try await panel("y_Consoles_found", height: 354) { ConsolesList(facts: .init(paired: Array(Self.paired(selected: "A").prefix(1)), found: Self.found)) }
        try await panel("y_Consoles_forget", height: 235) { ConsoleForgetPage(console: Self.paired(selected: "A")[0]) }
        try await panel("y_Consoles_internet", height: 460) {
            ConsolesInternetPage(facts: .init(console: "PS5-621", signedIn: true, onlineID: "example-player", devices: [
                .init(id: "a", name: "PS5-621", enabled: true), .init(id: "b", name: "Living Room", enabled: false),
            ]), selection: .constant("a"))
        }
        try await panel("y_Consoles_sign_in", height: 460) { ConsolesInternetPage(facts: .init(console: "PS5-621"), selection: .constant(nil)) }
        try await panel("y_Consoles_cable", height: 460) { ConsolesCablePage(back: {}, close: {}) }
    }

    /// Escape closes the list of consoles, and Return plays the console its page shows.
    @Test func panelKeyboard() async throws {
        var log: [String] = []
        let actions = ConsolesActions(close: { log.append("close") }, connect: { log.append("connect \($0)") })
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: Slip.Size.minimum), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ConsolesPopover(close: {}) { height in
            ConsolesPanelFrame(maxHeight: height) { ConsoleActionsPage(console: Self.paired(selected: "A")[1], actions: actions) }
        })
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .seconds(0.3))
        for (characters, code) in [("\r", UInt16(36)), ("\u{1b}", 53)] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                      context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            _ = window.performKeyEquivalent(with: event)
            try await Task.sleep(for: .seconds(0.1))
        }
        #expect(log == ["connect B", "close"])
    }

    /// Return and Escape through a real window; the counts are the actions the app would have run.
    @Test func keyboard() async throws {
        final class Log { var primary: [HomeState.Action] = [], secondary: [HomeState.SecondaryAction] = [] }
        func press(_ characters: String, _ code: UInt16, in state: HomeState, isCovered: Bool = false) async throws -> Log {
            let log = Log()
            let actions = HomeActions(primary: { log.primary.append($0) }, secondary: { log.secondary.append($0) })
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: Slip.Size.minimum), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: HomeContent(facts: .init(
                state: state, consoleName: "PS5-621", controller: nil,
                picture: .init(profile: "Auto", output: "1440p", fps: "60 FPS")), actions: actions, isCovered: isCovered))
            window.orderFrontRegardless()
            defer { window.close() }
            try await Task.sleep(for: .seconds(0.3))
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                      context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            _ = window.performKeyEquivalent(with: event)
            try await Task.sleep(for: .seconds(0.1))
            return log
        }
        let failed = HomeState.failed(Self.failure)
        #expect(try await press("\r", 36, in: .ready).primary == [.play])
        #expect(try await press("\r", 36, in: .playing).primary == [.returnToGame])
        #expect(try await press("\r", 36, in: failed).primary == [.retry])
        #expect(try await press("\r", 36, in: .connecting("x")).primary == [])
        #expect(try await press("\u{1b}", 53, in: .connecting("x")).secondary == [.cancel])
        #expect(try await press("\u{1b}", 53, in: failed).secondary == [.dismissFailure])
        #expect(try await press("\u{1b}", 53, in: .playing).secondary == [])
        // The list of consoles is open over the page.
        #expect(try await press("\r", 36, in: .ready, isCovered: true).primary == [])
        #expect(try await press("\u{1b}", 53, in: failed, isCovered: true).secondary == [])
    }
}
