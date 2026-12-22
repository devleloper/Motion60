// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import SwiftUI
import Testing
@testable import Controllers
@testable import Framelift
@testable import Presentation
@testable import RemotePlay

/// The setup's pages with invented consoles, controllers and screens.
@Suite(.enabled(if: SlipShots.folder != nil), .serialized)
@MainActor
struct SlipSetupShots {
    private static let console = DiscoveredConsole(id: "FIXTURE", address: "192.0.2.10", name: "PS5-621", isPS5: true, standby: false)
    private static let pad = ControllerStatus(connected: ControllerIdentity(name: "DualSense Wireless Controller", kind: .dualSense), transport: "Bluetooth")

    private func chrome(_ step: SetupStep, back: Bool = true) -> SetupChrome {
        var chrome = SetupChrome(progress: step.progress)
        if back { chrome.back = {} } else { chrome.language = SetupLink(title: Localizer.current == .russian ? "English" : "Русский") {} }
        if step != .ready { chrome.leave = SetupLink(title: back ? L("Close") : L("Skip setup")) {} }
        return chrome
    }

    private func take(_ name: String, _ language: AppLanguage = .russian, size: CGSize = Slip.Size.window, @ViewBuilder _ page: () -> some View) async throws {
        let suffix = size == Slip.Size.window ? "" : "_\(Int(size.width))"
        Localizer.current = language
        try await SlipShots.take("\(language == .russian ? "RU" : "EN")_\(name)\(suffix)", size: size, language: language, wait: 0.4, page)
    }

    private func discover(_ consoles: [DiscoveredConsole], searching: Bool = false, typing: Bool = false, back: Bool = false) -> some View {
        DiscoverPage(chrome: chrome(.discover, back: back), consoles: consoles, searching: searching, chosenID: .constant(nil),
                     typesAddress: .constant(typing), address: .constant(""), search: {}, connect: { _ in })
    }
    private func signIn(typing: Bool = false, account: String? = nil, error: String? = nil) -> some View {
        SignInPage(chrome: chrome(.signIn), account: account, typesAccount: .constant(typing), typedAccount: .constant(""), error: error,
                   signIn: {}, toggleTyped: {}, submit: {})
    }
    private func code(_ code: String, failure: SetupFailure? = nil, pairing: Bool = false) -> some View {
        CodePage(chrome: chrome(.code), code: code, failure: failure, isPairing: pairing, canSubmit: code.count == 8 && failure?.keepsCode != false,
                 edit: { _ in code }, submit: {}, startOver: {}, changeAccount: {})
    }
    private func pad(_ status: ControllerStatus?) -> some View { ControllerPage(chrome: chrome(.controller), status: status, pair: {}, next: {}) }
    private static let studio = DisplayInfo(id: 7, name: "Studio Display", refreshHz: 60, isBuiltIn: false)
    private static let builtIn = DisplayInfo(id: 1, name: "Color LCD", refreshHz: 120, isBuiltIn: true)
    private func display(_ displays: [DisplayInfo] = [studio, builtIn], _ selection: UInt32? = 7) -> some View {
        DisplayPage(chrome: chrome(.display), displays: displays, current: 1, selection: .constant(selection), next: {})
    }
    private func ready(_ controller: String?) -> some View {
        var settings = StreamSettings()
        settings.upscaler = .metalFX
        settings.outputResolution = .qhd
        return ReadyPage(chrome: chrome(.ready), consoleName: "PS5-621", controllerName: controller, settings: settings) {}
    }

    @Test(arguments: AppLanguage.allCases) func frames(_ language: AppLanguage) async throws {
        try await take("01_Console", language) { discover([Self.console]) }
        try await take("01_Not_found", language) { discover([], back: true) }
        try await take("02_Sign_in", language) { signIn() }
        try await take("03_Code", language) { code("38499201") }
        try await take("CodeError", language) { code("38499204", failure: .codeRejected) }
        try await take("Controller", language) { pad(Self.pad) }
        try await take("Display", language) { display() }
        try await take("DisplayAlt", language) { display([Self.studio, Self.builtIn], nil) }
        try await take("Optimize", language) { OptimizePage(chrome: chrome(.optimize), run: {}, skip: {}) }
        try await take("Ready", language) { ready("DualSense") }
    }

    @Test func typing() async throws {
        for count in [0, 4, 7] { try await take("Enter_\(count)") { code(String("62148357".prefix(count))) } }
    }

    /// Typing, pasting and deleting through the real text field.
    @Test func codeFieldEditing() async throws {
        let setup = SetupModel(request: PairingRequest(host: "192.0.2.10"), accountID: Data(count: 8).base64EncodedString(),
                               actions: .init(pair: { _, _, _ in throw CancellationError() }, save: { _, _ in }, rememberAccount: { _ in },
                                              paired: { _ in }, finish: { _ in }))
        struct Host: View {
            @ObservedObject var setup: SetupModel
            var body: some View { PairingCodeField(code: setup.code, edit: { setup.editCode($0) }) }
        }
        let window = NSWindow(contentRect: CGRect(x: 40, y: 40, width: 460, height: 90), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(setup: setup))
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(400))
        let editor = try #require(window.firstResponder as? NSTextView)
        func enter(_ text: String) async throws {
            editor.insertText(text, replacementRange: editor.selectedRange())
            try await Task.sleep(for: .milliseconds(150))
        }
        for key in ["1", "2", "a", "3"] { try await enter(key) }
        #expect(setup.code == "123" && editor.string == "123")
        editor.deleteBackward(nil)
        try await Task.sleep(for: .milliseconds(150))
        #expect(setup.code == "12")
        editor.moveToEndOfDocument(nil)
        try await enter("6214 8357")
        #expect(setup.code == "62148357" && editor.string == "62148357")
        try await enter("9")
        #expect(setup.code == "62148357" && editor.string == "62148357")
        editor.selectAll(nil)
        try await enter("4")
        #expect(setup.code == "4")
    }

    @Test func otherStates() async throws {
        let long = DiscoveredConsole(id: "SECOND", address: "192.0.2.11", name: "PlayStation в гостиной на первом этаже", isPS5: true, standby: true)
        try await take("Discover_searching") { discover([], searching: true) }
        try await take("Discover_adding") { discover([Self.console], back: true) }
        try await take("Discover_two") { discover([Self.console, long]) }
        try await take("Discover_long") { discover([long]) }
        try await take("Discover_address") { discover([], typing: true) }
        try await take("Sign_in_typed") { signIn(typing: true, error: L("Enter the 8-byte account ID in Base64 or as a number.")) }
        try await take("Sign_in_known") { signIn(account: L("Account selected")) }
        try await take("Code_pairing") { code("62148357", pairing: true) }
        try await take("Code_account") { code("62148357", failure: .wrongAccount) }
        try await take("Setup_pad_none") { pad(nil) }
        try await take("Code_no_answer") { code("62148357", failure: .noAnswer) }
        try await take("Display_one") { display([Self.builtIn], nil) }
        let wide = DisplayInfo(id: 9, name: "LG UltraGear 34GP950G-B DisplayPort", refreshHz: 144, isBuiltIn: false)
        try await take("Display_three") { display([Self.studio, Self.builtIn, wide]) }
        try await take("Display_four") { display([Self.studio, Self.builtIn, wide, DisplayInfo(id: 10, name: "TV", refreshHz: 60, isBuiltIn: false)], 9) }
        try await take("Ready_no_pad") { ready(nil) }
    }

    @Test(arguments: [Slip.Size.minimum, CGSize(width: 1280, height: 800)]) func sizes(_ size: CGSize) async throws {
        try await take("01_Console", size: size) { discover([Self.console]) }
        try await take("02_Sign_in", size: size) { signIn(typing: true, error: L("Enter the 8-byte account ID in Base64 or as a number.")) }
        try await take("CodeError", size: size) { code("62148358", failure: .wrongAccount) }
        try await take("Display", size: size) { display() }
        try await take("Controller", size: size) { pad(nil) }
        try await take("Ready", size: size) { ready("DualSense") }
    }
}
