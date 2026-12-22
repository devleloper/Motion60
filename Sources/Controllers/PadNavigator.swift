// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import RemotePlay
import simd

/// What a controller asks of the app itself while no game takes its input.
package enum PadCommand: Equatable, Sendable {
    case up, down, left, right, select, back, previousScreen, nextScreen
}

/// Turns pad readings into commands: a button counts once per press, a held direction repeats. It reads the pad's own
/// buttons, so a layout made for the PS5 doesn't change the menus. Owned by InputManager's queue.
struct PadNavigator {
    static let repeatDelay = 0.4, repeatInterval = 0.13, rest = 0.7
    /// The stick has to come back past the lower value before it counts again.
    private static let stickOn: Float = 0.6, stickOff: Float = 0.4
    private static let actions: [(ControllerSnapshot.Buttons, PadCommand)] = [
        (.cross, .select), (.circle, .back), (.l1, .previousScreen), (.r1, .nextScreen),
    ]

    private var held: ControllerSnapshot.Buttons = []
    private var direction: PadCommand?
    private var nextRepeat = 0.0
    /// False until everything has been let go for a moment, so what was meant for a game that has just ended does
    /// nothing in the app.
    private var isReady = false
    private var restingSince: Double?

    /// The game has the controller, or there is none.
    mutating func suspend() { self = PadNavigator() }

    /// `now` in seconds on any steady clock.
    mutating func commands(from pad: PadReading, now: Double) -> [PadCommand] {
        let pointed = direction(of: pad)
        guard isReady else {
            let rests = pointed == nil && !Self.actions.contains { pad.buttons.contains($0.0) }
            restingSince = rests ? restingSince ?? now : nil
            isReady = restingSince.map { now - $0 >= Self.rest } ?? false
            return []
        }
        var commands = Self.actions.filter { pad.buttons.contains($0.0) && !held.contains($0.0) }.map(\.1)
        held = pad.buttons
        if pointed != direction {
            direction = pointed
            nextRepeat = now + Self.repeatDelay
            if let pointed { commands.append(pointed) }
        } else if let pointed, now >= nextRepeat {
            nextRepeat = now + Self.repeatInterval
            commands.append(pointed)
        }
        return commands
    }

    private func direction(of pad: PadReading) -> PadCommand? {
        for (button, command) in [(.up, .up), (.down, .down), (.left, .left), (.right, .right)] as [(ControllerSnapshot.Buttons, PadCommand)]
        where pad.buttons.contains(button) { return command }
        let stick = pad.leftStick, size = simd_abs(stick)
        guard size.max() >= (direction == nil ? Self.stickOn : Self.stickOff) else { return nil }
        return size.x > size.y ? (stick.x > 0 ? .right : .left) : (stick.y > 0 ? .up : .down)
    }
}
