// SPDX-License-Identifier: AGPL-3.0-only
// Settings with invented fixtures, named like the Figma frames. See SlipShots.swift.
import SwiftUI
import Testing
@testable import Controllers
@testable import Framelift
@testable import RemotePlay

@Suite(.enabled(if: SlipShots.folder != nil), .serialized)
@MainActor
struct SlipSettingsShots {
    private func shot(_ name: String, _ section: SettingsSection, size: CGSize = Slip.Size.window, language: AppLanguage = .russian,
                      _ pane: @escaping () -> some View) async throws {
        try await SlipShots.take(name, size: size, language: language) {
            HStack(spacing: 0) {
                Sidebar(screen: .constant(.settings), compact: size.width < Slip.Size.compactBelow, display: "Studio Display") {}
                SettingsLayout(section: .constant(section)) { pane() }
            }
        }
    }

    private func page(_ name: String, _ page: AboutPage, size: CGSize = Slip.Size.window, language: AppLanguage = .russian) async throws {
        try await SlipShots.take(name, size: size, language: language) {
            HStack(spacing: 0) {
                Sidebar(screen: .constant(.settings), compact: size.width < Slip.Size.compactBelow, display: "Studio Display") {}
                AboutPageContent(page: page, version: version, licenses: {}) {}
            }
        }
    }

    private let version = AppVersion(info: ["CFBundleShortVersionString": "1.0", "CFBundleVersion": "100"])

    private var picture: StreamSettings {
        var settings = GraphicsProfile.auto.applied(to: StreamSettings())
        settings.outputResolution = .qhd
        settings.bitrateKbps = 15_000
        StreamPreset.p1080fps30.apply(to: &settings)
        return settings
    }

    private func general(_ language: AppLanguage) -> some View {
        GeneralPaneContent(opensAtLogin: .constant(false), remembersConsole: .constant(true), reduceMotion: .constant(false), language: .constant(language), appearance: .constant(.dark))
    }

    private func streaming() -> some View {
        StreamingPaneContent(settings: .constant(picture), recordVideo: .constant(false))
    }

    private func display(_ target: UInt32? = 1, more: Bool = false) -> some View {
        var settings = picture
        settings.targetDisplayID = target
        return DisplayPaneContent(settings: .constant(settings), displays: [
            .init(id: 1, name: "Studio Display", mode: "5K · " + SlipFormat.hertz(60), selected: target == 1),
            .init(id: 2, name: "Living Room Television With A Very Long Name", mode: "4K · " + SlipFormat.hertz(60), selected: target == 2),
            .init(id: nil, name: L("This window's display"), mode: "", selected: target == nil),
        ])
    }

    private func network(kbps: UInt32 = ConnectionProfile.wifi.recommendedBitrate) -> some View {
        var settings = picture
        settings.bitrateKbps = kbps
        return NetworkPaneContent(connection: SettingsLabels.connection("Wi-Fi · 5 GHz"), settings: .constant(settings), profile: .constant(.automatic), activeProfile: .wifi) {
            SettingsReconnectButton(enabled: true)
        }
    }

    private func audio(volume: Double? = 0.72, output: String? = nil, offset: Double = 0) -> some View {
        AudioPaneContent(output: output, input: output.map { _ in "MacBook Pro" }, volume: volume.map { .constant($0) }, microphoneMuted: .constant(true),
                         streaming: true, offset: .constant(offset))
    }

    @Test(arguments: [AppLanguage.russian, .english])
    func frames(_ language: AppLanguage) async throws {
        let prefix = language == .russian ? "RU_" : "EN_"
        try await shot(prefix + "Settings", .general, language: language) { general(language) }
        try await shot(prefix + "S1", .streaming, language: language) { streaming() }
        try await shot(prefix + "S3", .display, language: language) { display() }
        try await shot(prefix + "S4", .network, language: language) { network() }
        try await shot(prefix + "S6", .audio, language: language) { audio(output: language == .russian ? "Динамики Mac" : "Mac speakers") }
        try await shot(prefix + "S8", .diagnostics, language: language) { DiagnosticsPaneContent(showsOverlay: .constant(false), debugLogs: .constant(false)) }
        try await shot(prefix + "S9", .about, language: language) { AboutPaneContent(version: version) { _ in } }
        try await page(prefix + "Update", .update, language: language)
        try await page(prefix + "Credits", .credits, language: language)
        try await page(prefix + "HelpPage", .help, language: language)
    }

    /// Every pane in full with its other settings open, taller than the usual window, and the unusual states.
    @Test func wholePanes() async throws {
        let tall = CGSize(width: 1040, height: 900)
        try await shot("RU_Tall_general", .general, size: tall) {
            GeneralPaneContent(loginItem: .needsApproval, loginError: "Sample error", opensAtLogin: .constant(true), remembersConsole: .constant(true),
                               reduceMotion: .constant(true), language: .constant(.russian), appearance: .constant(.system), menusNeedRelaunch: true)
        }
        try await shot("RU_Tall_streaming", .streaming, size: tall) { streaming() }
        try await shot("RU_Tall_display", .display, size: tall) { display(2) }
        try await shot("RU_Tall_network", .network, size: tall) { network(kbps: 100_000) }
        try await shot("RU_Tall_audio", .audio, size: tall) { audio(volume: nil, offset: -250) }
        try await shot("RU_Tall_diagnostics", .diagnostics, size: tall) {
            DiagnosticsPaneContent(showsOverlay: .constant(true), debugLogs: .constant(true), streaming: true, canDelete: true, deleteError: "Sample error")
        }
        try await page("RU_Tall_credits", .credits, size: CGSize(width: 1040, height: 1200))
        try await page("RU_Tall_help", .help, size: CGSize(width: 1040, height: 1400))
    }

    @Test func otherSizes() async throws {
        let small = Slip.Size.minimum, large = CGSize(width: 1280, height: 800)
        try await shot("RU_820_Settings", .general, size: small) { general(.russian) }
        try await shot("RU_820_S3", .display, size: small) { display(2) }
        try await shot("RU_820_S4", .network, size: small) { network(kbps: 100_000) }
        try await shot("RU_820_S6", .audio, size: small) { audio(volume: 1, output: "Living Room Television With A Very Long Name") }
        try await shot("RU_820_S9", .about, size: small) { AboutPaneContent(version: version) { _ in } }
        try await page("RU_820_Update", .update, size: small)
        try await page("RU_820_Credits", .credits, size: small)
        try await shot("RU_1280_S6", .audio, size: large) { audio(output: "Studio Display") }
        try await page("RU_1280_Update", .update, size: large)
    }

    @Test func profile() async throws {
        func take(_ name: String, _ facts: ProfileFacts, size: CGSize = Slip.Size.window, language: AppLanguage = .russian) async throws {
            try await SlipShots.take(name, size: size, language: language) {
                HStack(spacing: 0) {
                    Sidebar(screen: .constant(.profile), compact: size.width < Slip.Size.compactBelow, display: "Studio Display") {}
                    ProfileContent(facts: facts)
                }
            }
        }
        let consoles = [InternetFacts.Device(id: "a", name: "PS5-621", enabled: true), .init(id: "b", name: "PS5-482", enabled: false)]
        try await take("RU_Profile", .init(signedIn: true, name: "Sample_Player", consoles: consoles))
        try await take("EN_Profile", .init(signedIn: true, name: "Sample_Player", consoles: consoles), language: .english)
        try await take("RU_Profile_out_820", .init(error: "Sample error", canRestore: true), size: Slip.Size.minimum)
        try await take("RU_Profile_long_820", .init(signedIn: true, name: "A_Very_Long_Player_Name", consoles: [], loading: true), size: Slip.Size.minimum)
    }
}
