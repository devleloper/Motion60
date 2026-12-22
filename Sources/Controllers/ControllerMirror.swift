// SPDX-License-Identifier: AGPL-3.0-only
// A read-only copy of the controller's last reading for the 3D view. InputManager writes it after a packet has
// been sent and only while a view observes it, so it neither consumes input nor adds work during play.
import Foundation
import RemotePlay
import simd

package struct ControllerPose: Equatable, Sendable {
    package var buttons: ControllerSnapshot.Buttons = []
    /// -1...1, +y = up (GameController's convention).
    package var leftStick = SIMD2<Float>.zero, rightStick = SIMD2<Float>.zero
    /// 0...1
    package var leftTrigger: Float = 0, rightTrigger: Float = 0
    /// Fingers on the touchpad, -1...1 per axis.
    package var touches: [SIMD2<Float>] = []
    /// rad/s and g in the SDL axis convention; nil without a motion sensor.
    package var gyro: SIMD3<Float>?
    package var accel: SIMD3<Float>?
    /// Host time of the reading (s).
    package var time: Double = 0

    package init() {}
}

package final class ControllerMirror: @unchecked Sendable {
    private let lock = NSLock()
    private var observers = 0
    private var pose: ControllerPose?

    var isObserved: Bool { lock.withLock { observers > 0 } }

    /// The last reading, nil without a controller or before the first tick.
    package var current: ControllerPose? { lock.withLock { pose } }

    package func beginObserving() { lock.withLock { observers += 1 } }

    package func endObserving() {
        lock.withLock {
            observers = max(0, observers - 1)
            if observers == 0 { pose = nil }
        }
    }

    /// The controller went away: nothing may keep its last pose.
    func clear() { lock.withLock { pose = nil } }

    func publish(_ reading: PadReading, gyro: SIMD3<Float>, accel: SIMD3<Float>, hasMotion: Bool, now: Double = HostClock.seconds(HostClock.now())) {
        var next = ControllerPose()
        next.buttons = reading.buttons
        next.leftStick = Self.normalized(reading.leftStick)
        next.rightStick = Self.normalized(reading.rightStick)
        next.leftTrigger = Self.unit(reading.leftTrigger)
        next.rightTrigger = Self.unit(reading.rightTrigger)
        if let pads = reading.touchpads { next.touches = [pads.primary, pads.secondary].filter { $0 != .zero } }
        if hasMotion {
            next.gyro = gyro
            next.accel = accel
        }
        next.time = now
        lock.withLock { if observers > 0 { pose = next } }
    }

    private static func unit(_ value: Float) -> Float { value.isFinite ? min(1, max(0, value)) : 0 }

    private static func normalized(_ stick: SIMD2<Float>) -> SIMD2<Float> {
        guard stick.x.isFinite, stick.y.isFinite else { return .zero }
        return simd_clamp(stick, SIMD2(repeating: -1), SIMD2(repeating: 1))
    }
}
