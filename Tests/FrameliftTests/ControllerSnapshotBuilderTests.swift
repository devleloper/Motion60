// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import Controllers
@testable import RemotePlay

struct ControllerSnapshotBuilderTests {
    private func touching(_ primary: SIMD2<Float>, _ secondary: SIMD2<Float> = .zero) -> PadReading {
        PadReading(touchpads: (primary, secondary))
    }

    @Test func sticksAreScaledClampedAndFlippedToThePS5sDownwardY() {
        var builder = ControllerSnapshotBuilder()
        let snapshot = builder.snapshot(from: PadReading(leftStick: SIMD2(1, 1), rightStick: SIMD2(-2, -0.5)), now: 0)
        #expect(snapshot.leftX == 32767)
        #expect(snapshot.leftY == -32768)
        #expect(snapshot.rightX == -32768)
        #expect(snapshot.rightY == 16383)
    }

    @Test func triggersAreQuantizedAndPassTheJitterFilter() {
        var builder = ControllerSnapshotBuilder()
        let full = builder.snapshot(from: PadReading(leftTrigger: 1, rightTrigger: 0.5), now: 0)
        #expect(full.l2 == 255)
        #expect(full.r2 == 127)
        // Within the filter's 4-step hysteresis, so the last sent value stays.
        let jitter = builder.snapshot(from: PadReading(leftTrigger: 1, rightTrigger: 129 / 255), now: 0.004)
        #expect(jitter.r2 == 127)
    }

    @Test func buttonsPassThroughUnchanged() {
        var builder = ControllerSnapshotBuilder()
        let snapshot = builder.snapshot(from: PadReading(buttons: [.cross, .touchpad, .ps]), now: 0)
        #expect(snapshot.buttons == [.cross, .touchpad, .ps])
    }

    @Test func clickOnlySendsNoFingerPositions() {
        var builder = ControllerSnapshotBuilder()
        let snapshot = builder.snapshot(from: touching(SIMD2(0.5, 0.5)), now: 0)
        #expect(snapshot.touches == [ControllerSnapshot.Touch(), ControllerSnapshot.Touch()])
    }

    @Test func touchKeepsItsIDWhileDownAndGetsANewOneAfterLifting() {
        var builder = ControllerSnapshotBuilder()
        builder.touchpadMode = .touchAndClick
        let first = builder.snapshot(from: touching(SIMD2(-1, 1), SIMD2(1, -1)), now: 0)
        #expect(first.touches[0] == ControllerSnapshot.Touch(id: 0, x: 0, y: 0))
        #expect(first.touches[1] == ControllerSnapshot.Touch(id: 1, x: 1919, y: 1079))

        let moved = builder.snapshot(from: touching(SIMD2(0, 0.5), SIMD2(1, -1)), now: 0.005)
        #expect(moved.touches[0].id == 0)
        #expect(moved.touches[0].x == 960 && moved.touches[0].y == 270)

        let lifted = builder.snapshot(from: touching(.zero, SIMD2(1, -1)), now: 0.01)
        #expect(lifted.touches[0] == ControllerSnapshot.Touch())
        #expect(lifted.touches[1].id == 1)

        let again = builder.snapshot(from: touching(SIMD2(0.2, 0.2), SIMD2(1, -1)), now: 0.015)
        #expect(again.touches[0].id == 2)
    }

    @Test func touchIDsWrapWithinSevenBits() {
        var builder = ControllerSnapshotBuilder()
        builder.touchpadMode = .touchAndClick
        var last: Int8 = -1
        for _ in 0...128 {
            last = builder.snapshot(from: touching(SIMD2(0.3, 0.3)), now: 0).touches[0].id
            _ = builder.snapshot(from: touching(.zero), now: 0)
        }
        #expect(last == 0)
    }

    @Test func resetGivesAFingerStillDownANewID() {
        var builder = ControllerSnapshotBuilder()
        builder.touchpadMode = .touchAndClick
        #expect(builder.snapshot(from: touching(SIMD2(0.3, 0.3)), now: 0).touches[0].id == 0)
        builder.reset()
        #expect(builder.snapshot(from: touching(SIMD2(0.3, 0.3)), now: 0.005).touches[0].id == 1)
    }

    @Test func padWithoutTouchpadSendsNoTouches() {
        var builder = ControllerSnapshotBuilder()
        builder.touchpadMode = .touchAndClick
        let snapshot = builder.snapshot(from: PadReading(buttons: [.touchpad]), now: 0)
        #expect(snapshot.touches == [ControllerSnapshot.Touch(), ControllerSnapshot.Touch()])
        #expect(!snapshot.motionValid)
    }

    /// GCMotion's axes: X right, Y towards the top edge, Z out of the face. The PS5's: X right, Y out of the face, Z towards the player.
    @Test func motionAxesReachThePS5InItsOwnFrame() {
        #expect(ControllerSnapshotBuilder.sdlAxes(1, 0, 0) == SIMD3(1, 0, 0))
        #expect(ControllerSnapshotBuilder.sdlAxes(0, 0, 1) == SIMD3(0, 1, 0))
        #expect(ControllerSnapshotBuilder.sdlAxes(0, 1, 0) == SIMD3(0, 0, -1))
        // Read from a DualSense lying on a table: the PS5 must see it standing on its back, face up.
        let up = -ControllerSnapshotBuilder.sdlAxes(-0.009, 0.155, -0.984)
        #expect(up.y > 0.98)
    }
}
