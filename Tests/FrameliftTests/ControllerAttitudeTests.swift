// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import simd
import Testing
@testable import Controllers
@testable import Framelift
@testable import RemotePlay

struct ControllerAttitudeTests {
    /// The pad lying flat, in the controller's own axes.
    private let flat = V3(0, 1, 0)

    /// Feeds one reading for `seconds` at 60 Hz, starting after `start`.
    private func run(_ attitude: inout ControllerAttitude, gyro: V3?, accel: V3?, seconds: Double, from start: Double) -> simd_quatf {
        var result = attitude.displayed
        for tick in 1...Int(seconds * 60) { result = attitude.update(gyro: gyro, accel: accel, now: start + Double(tick) / 60) }
        return result
    }

    @Test func aStillPadStaysNeutral() {
        var attitude = ControllerAttitude()
        let result = run(&attitude, gyro: V3(0.005, -0.004, 0.003), accel: flat, seconds: 5, from: 10)
        #expect(result.angle < 0.001)
    }

    @Test func axesMapToTheModelsView() {
        #expect(ControllerAttitude.modelAxes(V3(1, 0, 0)) == V3(1, 0, 0))
        // Up from the face points at the viewer; toward the player points down.
        #expect(ControllerAttitude.modelAxes(V3(0, 1, 0)) == V3(0, 0, 1))
        #expect(ControllerAttitude.modelAxes(V3(0, 0, 1)) == V3(0, -1, 0))
    }

    @Test(arguments: [(V3(1, 0, 0), V3(1, 0, 0)), (V3(0, 1, 0), V3(0, 0, 1)), (V3(0, 0, 1), V3(0, -1, 0))])
    func turningThePadTurnsTheModelAroundTheMatchingAxis(gyro: V3, axis: V3) {
        var attitude = ControllerAttitude()
        _ = attitude.update(gyro: .zero, accel: nil, now: 1)
        _ = run(&attitude, gyro: gyro, accel: nil, seconds: 0.5, from: 1)
        let result = run(&attitude, gyro: .zero, accel: nil, seconds: 1, from: 1.5)
        #expect(abs(result.angle - 0.5) < 0.01)
        #expect(simd_dot(result.axis, axis) > 0.999)
    }

    /// Clockwise in the player's hands is clockwise on the screen: from the sensor's own axes to the picture.
    @Test func turningThePadClockwiseTurnsThePictureClockwise() {
        var attitude = ControllerAttitude()
        _ = attitude.update(gyro: .zero, accel: flat, now: 1)
        let result = run(&attitude, gyro: ControllerSnapshotBuilder.sdlAxes(0, 0, -1), accel: flat, seconds: 0.5, from: 1)
        let top = result.act(V3(0, 1, 0))
        #expect(top.x > 0.3 && abs(top.z) < 0.01)
    }

    @Test func gravityCorrectsADriftedTilt() {
        var attitude = ControllerAttitude()
        _ = attitude.update(gyro: .zero, accel: flat, now: 1)
        // A sensor that reports a turn while gravity says the pad is still flat.
        let drifted = run(&attitude, gyro: V3(0.5, 0, 0), accel: nil, seconds: 1, from: 1)
        #expect(drifted.angle > 0.4)
        #expect(run(&attitude, gyro: .zero, accel: flat, seconds: 10, from: 2).angle < 0.01)
    }

    @Test func recenterMakesThePresentPoseNeutral() {
        var attitude = ControllerAttitude()
        _ = attitude.update(gyro: .zero, accel: nil, now: 1)
        #expect(run(&attitude, gyro: V3(0, 0, 1), accel: nil, seconds: 1, from: 1).angle > 0.8)
        attitude.recenter()
        // It eases back instead of jumping.
        #expect(attitude.displayed.angle > 0.8)
        #expect(run(&attitude, gyro: .zero, accel: nil, seconds: 1, from: 2).angle < 0.01)
    }

    @Test func aPadThatLeftDoesNotLeaveItsPose() {
        var attitude = ControllerAttitude()
        _ = attitude.update(gyro: .zero, accel: flat, now: 1)
        _ = run(&attitude, gyro: V3(1, 0, 0), accel: nil, seconds: 1, from: 1)
        attitude.reset()
        #expect(attitude.displayed.angle == 0)
        // The next pad starts neutral, also after a long pause.
        #expect(attitude.update(gyro: V3(3, 0, 0), accel: flat, now: 500).angle == 0)
    }

    @Test func aPadWithoutMotionReturnsToNeutral() {
        var attitude = ControllerAttitude()
        _ = attitude.update(gyro: .zero, accel: nil, now: 1)
        _ = run(&attitude, gyro: V3(1, 0, 0), accel: nil, seconds: 1, from: 1)
        #expect(run(&attitude, gyro: nil, accel: nil, seconds: 1, from: 2).angle < 0.001)
    }

    @Test func invalidReadingsNeverReachThePose() {
        var attitude = ControllerAttitude()
        _ = attitude.update(gyro: .zero, accel: flat, now: 1)
        let bad: [(V3?, V3?)] = [(V3(.nan, 0, 0), flat), (V3(0, .infinity, 0), flat), (.zero, V3(.nan, .nan, .nan)), (.zero, V3(0, .infinity, 0)),
                                 (V3(500, 0, 0), flat), (.zero, .zero)]
        for (index, reading) in bad.enumerated() {
            let result = attitude.update(gyro: reading.0, accel: reading.1, now: 1 + Double(index + 1) / 60)
            #expect(result.vector.x.isFinite && result.vector.y.isFinite && result.vector.z.isFinite && result.vector.w.isFinite)
            #expect(result.angle < 0.001)
        }
        // A clock that steps back must not turn anything either.
        #expect(attitude.update(gyro: V3(5, 0, 0), accel: flat, now: 0.5).angle < 0.001)
    }
}

struct ControllerMirrorTests {
    private func publish(_ mirror: ControllerMirror, _ reading: PadReading = PadReading(), hasMotion: Bool = true) {
        mirror.publish(reading, gyro: V3(1, 2, 3), accel: V3(0, 1, 0), hasMotion: hasMotion, now: 7)
    }

    @Test func keepsAReadingOnlyWhileObserved() {
        let mirror = ControllerMirror()
        publish(mirror)
        #expect(!mirror.isObserved && mirror.current == nil)

        mirror.beginObserving()
        mirror.beginObserving()
        publish(mirror)
        #expect(mirror.current?.time == 7 && mirror.current?.gyro == V3(1, 2, 3))

        mirror.endObserving()
        #expect(mirror.isObserved && mirror.current != nil)
        mirror.endObserving()
        #expect(!mirror.isObserved && mirror.current == nil)
        mirror.endObserving()
        mirror.beginObserving()
        #expect(mirror.isObserved)
    }

    @Test func clearForgetsAControllerThatLeft() {
        let mirror = ControllerMirror()
        mirror.beginObserving()
        publish(mirror)
        mirror.clear()
        #expect(mirror.current == nil && mirror.isObserved)
        publish(mirror)
        #expect(mirror.current != nil)
    }

    @Test func readingsAreNormalized() throws {
        let mirror = ControllerMirror()
        mirror.beginObserving()
        publish(mirror, PadReading(buttons: [.cross], leftStick: SIMD2(1.4, -2), rightStick: SIMD2(.nan, 0.5), leftTrigger: 1.2, rightTrigger: .nan,
                                   touchpads: (SIMD2(0.5, -0.25), .zero)), hasMotion: false)
        let pose = try #require(mirror.current)
        #expect(pose.leftStick == SIMD2(1, -1) && pose.rightStick == .zero)
        #expect(pose.leftTrigger == 1 && pose.rightTrigger == 0)
        #expect(pose.touches == [SIMD2(0.5, -0.25)])
        #expect(pose.gyro == nil && pose.accel == nil)
        publish(mirror, PadReading(leftTrigger: -0.3))
        #expect(mirror.current?.leftTrigger == 0)
    }

    @Test func aPoseNamesTheModelsParts() {
        var pose = ControllerPose()
        pose.buttons = [.cross, .share, .ps, .touchpad, .l3, .up]
        // Noise below what the model shows is dropped, the rest is rounded to hundredths.
        pose.leftStick = SIMD2(0.03, 0.02)
        pose.rightStick = SIMD2(0.504, -0.996)
        pose.leftTrigger = 0.333
        let drive = GamepadDrive(pose)
        #expect(drive.pressed == ["Cross", "Create", "Home", "Touch", "L3", "Dpad_Up"])
        #expect(drive.leftStick == .zero)
        #expect(simd_distance(drive.rightStick, SIMD2(0.5, -1)) < 0.0001)
        #expect(abs(drive.leftTrigger - 0.33) < 0.0001)
    }
}
