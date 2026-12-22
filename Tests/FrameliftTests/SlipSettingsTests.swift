// SPDX-License-Identifier: AGPL-3.0-only
import AudioToolbox
import CoreAudio
import CoreGraphics
import Foundation
import ServiceManagement
import SwiftUI
import Testing
@testable import Framelift
@testable import Presentation
@testable import RemotePlay

struct SlipSettingsTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let suite = testDefaultsSuite()
        defer { removeTestDefaults(suite) }
        try body(UserDefaults(suiteName: suite)!)
    }

    @Test func languageFollowsTheMacUntilOneIsChosen() {
        withDefaults { defaults in
            #expect(AppLanguage.stored(in: defaults, preferred: ["ru-RU", "en"]) == .russian)
            #expect(AppLanguage.stored(in: defaults, preferred: ["de-DE", "ru"]) == .english)
            defaults.set("en", forKey: AppLanguage.defaultsKey)
            #expect(AppLanguage.stored(in: defaults, preferred: ["ru-RU"]) == .english)
            defaults.set("xx", forKey: AppLanguage.defaultsKey)
            #expect(AppLanguage.stored(in: defaults, preferred: ["ru-RU"]) == .russian)
        }
    }

    @Test func systemMenusGetTheChosenLanguage() {
        withDefaults { defaults in
            SystemMenuLanguage.save(.english, in: defaults)
            #expect(defaults.stringArray(forKey: "AppleLanguages") == ["en"])
            SystemMenuLanguage.save(.russian, in: defaults)
            #expect(defaults.stringArray(forKey: "AppleLanguages") == ["ru"])
            SystemMenuLanguage.save(nil, in: defaults)
            #expect(defaults.stringArray(forKey: "AppleLanguages") != ["ru"] || AppLanguage.system == .russian)
        }
        #expect(SystemMenuLanguage.needsRelaunch(.english, running: "ru"))
        #expect(!SystemMenuLanguage.needsRelaunch(.english, running: "en-GB"))
        #expect(!SystemMenuLanguage.needsRelaunch(.russian, running: nil))
    }

    @Test @MainActor func languageFollowsTheChoiceOrMacOS() {
        withDefaults { defaults in
            let before = Localizer.current
            defer { Localizer.current = before }
            let store = LanguageStore(defaults: defaults)
            #expect(store.choice == nil)
            for language in AppLanguage.allCases {
                store.choice = language
                #expect(store.language == language && Localizer.current == language)
                #expect(AppLanguage.stored(in: defaults, preferred: []) == language)
            }
            store.choice = nil
            #expect(store.language == .system && defaults.string(forKey: AppLanguage.defaultsKey) == nil)
        }
    }

    @Test func appearanceIsRemembered() {
        withDefaults { defaults in
            #expect(AppAppearance.stored(in: defaults) == .system)
            #expect(AppAppearance.system.native == nil)
            defaults.set("light", forKey: AppAppearance.defaultsKey)
            #expect(AppAppearance.stored(in: defaults) == .light)
            defaults.set("other", forKey: AppAppearance.defaultsKey)
            #expect(AppAppearance.stored(in: defaults) == .system)
        }
    }

    /// Text has to stay readable on every surface it is drawn on, in both appearances.
    @Test func textContrast() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            func luminance(_ color: Color) -> Double {
                var result = 0.0
                appearance.performAsCurrentDrawingAppearance {
                    let c = NSColor(color).usingColorSpace(.sRGB) ?? .black
                    func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
                    result = 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
                }
                return result
            }
            let P = Slip.Palette.self
            for surface in [P.ink, P.base, P.shade, P.raised] {
                for text in [P.white, P.sub, P.muted, P.ice, P.green, P.gold, P.red] {
                    let a = luminance(text), b = luminance(surface)
                    #expect((max(a, b) + 0.05) / (min(a, b) + 0.05) >= 4.5, "\(name.rawValue) \(text) on \(surface)")
                }
            }
        }
    }

    @Test func rememberedConsoleCanBeSwitchedOff() {
        withDefaults { defaults in
            RememberedConsole.save("console-b", in: defaults)
            #expect(RememberedConsole.load(in: defaults) == "console-b")
            RememberedConsole.setEnabled(false, current: "console-b", in: defaults)
            #expect(RememberedConsole.load(in: defaults) == nil)
            RememberedConsole.save("console-b", in: defaults)
            #expect(defaults.string(forKey: RememberedConsole.idKey) == nil)
            RememberedConsole.setEnabled(true, current: "console-a", in: defaults)
            #expect(RememberedConsole.load(in: defaults) == "console-a")
        }
    }

    @Test func automaticBitrateIsTheRecommendedOne() {
        #expect(SettingsBitrate.isAutomatic(kbps: 15_000, recommended: 15_000, manual: false))
        #expect(!SettingsBitrate.isAutomatic(kbps: 15_000, recommended: 15_000, manual: true))
        #expect(!SettingsBitrate.isAutomatic(kbps: 20_000, recommended: 15_000, manual: false))
        #expect(SettingsBitrate.kbps(megabits: 1) == 2_000)
        #expect(SettingsBitrate.kbps(megabits: 500) == 100_000)
        #expect(SettingsBitrate.kbps(megabits: 42) == 42_000)
    }

    @Test func streamModeIsChangedInHalves() {
        var settings = StreamSettings()
        for (height, fps) in [(1080, 30), (1080, 60), (720, 60), (720, 30)] {
            var mode = StreamMode(settings)
            mode.height = height
            mode.fps = fps
            mode.preset.apply(to: &settings)
            #expect(StreamMode(settings) == mode)
            #expect(Int(settings.height) == height && Int(settings.streamFPS) == fps)
        }
    }

    @Test func placeMarksOfAKeyAreNeverShown() {
        #expect(Localizer.string("Unlisted##somewhere", language: .english) == "Unlisted")
        #expect(!Localizer.string("Connection##settings", language: .russian).contains("#"))
    }

    @Test func displayListMarksOneScreenAndKeepsAMissingOne() {
        let displays = [DisplayInfo(id: 1, name: "Desk", refreshHz: 60, isBuiltIn: false), DisplayInfo(id: 2, name: "Laptop", refreshHz: 120, isBuiltIn: true)]
        func choices(_ target: UInt32?) -> [SettingsDisplay] { SettingsDisplay.choices(displays, target: target) { _ in CGSize(width: 3840, height: 2160) } }
        for target in [nil, 1, 2, 9] as [UInt32?] {
            #expect(choices(target).filter(\.selected).map(\.id) == [target])
        }
        #expect(choices(1).map(\.id) == [1, 2, nil])
        #expect(choices(9).map(\.id) == [1, 2, 9, nil])
    }

    @Test func displayModeNames() {
        #expect(SettingsDisplay.mode(CGSize(width: 3840, height: 2160), hz: 0) == "4K")
        #expect(SettingsDisplay.mode(CGSize(width: 2560, height: 1440), hz: 0) == "1440p")
        #expect(SettingsDisplay.mode(CGSize(width: 3024, height: 1964), hz: 0) == "3024 × 1964")
        #expect(SettingsDisplay.mode(nil, hz: 0).isEmpty)
    }

    @Test func versionComesFromTheBundle() {
        let version = AppVersion(info: ["CFBundleShortVersionString": "2.3.4", "CFBundleVersion": "56"])
        #expect(version.text.contains("2.3.4") && version.text.hasSuffix("56"))
        #expect(AppVersion(info: [:]).version == nil)
    }
}

@MainActor
struct DefaultAudioDevicesTests {
    /// Only reads the Mac's devices.
    @Test func followsTheMacsOutput() {
        let devices = DefaultAudioDevices()
        devices.start()
        #expect(devices.output == SystemReport.defaultAudioOutputName())
        #expect(devices.volume.map { (0...1).contains($0) } ?? true)
        devices.stop()
    }

    /// On a property that belongs to this process only.
    @Test func aReleasedListenerIsNeverCalledAgain() async throws {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertySleepingIsAllowed, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        func read() -> UInt32 {
            var address = address, value = UInt32(1), size = UInt32(MemoryLayout<UInt32>.size)
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, &value)
            return value
        }
        func write(_ value: UInt32) async throws {
            var address = address, value = value
            #expect(AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr)
            try await Task.sleep(for: .milliseconds(150))
        }
        final class Count { var first = 0, second = 0 }
        let count = Count(), original = read(), other: UInt32 = original == 0 ? 1 : 0
        var first = AudioPropertyListener(system, address) { count.first += 1 }
        let second = AudioPropertyListener(system, address) { count.second += 1 }
        #expect(first != nil && second != nil)
        try await write(other)
        let heard = count.first
        #expect(heard > 0 && count.second == heard)
        first = nil
        try await write(original)
        #expect(count.first == heard && count.second > heard)
        withExtendedLifetime(second) {}
    }
}

@MainActor
struct SettingsNavigationTests {
    /// ⌘, "About Slipstream" and the sidebar ask for what is already open.
    @Test func askingForSettingsLeavesThePageOverThem() {
        let navigation = AppNavigation()
        navigation.open(.about)
        navigation.aboutPage = .help
        navigation.open(.about)
        #expect(navigation.aboutPage == nil)
        navigation.aboutPage = .credits
        navigation.screen = .settings
        #expect(navigation.aboutPage == nil && navigation.settingsSection == .about)
    }
}

@MainActor
struct LoginItemTests {
    private struct Refused: Error {}

    @Test func showsTheSystemsStateAfterEveryChange() {
        var status = SMAppService.Status.notFound
        let item = LoginItem(service: .init(status: { status }, register: { status = .enabled }, unregister: { status = .notRegistered }))
        item.refresh()
        #expect(item.state == .off)
        item.set(true)
        #expect(item.state == .on && item.error == nil)
        item.set(false)
        #expect(item.state == .off && item.error == nil)
    }

    @Test func aRefusedChangeStaysOffAndSaysWhy() {
        let item = LoginItem(service: .init(status: { .notRegistered }, register: { throw Refused() }, unregister: {}))
        item.set(true)
        #expect(item.state == .off && item.error != nil)
    }

    @Test func anItemSwitchedOffInSystemSettingsAsksForApproval() {
        let item = LoginItem(service: .init(status: { .requiresApproval }, register: { throw Refused() }, unregister: {}))
        item.set(true)
        #expect(item.state == .needsApproval && item.error == nil)
    }

    @Test func sliderSnapsToItsSteps() {
        #expect(SlipSlider.snapped(41_600, in: 5_000...100_000, step: 1_000) == 42_000)
        #expect(SlipSlider.snapped(-38, in: -200...300, step: 5) == -40)
        #expect(SlipSlider.snapped(400, in: -200...300, step: 5) == 300)
        #expect(SlipSlider.snapped(-1, in: 0...1.5, step: 0.05) == 0)
    }
}
