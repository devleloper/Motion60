// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Controllers
import RemotePlay
import SwiftUI
import Testing
@testable import Framelift
@testable import Presentation

@MainActor
struct StreamOverlayTests {
    private func model() -> (StreamOverlayModel, () -> [Bool]) {
        final class Log { var values: [Bool] = [] }
        let log = Log(), model = StreamOverlayModel()
        model.onHoldChanged = { log.values.append($0) }
        return (model, { log.values })
    }

    @Test func aPanelOrThePointerHoldsTheControlsAndEachChangeIsReportedOnce() {
        let (model, held) = model()
        model.toggle(.graphics)
        model.engaged = true
        model.toggle(.controller)
        #expect(held() == [true])
        model.panel = nil
        #expect(held() == [true])
        model.engaged = false
        #expect(held() == [true, false])
    }

    @Test func toggleOpensSwitchesAndCloses() {
        let (model, _) = model()
        model.toggle(.graphics)
        model.toggle(.leave)
        #expect(model.panel == .leave)
        model.toggle(.leave)
        #expect(model.panel == nil)
    }

    @Test func escStepsOutOfTheGraphicsPagesAndThenTogglesTheControls() {
        let (model, held) = model()
        model.open(.graphics)
        model.advancedGraphics = true
        #expect(model.stepBack() && model.panel == .graphics && !model.advancedGraphics)
        #expect(held() == [true])
        #expect(model.stepBack() && model.panel == nil)
        #expect(held() == [true, false])
        #expect(!model.stepBack())
    }

    /// A stream that ends takes the page with it, and the next one doesn't start on it.
    @Test func theEndOfTheStreamClosesTheGraphicsPage() {
        let (model, _) = model()
        model.visible = true
        model.open(.graphics)
        model.advancedGraphics = true
        model.reset()
        #expect(model.panel == nil && !model.advancedGraphics && !model.visible)
    }

    @Test func openingGraphicsDropsTheLineThatLeadsElsewhere() {
        let (model, _) = model()
        model.show("Output", opens: .display)
        model.open(.graphics)
        #expect(model.notice == nil && model.panel == .graphics)
    }

    /// Hidden while hovered: without the reset, hovering the controls the next time would report nothing.
    @Test func hidingReleasesTheHoldSoTheNextAppearanceCanTakeIt() {
        let (model, held) = model()
        model.visible = true
        model.engaged = true
        model.panel = .performance
        model.controlsHidden()
        #expect(!model.visible && model.panel == nil && !model.engaged)
        #expect(held() == [true, false])
        model.engaged = true
        #expect(held() == [true, false, true])
    }

    @Test func resetEndsReportingToTheOldWindow() {
        let (model, held) = model()
        model.panel = .leave
        model.show("Saved")
        model.reset()
        model.engaged = true
        #expect(held() == [true, false])
        #expect(model.notice == nil)
    }

    @Test func anExpiredNoticeDoesNotRemoveANewerOne() throws {
        let (model, _) = model()
        model.show("Recording")
        let first = try #require(model.notice)
        model.show("Audio muted", pictureText: "Audio muted", seconds: 5)
        model.clear(first)
        #expect(model.notice?.text == "Audio muted")
        #expect(model.controlsHidden()?.pictureText == "Audio muted")
        #expect(model.notice == nil)
    }

    @Test func toolsFollowTheStream() {
        var state = OverlayState()
        #expect(OverlayTool.groups.flatMap { $0 } == OverlayTool.allCases)
        state.streaming = false
        #expect(!state.enabled(.capture) && !state.enabled(.record) && !state.enabled(.microphone) && state.enabled(.leave))
        state.recording = true
        state.microphone = true
        #expect(state.enabled(.record) && state.enabled(.microphone))
        #expect(state.selected(.record) && !state.selected(.frames) && !state.selected(.capture))
        state.acted = .capture
        #expect(state.selected(.capture))
    }

    @Test func readingsCycleFromOneLineToRowsToNothing() {
        let (model, _) = model()
        model.expandedReadings = true
        model.cycleReadings()
        #expect(model.panel == .performance && !model.expandedReadings)
        model.cycleReadings()
        #expect(model.panel == .performance && model.expandedReadings)
        model.cycleReadings()
        #expect(model.panel == nil)
    }

    @Test func aNoticeNamesTheButtonThatCausedItOnce() {
        let (model, _) = model()
        model.acted = .capture
        model.show("Screenshot saved")
        #expect(model.notice?.tool == .capture)
        model.show("Unstable connection")
        #expect(model.notice?.tool == nil)
        model.show("Output", opens: .display)
        model.open(.display)
        #expect(model.notice == nil && model.panel == .display)
    }

    /// A second press on a button opens its panel instead of answering, so the next message isn't about it.
    @Test func openingAPanelForgetsTheButton() {
        let (model, _) = model()
        model.acted = .audio
        model.open(.audio)
        model.show("Frame generation on")
        #expect(model.notice?.tool == nil)
    }

    @Test func theRunningTimeReplacesTheRecordingNoticeForGood() {
        let (model, _) = model()
        model.recordingChanged(true)
        model.show(L("Recording"))
        #expect(model.notice != nil && model.shownNotice == nil)
        model.recordingChanged(false)
        #expect(model.shownNotice == nil && model.recordingSince == nil)
        model.recordingChanged(true)
        model.show("Screenshot saved")
        model.recordingChanged(false)
        #expect(model.shownNotice?.text == "Screenshot saved")
    }

    @Test func summariesLeaveOutWhatIsNotKnown() {
        #expect(OverlaySummary.sound("Desk", volume: 0.72, muted: false) == "Desk   ·   72%")
        #expect(OverlaySummary.sound("Desk", volume: nil, muted: false) == "Desk")
        #expect(OverlaySummary.sound("Desk", volume: 0.72, muted: true) == "Desk   ·   " + L("Audio muted"))
        #expect(OverlaySummary.controller(nil) == L("No controller"))
        let pad = ControllerStatus(connected: ControllerIdentity(name: "DualSense Wireless Controller", kind: .dualSense), transport: "USB")
        #expect(OverlaySummary.controller(pad) == "DualSense   ·   USB")
        #expect(OverlaySummary.output(CGSize(width: 3840, height: 2160), chosen: .qhd).contains("4K"))
        #expect(OverlaySummary.output(nil, chosen: .qhd).contains("1440p"))
    }

    @Test func recordingTimeGrowsAnHour() {
        #expect(ReadingText.elapsed(12.9) == "00:12" && ReadingText.elapsed(-1) == "00:00" && ReadingText.elapsed(3_725) == "1:02:05")
    }

    @Test func unmeasuredReadingsAreDashes() {
        #expect(ReadingText.fps(nil) == "—" && ReadingText.milliseconds(nil) == "—" && ReadingText.size(nil) == "—" && ReadingText.shortSize(nil) == "—")
        #expect(ReadingText.shortSize(CGSize(width: 2560, height: 1440)) == "1440p")
        #expect(ReadingText.shortSize(CGSize(width: 3840, height: 2160)) == "4K")
    }

    /// The picture's bitmap font draws "?" for a letter it lacks.
    @Test func noticesForThePictureUseGlyphsItHas() {
        for text in ["Upscaling: metalFX", "Audio muted", "Audio on", "After: Slipstream", "Before: source stream (Cmd+Shift+B to return)",
                     "Allow microphone access in System Settings, Privacy and Security", "Saved in Movies/Slipstream"] {
            for character in text { #expect(HUDText.font[character] != nil, "\(character) in \(text)") }
        }
    }

    @Test func controlsTakeClicksOnlyWhileShown() {
        let host = ControlsHost(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let content = NSView(frame: host.bounds)
        host.addSubview(content)
        #expect(host.hitTest(NSPoint(x: 50, y: 50)) == nil)
        host.acceptsClicks = true
        #expect(host.hitTest(NSPoint(x: 50, y: 50)) === content)
    }

    /// The page takes the toolbar's place. The toolbar must not leave its hold behind, or the controls would never hide.
    @Test func theGraphicsPageCoversTheToolbarAndClosesToTheSameState() async throws {
        let window = KeyWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1000, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let (model, held) = model()
        model.onGraphicsClosed = { window.makeFirstResponder(nil) }
        model.visible = true
        let view = NSHostingView(rootView: PageHost(overlay: model))
        view.sizingOptions = []
        let host = ControlsHost(frame: NSRect(x: 0, y: 0, width: 1000, height: 600))
        view.frame = host.bounds
        host.addSubview(view)
        window.contentView = NSView(frame: host.frame)
        window.contentView?.addSubview(host)
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(300))
        host.moveFocus(backward: false)
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.engaged)
        model.open(.graphics)
        try await Task.sleep(for: .milliseconds(600))
        #expect(!model.engaged && held() == [true])
        #expect(model.stepBack())
        try await Task.sleep(for: .milliseconds(600))
        #expect(!model.engaged && held() == [true, false])
        host.moveFocus(backward: false)
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.engaged)
    }

    /// What StreamWindowController does with Tab. The controls take no focus before that.
    @Test func tabEntersTheToolbarAndSpacePresses() async throws {
        final class Log { var pressed: [OverlayTool] = []; var engaged = false }
        let log = Log()
        let window = KeyWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1000, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: StreamOverlayContent(
            state: OverlayState(), notice: nil, perform: { log.pressed.append($0) }, hide: {}, engage: { log.engaged = $0 }, expire: { _ in }
        ) { _ in EmptyView() })
        view.sizingOptions = []
        let host = ControlsHost(frame: NSRect(x: 0, y: 0, width: 1000, height: 600))
        view.frame = host.bounds
        host.addSubview(view)
        window.contentView = NSView(frame: host.frame)
        window.contentView?.addSubview(host)
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(300))
        #expect(!log.engaged)
        func key(_ code: UInt16, _ text: String) async throws {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
            window.sendEvent(try #require(event))
            try await Task.sleep(for: .milliseconds(150))
        }
        host.moveFocus(backward: false)
        try await Task.sleep(for: .milliseconds(150))
        #expect(log.engaged)
        try await key(49, " ")
        #expect(log.pressed == [.frames])
        host.moveFocus(backward: false)
        try await Task.sleep(for: .milliseconds(150))
        try await key(49, " ")
        #expect(log.pressed == [.frames, .graphics])
        host.moveFocus(backward: true)
        try await Task.sleep(for: .milliseconds(150))
        try await key(36, "\r")
        #expect(log.pressed == [.frames, .graphics, .frames])
        host.moveFocus(backward: true)
        try await Task.sleep(for: .milliseconds(150))
        try await key(36, "\r")
        #expect(log.pressed.last == .leave)
    }
}

private struct PageHost: View {
    @ObservedObject var overlay: StreamOverlayModel

    var body: some View {
        StreamOverlayContent(state: OverlayState(visible: overlay.visible, panel: overlay.panel), notice: nil, perform: { _ in }, hide: {},
                             engage: { overlay.engaged = $0 }, expire: { _ in }) { _ in
            OverlayGraphicsPage(displays: [], open: { _, _ in }) { Color.clear }
        }
    }
}

/// Reads as key without taking the key window from the app in use.
private final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}
