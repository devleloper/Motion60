// SPDX-License-Identifier: AGPL-3.0-only
// The Controller screen's settings and wording.
import Foundation
import Testing
@testable import Controllers
@testable import Framelift
@testable import RemotePlay

struct ControllerSettingsTests {
    private func decode(_ json: String) throws -> InputSettings { try JSONDecoder().decode(InputSettings.self, from: Data(json.utf8)) }

    @Test func settingsSavedBeforeTheEffectLimitsStillDecode() throws {
        let old = try decode(#"{"touchpad":"touchAndClick","feedback":"exact","mapping":{"enabled":true,"targets":{"cross":"circle"}}}"#)
        #expect(old.touchpad == .touchAndClick && old.feedback == .exact && old.mapping[.cross] == .circle)
        #expect(old.vibration == .strong && old.triggers == .strong)
    }

    @Test func anUnknownEffectLimitFallsBackWithoutLosingTheRest() throws {
        let settings = try decode(#"{"touchpad":"touchAndClick","feedback":"compatible","mapping":{"enabled":false,"targets":{}},"vibration":99,"triggers":3}"#)
        #expect(settings.touchpad == .touchAndClick && settings.feedback == .compatible)
        #expect(settings.vibration == .strong && settings.triggers == .weak)
    }

    @Test func effectLimitsSurviveARoundTrip() throws {
        var settings = InputSettings()
        settings.vibration = .off
        settings.triggers = .medium
        #expect(try JSONDecoder().decode(InputSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test func switchingAnEffectOnBringsItsStrengthBack() throws {
        var settings = InputSettings()
        settings.vibration = .weak
        settings.vibrationOn = false
        #expect(settings.vibration == .off && !settings.vibrationOn)
        // Also after a relaunch.
        settings = try JSONDecoder().decode(InputSettings.self, from: JSONEncoder().encode(settings))
        settings.vibrationOn = true
        settings.triggersOn = true
        #expect(settings.vibration == .weak && settings.triggers == .strong)
    }

    @Test func aChangedButtonTurnsTheMappingOn() {
        var mapping = ControllerMapping()
        #expect(!mapping.isCustomized)
        mapping.swapCrossAndCircle()
        #expect(mapping.enabled && mapping.isCustomized && mapping[.cross] == .circle && mapping[.circle] == .cross)
        mapping.swapCrossAndCircle()
        #expect(!mapping.isCustomized)
        mapping.assign(.unassigned, to: .l3)
        #expect(mapping.isCustomized && mapping[.l3] == .unassigned)
    }

    @Test func theLayoutTellsWhatTheButtonsDoNow() {
        var mapping = ControllerMapping()
        #expect(mapping.layout == .standard)
        mapping = .swappedCrossAndCircle
        #expect(mapping.layout == .swapped)
        mapping.assign(.create, to: .touchpad)
        #expect(mapping.layout == .custom)
        // Switched off, but kept for later.
        mapping.enabled = false
        #expect(mapping.layout == .standard && mapping.isCustomized)
    }

    @Test func effectLimitsRiseWithTheirPercent() {
        #expect(ControllerEffectIntensity.limits.map(\.percent) == [33, 50, 100])
    }

    @Test func theSummaryLeavesOutWhatIsNotKnown() {
        let pad = ControllerIdentity(name: "DualSense Wireless Controller", kind: .dualSense)
        let full = ControllerSummary(ControllerStatus(connected: pad, transport: "Bluetooth", battery: ControllerBattery(level: 0.5, charging: false)))
        #expect(full.name == "DualSense" && full.facts == ["Bluetooth", "50%"] && full.caption == nil)
        #expect(ControllerSummary(ControllerStatus(connected: pad)).facts.count == 1)
        #expect(ControllerIdentity(name: "DualSense Edge Wireless Controller", kind: .dualSense).shortName == "DualSense Edge")

        let none = ControllerSummary(nil)
        #expect(!none.isConnected && none.facts.count == 1 && none.caption != nil)
        let last = ControllerSummary(ControllerStatus(lastConnected: pad))
        #expect(!last.isConnected && last.name == "DualSense")
        #expect(!ControllerSummary(ControllerStatus(connected: ControllerIdentity(name: "Pad", kind: .xbox))).hasAdaptiveTriggers)
    }

    @MainActor @Test func sameNamedControllersAreToldApart() {
        let one = PairedDualSense(id: "00-00-00-00-00-01", name: "DualSense", isConnected: true)
        let two = PairedDualSense(id: "00-00-00-00-00-02", name: "dualsense", isConnected: false)
        #expect(ControllerDevicesContent.displayName(one, among: [one]) == "DualSense")
        #expect(ControllerDevicesContent.displayName(two, among: [one, two]) == "dualsense (00-02)")
    }

    @Test func defaultsMatchAControllerOnThePS5() {
        let settings = InputSettings()
        #expect(settings.touchpad == .touchAndClick && settings.feedback.usesRawHID && !settings.mapping.enabled)
        #expect(settings.vibration == .strong && settings.triggers == .strong && settings.matchesConsole)
    }

    @Test func matchingTheConsoleKeepsTheOwnLayoutSaved() {
        var settings = InputSettings(touchpad: .clickOnly, feedback: .compatible, mapping: .swappedCrossAndCircle)
        settings.vibrationOn = false
        settings.triggers = .weak
        #expect(!settings.matchesConsole)
        settings.matchConsole()
        #expect(settings.matchesConsole && settings.mapping[.cross] == .circle)
    }

    @Test func aLayoutChangedBackMatchesTheConsoleAgain() {
        var settings = InputSettings()
        settings.mapping.enabled = true
        #expect(settings.matchesConsole)
        settings.mapping[.cross] = .circle
        #expect(!settings.matchesConsole)
    }
}
