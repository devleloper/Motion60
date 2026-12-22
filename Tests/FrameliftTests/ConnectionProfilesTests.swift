// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import Framelift
@testable import RemotePlay

struct ConnectionProfilesTests {
    @Test func followsConsoleRouteRatherThanInternetInterface() {
        #expect(ConnectionProfile.detected(route: .directCable(interface: "bridge100")) == .ethernet)
        #expect(ConnectionProfile.detected(route: .ethernet(interface: "en5")) == .ethernet)
        #expect(ConnectionProfile.detected(route: .wifi(band: nil, interface: "en0")) == .wifi)
        #expect(ConnectionProfile.detected(route: .unknown) == .wifi)
        #expect(ConnectionProfile.detected(route: .routed(via: "Ethernet (en5)")) == .wifi)
    }

    @Test func routesKeepTheirLoggedWording() {
        #expect(ConsoleRoute.directCable(interface: "bridge100").description == "direct cable (Internet Sharing, bridge100)")
        #expect(ConsoleRoute.wifi(band: "5 GHz", interface: "en0").description == "Wi-Fi 5 GHz (en0)")
        #expect(ConsoleRoute.wifi(band: nil, interface: "en0").description == "Wi-Fi (en0)")
        #expect(ConsoleRoute.other(kind: "PPP", interface: "ppp0").description == "PPP (ppp0)")
        #expect(ConsoleRoute.other(kind: nil, interface: "en9").description == "en9")
        #expect(ConsoleRoute.routed(via: "Wi-Fi (en0)").description == "routed via Wi-Fi (en0)")
    }

    @Test func editsAreKeptSeparatelyAndPreviousSettingsAreRecoverable() {
        var saved = SavedSettings()
        var old = StreamSettings()
        old.bitrateKbps = 100_000
        saved.remember(old, for: .custom)
        var wifi = saved.settings(for: .wifi, preserving: old)
        #expect(wifi.bitrateKbps == 15_000)
        wifi.bitrateKbps = 20_000
        saved.remember(wifi, for: .wifi)
        #expect(saved.active == .wifi && saved.inUse == wifi)
        #expect(saved.settings(for: .ethernet, preserving: wifi).bitrateKbps == 100_000)
        #expect(saved.settings(for: .wifi, preserving: old).bitrateKbps == 20_000)
        #expect(saved.settings(for: .custom, preserving: wifi).bitrateKbps == 100_000)
        saved.remember(old, for: .automatic)
        #expect(saved.profiles[ConnectionProfile.automatic.rawValue] == nil && saved.active == .wifi)
    }

    @Test func changingNetworkProfilesKeepsTheScreenOptions() {
        var saved = SavedSettings()
        var wired = StreamSettings()
        wired.bitrateKbps = 90_000
        saved.remember(wired, for: .ethernet)
        saved.remember(StreamSettings(), for: .internet)
        var current = StreamSettings()
        current.outputResolution = .uhd
        current.lockSixtyHz = true
        current.displayBuffering = .double
        current.colourMode = .bt1886
        for profile in [ConnectionProfile.ethernet, .internet, .wifi] {
            let next = saved.settings(for: profile, preserving: current)
            #expect(next.outputResolution == .uhd && next.lockSixtyHz && next.displayBuffering == .double)
            #expect(next.colourMode == .bt1886)
        }
        #expect(saved.settings(for: .ethernet, preserving: current).bitrateKbps == 90_000)
    }

    @Test func restoringAConsolesLastSettingsKeepsTheScreenOptions() {
        var saved = SavedSettings()
        var last = StreamSettings()
        last.bitrateKbps = 40_000
        saved.lastUsed["AA"] = last
        var current = StreamSettings()
        current.outputResolution = .qhd
        current.colourMode = .sRGB
        current.showOverlay = true
        let restored = saved.lastSettings(for: "AA", preserving: current)
        #expect(restored?.bitrateKbps == 40_000)
        #expect(restored?.outputResolution == .qhd && restored?.colourMode == .sRGB && restored?.showOverlay == true)
        #expect(saved.lastSettings(for: "BB", preserving: current) == nil)
    }

    @Test func recommendationsPreserveGameAndDisplayChoices() {
        var current = StreamSettings()
        current.streamFPS = 60
        current.fullscreen = false
        current.targetDisplayID = 42
        current.codec = .h264
        let wired = ConnectionProfile.ethernet.defaults(preserving: current)
        #expect(wired.streamFPS == 60 && !wired.fullscreen && wired.targetDisplayID == 42)
        #expect(wired.codec == .hevc)
    }

    @Test func legacyHDRProfileUsesHEVCWithoutLosingSavedChoices() {
        let suite = testDefaultsSuite()
        let defaults = UserDefaults(suiteName: suite)!
        defer { removeTestDefaults(suite) }
        let json = #"{"wifi":{"width":1280,"height":720,"streamFPS":30,"bitrateKbps":22000,"codec":2,"targetDisplayID":42,"fullscreen":false,"sharpness":0.8},"ethernet":{"bitrateKbps":85000,"codec":1}}"#
        defaults.set(Data(json.utf8), forKey: DefaultsKey.connectionProfiles)
        let saved = SettingsStore(defaults: defaults).load()
        let wifi = saved.settings(for: .wifi, preserving: StreamSettings())
        #expect(wifi.codec == .hevc && StreamPreset(settings: wifi) == .p720fps30)
        #expect(wifi.bitrateKbps == 22_000 && wifi.targetDisplayID == 42)
        #expect(!wifi.fullscreen && wifi.sharpness == 0.8)
        #expect(saved.settings(for: .ethernet, preserving: wifi).bitrateKbps == 85_000)
    }

    @Test func changingNetworkProfilesDoesNotChangeOverlayVisibility() {
        var saved = SavedSettings()
        var settings = StreamSettings()
        settings.showOverlay = true
        saved.remember(settings, for: .ethernet)
        var current = StreamSettings()
        #expect(!saved.settings(for: .ethernet, preserving: current).showOverlay)
        settings.showOverlay = false
        saved.remember(settings, for: .wifi)
        current.showOverlay = true
        #expect(saved.settings(for: .wifi, preserving: current).showOverlay)
    }

    @MainActor @Test func settingsNameTheConsoleRoute() {
        #expect(AppModel.connectionName(route: .directCable(interface: "bridge100")) == "Direct Ethernet connection")
        #expect(AppModel.connectionName(route: .ethernet(interface: "en5")) == "Ethernet")
        #expect(AppModel.connectionName(route: .wifi(band: "5 GHz", interface: "en0")) == "Wi-Fi · 5 GHz")
        #expect(AppModel.connectionName(route: .wifi(band: nil, interface: "en0")) == "Wi-Fi")
        #expect(AppModel.connectionName(route: .routed(via: "Wi-Fi (en0)")) == "Unknown")
    }
}
