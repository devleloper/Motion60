// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import RemotePlay
import SwiftUI
import Testing
@testable import Controllers
@testable import Framelift

struct PadNavigatorTests {
    private func pad(_ buttons: ControllerSnapshot.Buttons = [], stick: SIMD2<Float> = .zero) -> PadReading {
        var pad = PadReading()
        pad.buttons = buttons
        pad.leftStick = stick
        return pad
    }

    /// A navigator that has already seen the controller at rest.
    private var ready: PadNavigator {
        var navigator = PadNavigator()
        for now in [-1.0, 0] { _ = navigator.commands(from: pad(), now: now) }
        return navigator
    }

    @Test func buttonsCountOncePerPress() {
        var navigator = ready
        for (button, command) in [(.cross, .select), (.circle, .back), (.l1, .previousScreen), (.r1, .nextScreen)] as [(ControllerSnapshot.Buttons, PadCommand)] {
            #expect(navigator.commands(from: pad(button), now: 1) == [command])
            #expect(navigator.commands(from: pad(button), now: 9) == [])
            #expect(navigator.commands(from: pad(), now: 10) == [])
        }
        #expect(navigator.commands(from: pad([.square, .triangle, .options, .ps, .touchpad]), now: 11) == [])
    }

    @Test func heldDirectionRepeats() {
        var navigator = ready
        #expect(navigator.commands(from: pad(.down), now: 1) == [.down])
        #expect(navigator.commands(from: pad(.down), now: 1.39) == [])
        #expect(navigator.commands(from: pad(.down), now: 1.41) == [.down])
        #expect(navigator.commands(from: pad(.down), now: 1.5) == [])
        #expect(navigator.commands(from: pad(.down), now: 1.55) == [.down])
        #expect(navigator.commands(from: pad(.right), now: 1.56) == [.right])
        #expect(navigator.commands(from: pad(.right), now: 1.7) == [])
    }

    @Test func stickHasToReturnBeforeItCountsAgain() {
        var navigator = ready
        #expect(navigator.commands(from: pad(stick: [0.5, 0]), now: 1) == [])
        #expect(navigator.commands(from: pad(stick: [0.2, 0.7]), now: 1.01) == [.up])
        #expect(navigator.commands(from: pad(stick: [0, 0.5]), now: 1.02) == [])
        #expect(navigator.commands(from: pad(stick: [0, 0.3]), now: 1.03) == [])
        #expect(navigator.commands(from: pad(stick: [0, 0.5]), now: 1.04) == [])
        #expect(navigator.commands(from: pad(stick: [-0.9, 0.5]), now: 1.05) == [.left])
        #expect(navigator.commands(from: pad(stick: [.nan, .nan]), now: 1.06) == [])
    }

    /// The button that ended a game must not press something in the app.
    @Test func heldButtonsWaitForRelease() {
        var navigator = ready
        navigator.suspend()
        #expect(navigator.commands(from: pad(.cross), now: 1) == [])
        #expect(navigator.commands(from: pad(.cross, stick: [0, 1]), now: 5) == [])
        // Tapping on after the game has ended.
        #expect(navigator.commands(from: pad(), now: 6) == [])
        #expect(navigator.commands(from: pad(.cross), now: 6.3) == [])
        #expect(navigator.commands(from: pad(), now: 6.5) == [])
        #expect(navigator.commands(from: pad(), now: 7.3) == [])
        #expect(navigator.commands(from: pad(.cross), now: 7.4) == [.select])
    }
}

@MainActor
struct PadFocusTests {
    @Test func nearestInTheDirection() {
        // Up is more. Two rows of two, and one far below on the left.
        let frames = [CGRect(x: 0, y: 200, width: 100, height: 40), CGRect(x: 120, y: 200, width: 100, height: 40),
                      CGRect(x: 0, y: 150, width: 100, height: 40), CGRect(x: 120, y: 150, width: 100, height: 40),
                      CGRect(x: 0, y: 0, width: 100, height: 40)]
        func next(_ index: Int, _ command: PadCommand) -> Int? {
            var others = frames
            others[index] = CGRect(x: 9999, y: 9999, width: 0, height: 0)
            return PadFocus.next(from: frames[index], command, among: Array(others)).flatMap { $0 == index ? nil : $0 }
        }
        #expect(next(0, .right) == 1)
        #expect(next(0, .down) == 2)
        #expect(next(3, .up) == 1)
        #expect(next(3, .left) == 2)
        #expect(next(2, .down) == 4)
        #expect(next(4, .down) == nil)
        #expect(PadFocus.next(from: frames[0], .select, among: frames) == nil)
    }

    /// Tabs over a row whose switch is at its far end, over a link right below the tabs.
    @Test func downReachesTheNextRowsSwitch() {
        let tab = CGRect(x: 280, y: 200, width: 170, height: 30)
        let rows = [CGRect(x: 280, y: 30, width: 150, height: 26), CGRect(x: 940, y: 160, width: 48, height: 25), CGRect(x: 900, y: 90, width: 27, height: 24)]
        #expect(PadFocus.next(from: tab, .down, among: rows) == 1)
        #expect(PadFocus.next(from: rows[1], .down, among: [rows[0], rows[2]]) == 1)
        #expect(PadFocus.next(from: rows[2], .up, among: [tab, rows[1]]) == 1)
    }

    /// The dots at the end of a console's row.
    @Test func rightReachesAButtonInsideTheRow() {
        let row = CGRect(x: 256, y: 495, width: 472, height: 63), dots = CGRect(x: 679, y: 506, width: 42, height: 40)
        let below = CGRect(x: 256, y: 424, width: 472, height: 63)
        #expect(PadFocus.next(from: row, .right, among: [below, dots]) == 1)
        #expect(PadFocus.next(from: dots, .left, among: [below, row]) == 1)
        #expect(PadFocus.next(from: row, .down, among: [dots, below]) == 1)
    }

    @Test func screensStepInTheSidebarsOrder() {
        let navigation = AppNavigation()
        #expect(!navigation.step(-1) && navigation.screen == .home)
        for _ in 1..<MainScreen.allCases.count { #expect(navigation.step(1)) }
        #expect(!navigation.step(1) && navigation.screen == .settings)
        #expect(navigation.step(-1) && navigation.screen == .profile)
        navigation.optimizing = true
        #expect(!navigation.step(1) && navigation.screen == .profile)
    }
}
