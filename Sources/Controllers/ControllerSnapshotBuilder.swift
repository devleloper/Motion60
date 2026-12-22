// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import GameController
import RemotePlay

/// One sample of a gamepad's elements in GameController's conventions (+y up, triggers 0...1).
struct PadReading {
    var buttons: ControllerSnapshot.Buttons = []
    var leftStick = SIMD2<Float>.zero
    var rightStick = SIMD2<Float>.zero
    var leftTrigger: Float = 0
    var rightTrigger: Float = 0
    /// Finger positions, -1...1 per axis and exactly (0, 0) when lifted; nil on pads without a touchpad.
    var touchpads: (primary: SIMD2<Float>, secondary: SIMD2<Float>)?
}

extension PadReading {
    init(_ pad: GCExtendedGamepad) {
        var pressed: ControllerSnapshot.Buttons = []
        func set(_ button: ControllerSnapshot.Buttons, _ on: Bool?) { if on == true { pressed.insert(button) } }
        set(.cross, pad.buttonA.isPressed)
        set(.circle, pad.buttonB.isPressed)
        set(.square, pad.buttonX.isPressed)
        set(.triangle, pad.buttonY.isPressed)
        set(.l1, pad.leftShoulder.isPressed)
        set(.r1, pad.rightShoulder.isPressed)
        set(.l3, pad.leftThumbstickButton?.isPressed)
        set(.r3, pad.rightThumbstickButton?.isPressed)
        set(.up, pad.dpad.up.isPressed)
        set(.down, pad.dpad.down.isPressed)
        set(.left, pad.dpad.left.isPressed)
        set(.right, pad.dpad.right.isPressed)
        set(.options, pad.buttonMenu.isPressed)
        set(.share, pad.buttonOptions?.isPressed)
        set(.ps, pad.buttonHome?.isPressed)

        func position(_ surface: GCControllerDirectionPad) -> SIMD2<Float> { SIMD2(surface.xAxis.value, surface.yAxis.value) }
        if let ds = pad as? GCDualSenseGamepad {
            set(.touchpad, ds.touchpadButton.isPressed)
            touchpads = (position(ds.touchpadPrimary), position(ds.touchpadSecondary))
        } else if let ds4 = pad as? GCDualShockGamepad {
            set(.touchpad, ds4.touchpadButton.isPressed)
            touchpads = (position(ds4.touchpadPrimary), position(ds4.touchpadSecondary))
        } else if let xbox = pad as? GCXboxGamepad {
            set(.touchpad, xbox.buttonShare?.isPressed)
        }
        buttons = pressed
        leftStick = SIMD2(pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value)
        rightStick = SIMD2(pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value)
        leftTrigger = pad.leftTrigger.value
        rightTrigger = pad.rightTrigger.value
    }
}

/// Turns pad readings into the snapshots sent to the PS5: stick and trigger scaling, the L2/R2 jitter
/// filter, and touch IDs that persist while a finger stays down. Owned by InputManager's queue.
struct ControllerSnapshotBuilder {
    var touchpadMode = TouchpadMode.clickOnly

    private struct TouchSlot { var down = false; var id: Int8 = -1 }
    private var touchSlots = [TouchSlot(), TouchSlot()]
    private var nextTouchID: Int8 = 0
    /// L2/R2 jitter filter (TriggerFilter.swift), so a trigger release is not pushed out of chiaki's
    /// 8-event feedback history.
    private var triggerFilter = TriggerFilter()

    /// `now` in seconds on the host clock (times the trigger filter's release hold).
    mutating func snapshot(from pad: PadReading, now: Double) -> ControllerSnapshot {
        var s = ControllerSnapshot()
        s.buttons = pad.buttons
        // GameController's +y is up; the PS5's is down.
        s.leftX = Self.axis(pad.leftStick.x)
        s.leftY = Self.axis(-pad.leftStick.y)
        s.rightX = Self.axis(pad.rightStick.x)
        s.rightY = Self.axis(-pad.rightStick.y)
        let triggers = triggerFilter.apply(l2: Self.trigger(pad.leftTrigger), r2: Self.trigger(pad.rightTrigger), now: now)
        s.l2 = triggers.l2
        s.r2 = triggers.r2
        if let (primary, secondary) = pad.touchpads {
            let touches = [touch(slot: 0, primary), touch(slot: 1, secondary)]
            // Click only: some games act on a touch alone (chiaki-ng #894).
            if touchpadMode == .touchAndClick { s.touches = touches }
        }
        return s
    }

    /// Controller change or stop: the next reading starts with lifted fingers and released triggers.
    mutating func reset() {
        touchSlots = [TouchSlot(), TouchSlot()]
        triggerFilter.reset()
    }

    mutating func resetTriggerFilter() { triggerFilter.reset() }

    private mutating func touch(slot: Int, _ position: SIMD2<Float>) -> ControllerSnapshot.Touch {
        // GameController resets a lifted finger to exactly (0, 0); a real finger is almost never there.
        let down = position != .zero
        if down && !touchSlots[slot].down {
            touchSlots[slot].id = nextTouchID
            nextTouchID = (nextTouchID &+ 1) & 0x7F
        }
        touchSlots[slot].down = down
        guard down else { return ControllerSnapshot.Touch() }
        let px = (min(max(position.x, -1), 1) + 1) / 2 * 1919
        let py = (1 - min(max(position.y, -1), 1)) / 2 * 1079
        return ControllerSnapshot.Touch(id: touchSlots[slot].id, x: UInt16(px.rounded()), y: UInt16(py.rounded()))
    }

    private static func axis(_ v: Float) -> Int16 {
        let c = min(max(v, -1), 1)
        return c >= 0 ? Int16(c * 32767) : Int16(c * 32768)
    }

    private static func trigger(_ v: Float) -> UInt8 { UInt8(min(max(v, 0), 1) * 255) }

    /// GameController → SDL sensor convention (gyro rad/s, right-handed; accel in g). GCMotion's axes are fixed to the
    /// pad like a phone's: X right, Y towards the top edge, Z out of the face; a DualSense lying on a table reads
    /// ≈ (0, 0, -1). SDL and the PS5 use X right, Y out of the face, Z towards the player, and expect the
    /// reaction to gravity, ≈ (0, +1, 0), hence the negation.
    static func sdlMotion(_ m: GCMotion) -> (gyro: SIMD3<Float>, accel: SIMD3<Float>) {
        let a: GCAcceleration
        if m.hasGravityAndUserAcceleration {
            a = GCAcceleration(
                x: m.gravity.x + m.userAcceleration.x,
                y: m.gravity.y + m.userAcceleration.y,
                z: m.gravity.z + m.userAcceleration.z)
        } else {
            a = m.acceleration
        }
        let r = m.rotationRate
        return (m.hasRotationRate ? sdlAxes(r.x, r.y, r.z) : .zero, -sdlAxes(a.x, a.y, a.z))
    }

    static func sdlAxes(_ x: Double, _ y: Double, _ z: Double) -> SIMD3<Float> { SIMD3(Float(x), Float(z), Float(-y)) }
}

/// Whether finger positions on the DualSense touchpad are sent to the PS5 (the click always is).
package enum TouchpadMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case clickOnly, touchAndClick
    package var id: String { rawValue }
    package var title: String { self == .clickOnly ? "Click only" : "Touch + click" }
}
