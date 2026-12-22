// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SceneKit
import simd
import Testing
@testable import Framelift

struct HardwareRigTests {
    private func rig(_ kind: HardwareKind) async throws -> HardwareRig {
        try await HardwareLibrary().rig(kind, from: AppResourceFolder.url)
    }

    @Test(arguments: [HardwareKind.console, .gamepad])
    func loadsEachModelWithItsParts(kind: HardwareKind) async throws {
        let rig = try await rig(kind)
        for name in kind.requiredNodes { #expect(rig.offset(of: name) == .zero, "\(name)") }
    }

    @Test func reportsAMissingModel() async {
        await #expect(throws: HardwareError.self) { try await HardwareLibrary().rig(.console, from: FileManager.default.temporaryDirectory) }
        await #expect(throws: HardwareError.self) { try await HardwareLibrary().rig(.gamepad, from: nil) }
    }

    @Test func aDriveMovesThePartsAndNeutralBringsThemBack() async throws {
        let rig = try await rig(.gamepad)
        #expect(!rig.drive(GamepadDrive()))
        var drive = GamepadDrive()
        drive.pressed = ["Cross", "L1"]
        drive.leftStick = SIMD2(1, 0)
        drive.rightTrigger = 1
        #expect(rig.drive(drive))
        // The same input again asks for no frame.
        #expect(!rig.drive(drive))

        #expect(try #require(rig.offset(of: "Cross")).z < 0)
        #expect(try #require(rig.offset(of: "L1")).y < 0)
        #expect(rig.offset(of: "Circle") == .zero && rig.offset(of: "R1") == .zero)
        let stick = try #require(rig.rotation(of: "L_Stick"))
        #expect(stick.act(V3(0, 0, 1)).x > 0.3)
        #expect(try #require(rig.rotation(of: "R_Stick")).angle < 0.001)
        #expect(try #require(rig.rotation(of: "R2")).angle > 0.2)
        #expect(try #require(rig.rotation(of: "L2")).angle < 0.001)

        #expect(rig.drive(GamepadDrive()))
        #expect(rig.offset(of: "Cross") == .zero && rig.offset(of: "L1") == .zero)
        #expect(try #require(rig.rotation(of: "L_Stick")).angle < 0.001)
        #expect(try #require(rig.rotation(of: "R2")).angle < 0.001)
    }

    @Test func aRoundKeyMovesWithItsCoreAndMark() async throws {
        let rig = try await rig(.gamepad)
        var drive = GamepadDrive()
        drive.pressed = ["Triangle"]
        rig.drive(drive)
        let travel = try #require(rig.offset(of: "Triangle"))
        #expect(travel.z < 0 && rig.offset(of: "Triangle_Core") == travel && rig.offset(of: "Triangle_Mark") == travel)
        #expect(rig.offset(of: "Square_Core") == .zero)
    }

    /// A pressed cap stays above the dark seat around it, or its highlight would not show.
    @Test(arguments: ["Create", "Options"])
    func aPressedCapStaysAboveItsSeat(name: String) async throws {
        let rig = try await rig(.gamepad)
        func top(_ part: String) throws -> CGFloat {
            let node = try #require(rig.node.childNode(withName: part, recursively: true))
            return node.convertPosition(node.boundingBox.max, to: rig.node).z
        }
        var drive = GamepadDrive()
        drive.pressed = [name]
        rig.drive(drive)
        #expect(try top(name) > top("Aux_seat") + 0.0003)
    }

    /// One rocker: the four caps tip together towards the pressed side, a diagonal no further than a straight press,
    /// and opposite directions leave it level.
    @Test func theDpadRocksAsOnePiece() async throws {
        let rig = try await rig(.gamepad)
        func lean(_ pressed: Set<String>) throws -> V3 {
            var drive = GamepadDrive()
            drive.pressed = pressed
            rig.drive(drive)
            let leans = try ["Up", "Down", "Left", "Right"].flatMap { ["Dpad_" + $0, "Dpad_" + $0 + "_Mark"] }.map { try #require(rig.rotation(of: $0)).act(V3(0, 0, 1)) }
            #expect(leans.allSatisfy { $0 == leans[0] })
            return leans[0]
        }
        let right = try lean(["Dpad_Right"]), diagonal = try lean(["Dpad_Right", "Dpad_Up"])
        #expect(right.x > 0.05 && abs(right.y) < 0.001)
        #expect(diagonal.x > 0.05 && diagonal.y > 0.05 && abs(diagonal.z - right.z) < 0.0001)
        #expect(abs(try lean(["Dpad_Left", "Dpad_Right"]).x) < 0.001)
        #expect(abs(try lean([]).x) < 0.001)
    }

    /// A corner of the stick's square range leans no further than its edge, and a trigger stops at its end.
    @Test func inputBeyondTheRangeStopsAtTheEnd() async throws {
        let rig = try await rig(.gamepad)
        var drive = GamepadDrive()
        drive.leftStick = SIMD2(1, 1)
        drive.rightStick = SIMD2(1, 0)
        drive.leftTrigger = 1.4
        drive.rightTrigger = 1
        rig.drive(drive)
        #expect(abs(try #require(rig.rotation(of: "L_Stick")).angle - (try #require(rig.rotation(of: "R_Stick")).angle)) < 0.001)
        #expect(abs(try #require(rig.rotation(of: "L2_Ribs")).angle - (try #require(rig.rotation(of: "R2")).angle)) < 0.001)
    }

    @Test func twoRigsOfOneModelMoveApart() async throws {
        let library = HardwareLibrary(), folder = AppResourceFolder.url
        let first = try await library.rig(.gamepad, from: folder), second = try await library.rig(.gamepad, from: folder)
        var drive = GamepadDrive()
        drive.pressed = ["Cross"]
        first.drive(drive)
        #expect(first.offset(of: "Cross") != .zero && second.offset(of: "Cross") == .zero)
    }

    @Test func calloutsChangeOnlyWhenTheirPartsDo() async throws {
        let rig = try await rig(.gamepad)
        #expect(!rig.mark([]))
        #expect(rig.mark([.leftGrip, .rightGrip]))
        #expect(!rig.mark([.rightGrip, .leftGrip]))
        #expect(rig.mark([.cross]))
        #expect(rig.node.childNodes.compactMap(\.name).filter { $0.hasPrefix("Callout_") } == ["Callout_cross"])
        #expect(try await !self.rig(.console).mark([.cross]))
    }

    /// Off means dark: neither the guides nor the light on the panels may stay lit.
    @Test func theConsolesLightsFollowTheLamp() async throws {
        let rig = try await rig(.console)
        for name in ["Status_light_L", "Status_light_R", "Status_glow_L", "Status_glow_R", "Status_dot"] {
            let material = try #require(rig.node.childNode(withName: name, recursively: true)?.geometry?.firstMaterial, "\(name)")
            rig.light(.amber)
            #expect(material.emission.intensity > 0)
            let amber = try #require(material.emission.contents as? NSColor)
            #expect(amber.redComponent > amber.blueComponent)
            rig.light(.off)
            #expect(material.emission.intensity == 0)
        }
    }

    /// The same view of the pair as in the design: the console left of the middle, the controller right of it, both whole.
    @MainActor @Test func theHeroFitsItsFrame() async throws {
        let stage = try await HardwareStage.make(.hero, from: AppResourceFolder.url)
        let view = HardwareSceneView(stage: stage)
        view.frame = CGRect(origin: .zero, size: ConsolePicture.size)
        func bounds(_ rig: HardwareRig?) throws -> CGRect {
            let node = try #require(rig?.node), box = node.boundingBox
            var frame = CGRect.null
            for x in [box.min.x, box.max.x] { for y in [box.min.y, box.max.y] { for z in [box.min.z, box.max.z] {
                let point = view.projectPoint(node.convertPosition(SCNVector3(x, y, z), to: nil))
                frame = frame.union(CGRect(x: point.x, y: point.y, width: 0, height: 0))
            } } }
            return frame
        }
        let console = try bounds(stage.console), pad = try bounds(stage.gamepad), whole = view.bounds
        #expect(whole.contains(console) && whole.contains(pad))
        #expect(console.midX < whole.midX && pad.midX > whole.midX && pad.height < console.height / 2)
    }

    /// A still picture asks for no frames after it was shown.
    @MainActor @Test func anIdleHeroStaysStill() async throws {
        let view = HardwareSceneView(stage: try await HardwareStage.make(.hero, from: AppResourceFolder.url))
        view.setLamp(.blue)
        let frames = view.requestedFrames
        try await Task.sleep(for: .milliseconds(300))
        #expect(view.requestedFrames == frames && !view.rendersContinuously && !view.isPlaying)
    }

    /// A rate that doesn't divide the refresh makes SceneKit draw every refresh.
    @Test(arguments: [(30, 60, 30), (60, 60, 60), (30, 120, 30), (60, 120, 60), (30, 144, 28), (60, 144, 72), (60, 50, 60)])
    func theFrameRateDividesTheRefresh(target: Int, refresh: Int, rate: Int) {
        #expect(HardwareSceneView.frameRate(near: target, refresh: refresh) == rate)
    }

    @MainActor @Test func theFloorMirrorsEveryModel() async throws {
        for layout in [HardwareStage.Layout.hero, .gamepad] {
            let stage = try await HardwareStage.make(layout, from: AppResourceFolder.url)
            var real = 0, mirrored = 0
            stage.scene.rootNode.enumerateHierarchy { node, _ in
                // The shadows lie on the floor itself.
                guard node.geometry != nil, !(node.geometry is SCNPlane && node.parent === stage.scene.rootNode) else { return }
                let c = node.simdWorldTransform.columns
                let turned = simd_determinant(simd_float3x3(SIMD3(c.0.x, c.0.y, c.0.z), SIMD3(c.1.x, c.1.y, c.1.z), SIMD3(c.2.x, c.2.y, c.2.z))) < 0
                if turned { mirrored += 1 } else { real += 1 }
            }
            #expect(real > 0 && mirrored == real)
        }
    }

    /// However the controller is held, it stands on the floor and stays in the picture.
    @MainActor @Test func theTurnedControllerNeverSinksIntoTheFloor() async throws {
        let stage = try await HardwareStage.make(.gamepad, from: AppResourceFolder.url)
        let rest = stage.turntable.simdScale.x
        #expect(rest == 1 && stage.turntable.simdPosition.y < 0.003)
        let view = HardwareSceneView(stage: stage)
        view.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        // Every vertex, not the outline that the stage itself measures with.
        var vertices: [V3] = []
        HardwareStage.eachVertex(of: stage.turntable) { vertices.append($0) }
        #expect(vertices.count > 50_000)
        for axis in [V3(1, 0, 0), V3(0, 1, 0), V3(0, 0, 1), simd_normalize(V3(1, 0.4, 1))] {
            for step in -6...6 {
                stage.turn(to: slipRotation(axis, Float(step) * .pi / 6) * stage.restPose)
                let points = HardwareStage.surface(of: stage.turntable).map { stage.turntable.simdConvertPosition($0, to: nil) }
                let matrix = stage.turntable.simdTransform, up = V3(matrix.columns.0.y, matrix.columns.1.y, matrix.columns.2.y)
                var low = Float.infinity
                for vertex in vertices { low = min(low, simd_dot(vertex, up) + matrix.columns.3.y) }
                #expect(low > stage.floor - 0.001, "\(axis) \(step)")
                let top = try #require(points.map { CGFloat(view.projectPoint(SCNVector3($0)).y) }.max())
                #expect(top < 400, "\(axis) \(step): \(top)")
            }
        }
    }
}
