// SPDX-License-Identifier: AGPL-3.0-only
// Turns the controller's gyro and accelerometer into the orientation of the 3D model, relative to a neutral
// pose the user can reset. For the picture only: game input never passes through here.
import Controllers
import Foundation
import RemotePlay
import simd

struct ControllerAttitude {
    /// Time the model takes to cover about two thirds of the way to the pad's pose.
    static let response: Float = 0.045
    /// How fast gravity corrects pitch and roll drift. Yaw has no reference, so it relies on "Recenter".
    static let gravityTime: Float = 1.2
    private static let stillRate: Float = 0.014, maximumRate: Float = 45

    private var integrated = Self.identity
    private var neutralUp: V3?
    private(set) var displayed = Self.identity
    private var lastTime: Double?

    static let identity = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)

    /// The pad held flat has its face up (+y) and its top edge away (-z); the model's face looks at the camera (+z)
    /// with its top edge up (+y).
    static func modelAxes(_ v: V3) -> V3 { V3(v.x, -v.z, v.y) }

    /// The next reading becomes the neutral pose.
    mutating func recenter() {
        integrated = Self.identity
        neutralUp = nil
    }

    /// A pad that left must not leave its last pose behind.
    mutating func reset() { self = ControllerAttitude() }

    /// `now` is the display's time in seconds. Returns the smoothed orientation.
    mutating func update(gyro: V3?, accel: V3?, now: Double) -> simd_quatf {
        let dt = Float(min(0.05, max(0, now - (lastTime ?? now))))
        lastTime = now
        if let gyro, Self.isFinite(gyro) {
            let rate = Self.modelAxes(gyro), speed = simd_length(rate)
            if speed > Self.stillRate, speed < Self.maximumRate {
                integrated = (integrated * simd_quatf(angle: speed * dt, axis: rate / speed)).normalized
            }
            levelByGravity(accel, dt: dt)
        } else {
            integrated = Self.identity
            neutralUp = nil
        }
        var target = integrated
        if simd_dot(displayed.vector, target.vector) < 0 { target = simd_quatf(vector: -target.vector) }
        displayed = simd_slerp(displayed, target, 1 - exp(-dt / Self.response)).normalized
        return displayed
    }

    private mutating func levelByGravity(_ accel: V3?, dt: Float) {
        guard let accel, Self.isFinite(accel) else { return }
        let force = simd_length(accel)
        // Only near 1 g is the accelerometer measuring gravity and not a movement.
        guard abs(force - 1) < 0.12 else { return }
        let up = Self.modelAxes(accel) / force
        guard let neutralUp else {
            self.neutralUp = up
            return
        }
        let estimated = integrated.act(up)
        // Opposite vectors have no single shortest rotation; the gyro alone carries the pose through there.
        guard simd_dot(estimated, neutralUp) > -0.98 else { return }
        let correction = simd_quatf(from: estimated, to: neutralUp)
        integrated = (simd_slerp(Self.identity, correction, min(1, dt / Self.gravityTime)) * integrated).normalized
    }

    private static func isFinite(_ v: V3) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite }
}

extension GamepadDrive {
    private static let names: [(ControllerSnapshot.Buttons, String)] = [
        (.cross, "Cross"), (.circle, "Circle"), (.square, "Square"), (.triangle, "Triangle"),
        (.up, "Dpad_Up"), (.down, "Dpad_Down"), (.left, "Dpad_Left"), (.right, "Dpad_Right"),
        (.l1, "L1"), (.r1, "R1"), (.l3, "L3"), (.r3, "R3"),
        (.options, "Options"), (.share, "Create"), (.ps, "Home"), (.touchpad, "Touch"),
    ]

    init(_ pose: ControllerPose) {
        self.init()
        for (button, name) in Self.names where pose.buttons.contains(button) { pressed.insert(name) }
        leftStick = Self.quantized(pose.leftStick)
        rightStick = Self.quantized(pose.rightStick)
        leftTrigger = (pose.leftTrigger * 100).rounded() / 100
        rightTrigger = (pose.rightTrigger * 100).rounded() / 100
        touches = pose.touches.map(Self.quantized)
    }

    /// Sensor noise below what the model can show must not redraw it.
    private static func quantized(_ v: SIMD2<Float>) -> SIMD2<Float> {
        simd_length(v) < 0.05 ? .zero : (v * 100).rounded(.toNearestOrAwayFromZero) / 100
    }
}
