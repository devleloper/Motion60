// SPDX-License-Identifier: AGPL-3.0-only
// The console and controller models (Slipstream 3D Kit) and the scenes they stand in. SceneKit only: no app state
// and no input, so the scenes can be rendered offscreen in tests.
import AppKit
import SceneKit
import simd

typealias V3 = SIMD3<Float>

func slipRotation(_ axis: V3, _ radians: Float) -> simd_quatf { simd_quatf(angle: radians, axis: axis) }

enum HardwareKind: String, Sendable {
    case console = "Console", gamepad = "Gamepad"

    /// Nodes the app moves or lights. A file without them is not the kit's model.
    var requiredNodes: [String] {
        switch self {
        case .console: ["Shell_Left", "Shell_Right", "Shell_Left_Lower", "Shell_Right_Lower", "Crown", "Status_light_L", "Status_light_R", "Status_glow_L", "Status_glow_R", "Status_dot"]
        case .gamepad:
            ["Shell", "Touch", "Touch_light", "Cross", "Circle", "Square", "Triangle", "Dpad_Up", "Dpad_Down", "Dpad_Left", "Dpad_Right",
             "Cross_Core", "Circle_Core", "Square_Core", "Triangle_Core",
             "L1", "R1", "L2", "R2", "L_Stick", "R_Stick", "Create", "Options", "Home", "Mute"]
        }
    }
}

enum HardwareError: Error { case missingModel, unexpectedModel(missing: [String]) }

/// Reads each model from disk once, off the main thread. Rigs get their own copy of the nodes and materials.
actor HardwareLibrary {
    static let shared = HardwareLibrary()

    /// Loaded nodes are only copied after they were read.
    private struct Template: @unchecked Sendable { let root: SCNNode }
    private var tasks: [HardwareKind: Task<Template, Error>] = [:]

    func rig(_ kind: HardwareKind, from folder: URL?) async throws -> HardwareRig {
        let task = tasks[kind] ?? Task.detached(priority: .userInitiated) { try Self.load(kind, from: folder) }
        tasks[kind] = task
        do {
            return HardwareRig(kind: kind, template: try await task.value.root)
        } catch {
            tasks[kind] = nil
            throw error
        }
    }

    private static func load(_ kind: HardwareKind, from folder: URL?) throws -> Template {
        guard let url = folder?.appendingPathComponent("Models/\(kind.rawValue).usdz"), FileManager.default.fileExists(atPath: url.path)
        else { throw HardwareError.missingModel }
        let scene = try SCNScene(url: url, options: [.checkConsistency: false])
        let root = SCNNode()
        for child in scene.rootNode.childNodes { root.addChildNode(child) }
        var names = Set<String>()
        root.enumerateChildNodes { node, _ in if node.geometry != nil, let name = node.name { names.insert(name) } }
        let missing = kind.requiredNodes.filter { !names.contains($0) }
        guard missing.isEmpty else { throw HardwareError.unexpectedModel(missing: missing) }
        return Template(root: root)
    }
}

/// What the lights on the models show.
enum HardwareLamp: Equatable {
    case blue, white, amber, red, off

    /// The console's guides are a deeper blue than the controller's light bar.
    fileprivate var guide: NSColor { self == .blue ? NSColor(srgbRed: 0.01, green: 0.16, blue: 1, alpha: 1) : color }

    fileprivate var color: NSColor {
        switch self {
        case .blue: NSColor(srgbRed: 0.02, green: 0.33, blue: 1, alpha: 1)
        case .white: NSColor(srgbRed: 0.86, green: 0.93, blue: 1, alpha: 1)
        case .amber: NSColor(srgbRed: 1, green: 0.50, blue: 0.08, alpha: 1)
        case .red: NSColor(srgbRed: 1, green: 0.16, blue: 0.20, alpha: 1)
        case .off: .black
        }
    }
}

/// Buttons, sticks and triggers for the gamepad's nodes. Axes are -1...1 with +y up, triggers 0...1.
struct GamepadDrive: Equatable {
    /// Node names of the pressed buttons ("Cross", "Dpad_Up", "L1", "L3", "Touch"…).
    var pressed: Set<String> = []
    var leftStick = SIMD2<Float>.zero, rightStick = SIMD2<Float>.zero
    var leftTrigger: Float = 0, rightTrigger: Float = 0
    var touches: [SIMD2<Float>] = []

    static let buttons = ["Cross", "Circle", "Square", "Triangle", "Dpad_Up", "Dpad_Down", "Dpad_Left", "Dpad_Right",
                          "Touch", "Create", "Options", "Home", "Mute"]
}

/// One model with its named parts.
final class HardwareRig: @unchecked Sendable {
    private struct Part {
        let node: SCNNode
        let base: V3
        let material: SCNMaterial
        let emission: (contents: Any?, intensity: CGFloat)
    }

    let kind: HardwareKind
    let node: SCNNode
    private var parts: [String: Part] = [:]
    private var markers: [SCNNode] = []
    private var driven = GamepadDrive()
    private var lamp: HardwareLamp?
    /// What the light bar throws on the shell around it.
    private var spill: [SCNLight] = []

    fileprivate init(kind: HardwareKind, template: SCNNode) {
        self.kind = kind
        node = template.clone()
        node.enumerateChildNodes { child, _ in
            guard let geometry = child.geometry?.copy() as? SCNGeometry, let name = child.name,
                  let material = geometry.firstMaterial?.copy() as? SCNMaterial else { return }
            material.lightingModel = .physicallyBased
            geometry.materials = [material]
            child.geometry = geometry
            if kind == .console, name.hasPrefix("Shell") {
                material.diffuse.contents = NSColor(srgbRed: 0.88, green: 0.92, blue: 0.985, alpha: 1)
                material.metalness.contents = 0.035
                material.roughness.contents = 0.52
            }
            // The controller's finishes are its file's own. Their fine grain is tiled, and shimmers without mipmaps.
            for channel in [material.normal, material.roughness] where kind == .gamepad {
                channel.wrapS = .repeat
                channel.wrapT = .repeat
                channel.mipFilter = .linear
                channel.maxAnisotropy = 8
            }
            if ["Cross", "Circle", "Square", "Triangle"].contains(name) {
                // Clear caps over their marks.
                material.writesToDepthBuffer = false
                child.renderingOrder = 5
            }
            if name.hasSuffix("_Knurl") {
                // Fine teeth glitter at the size of the Home page.
                material.metalness.contents = 0
                material.roughness.contents = 0.8
            }
            // The black middle of the console is polished and mirrors the studio.
            if name == "Crown" { material.roughness.contents = 0.16 }
            if name == "Gap_floor" {
                // The scene casts no shadows, so the depth between the panels is painted.
                material.lightingModel = .constant
                material.diffuse.contents = NSColor(srgbRed: 0.004, green: 0.012, blue: 0.030, alpha: 1)
            }
            if !name.hasPrefix("Status_glow") { material.shaderModifiers = [.fragment: Self.mirrored] }
            self.parts[name] = Part(node: child, base: child.simdPosition, material: material,
                                    emission: (material.emission.contents, material.emission.intensity))
        }
        for name in ["Status_light_L", "Status_light_R"] { parts[name]?.material.shaderModifiers = [.surface: Self.fade, .fragment: Self.mirrored] }
        for name in ["Status_glow_L", "Status_glow_R"] {
            parts[name]?.material.shaderModifiers = [.fragment: Self.glow]
            parts[name]?.material.blendMode = .alpha
        }
        if kind == .gamepad {
            for x in [-0.0305, 0.0305] as [Float] {
                let light = SCNLight()
                light.type = .omni
                light.attenuationStartDistance = 0
                light.attenuationEndDistance = 0.022
                let source = SCNNode()
                source.light = light
                source.simdPosition = V3(x, 0.032, 0.030)
                node.addChildNode(source)
                spill.append(light)
            }
            for _ in 0..<2 {
                let sphere = SCNSphere(radius: 0.0024)
                sphere.firstMaterial?.lightingModel = .constant
                sphere.firstMaterial?.diffuse.contents = NSColor(srgbRed: 0.22, green: 0.52, blue: 1, alpha: 1)
                let marker = SCNNode(geometry: sphere)
                marker.isHidden = true
                node.addChildNode(marker)
                markers.append(marker)
            }
        }
    }

    func light(_ next: HardwareLamp) {
        guard next != lamp else { return }
        lamp = next
        for name in ["Touch_light", "Player_light", "Status_light_L", "Status_light_R", "Status_glow_L", "Status_glow_R", "Status_dot"] {
            guard let material = parts[name]?.material else { continue }
            let color = name.hasPrefix("Status") ? next.guide : next.color
            material.diffuse.contents = next == .off ? NSColor(white: 0.08, alpha: 1) : name.hasPrefix("Status") ? .black : color
            material.emission.contents = color
            material.emission.intensity = next == .off ? 0 : name.hasPrefix("Status") ? 1 : 1.25
        }
        for light in spill {
            light.color = next.color
            light.intensity = next == .off ? 0 : 0.00016
        }
    }

    /// The guides are brightest near the seam and fade out towards both ends.
    private static let fade = """
        float height = (scn_node.inverseModelViewTransform * float4(_surface.position, 1.0)).y;
        _surface.emission.rgb *= smoothstep(-0.055, -0.020, height) * (1.0 - smoothstep(-0.010, 0.053, height));
        """

    /// The polished floor's picture of the model: the same parts, turned over by a mirrored node, weaker with the distance
    /// from the floor. The model itself, whose transform keeps its handedness, is left as it is.
    private static let mirrored = """
        #pragma arguments
        float floorHeight;
        float floorFade;
        #pragma body
        float3x3 turned = float3x3(scn_node.modelTransform[0].xyz, scn_node.modelTransform[1].xyz, scn_node.modelTransform[2].xyz);
        if (determinant(turned) < 0.0) {
            float depth = floorHeight - (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).y;
            if (depth < 0.0) { discard_fragment(); }
            float left = 0.42 * pow(1.0 - smoothstep(0.0, floorFade, depth), 1.5);
            // The page is blended in display values and this colour is linear light.
            _output.color = float4(_output.color.rgb * pow(left, 2.2), _output.color.a * left);
        }
        """

    /// Where the floor is, in the scene's own height, and how far the reflection reaches.
    func stand(onFloorAt height: Float, fade: Float) {
        for part in parts.values {
            part.material.setValue(NSNumber(value: height), forKey: "floorHeight")
            part.material.setValue(NSNumber(value: fade), forKey: "floorFade")
        }
    }

    /// The light on the inside of a panel: deepest at the core, gone at the panel's front edge and towards its ends.
    private static let glow = """
        #pragma transparent
        #pragma body
        float3 place = (scn_node.inverseModelViewTransform * float4(_surface.position, 1.0)).xyz;
        float along = smoothstep(-0.080, -0.030, place.y) * (1.0 - smoothstep(0.016, 0.082, place.y));
        float across = 1.0 - smoothstep(0.0095, 0.0166, place.z);
        float3 light = _surface.emission.rgb;
        float cover = along * across * step(0.001, light.r + light.g + light.b);
        _output.color = float4(light * mix(1.0, 0.45, smoothstep(-0.040, 0.040, place.y)) * cover, cover);
        """

    /// Moves the parts to `next`. True when anything changed, so an idle controller costs no frame.
    @discardableResult
    func drive(_ next: GamepadDrive) -> Bool {
        guard kind == .gamepad, next != driven else { return false }
        driven = next
        func value(_ name: String) -> Float { next.pressed.contains(name) ? 1 : 0 }
        // The D-pad is one rocker: its four caps tip together, and opposite directions cancel.
        let direction = SIMD2(value("Dpad_Right") - value("Dpad_Left"), value("Dpad_Up") - value("Dpad_Down"))
        let rocker = Self.tilt(direction / max(1, simd_length(direction)), by: 0.11)
        for name in GamepadDrive.buttons where name.hasPrefix("Dpad_") {
            place(name, .zero, rotation: rocker, glow: value(name))
            place(name + "_Mark", .zero, rotation: rocker)
        }
        for name in GamepadDrive.buttons where !name.hasPrefix("Dpad_") {
            let travel: Float = ["Touch", "Home", "Mute", "Create", "Options"].contains(name) ? 0.00065 : 0.00095
            let offset = V3(0, 0, -value(name) * travel)
            place(name, offset, glow: value(name))
            place(name + "_Mark", offset)
            place(name + "_Core", offset, glow: value(name))
            if name == "Home" { place("Home_Ring", offset, glow: value(name)) }
        }
        for (side, stick, trigger) in [("L", next.leftStick, next.leftTrigger), ("R", next.rightStick, next.rightTrigger)] {
            let shoulder = value(side + "1"), click = value(side + "3")
            place(side + "1", V3(0, -0.0014 * shoulder, 0), glow: shoulder)
            let pull = slipRotation(V3(1, 0, 0), -0.29 * min(1, max(0, trigger)))
            place(side + "2", .zero, rotation: pull, glow: trigger)
            place(side + "2_Ribs", .zero, rotation: pull)
            let tilt = Self.tilt(stick, by: 0.34)
            let push = V3(0, 0, -click * 0.00165)
            place(side + "_Stick", push, rotation: tilt, glow: click)
            place(side + "_Knurl", push, rotation: tilt)
            place(side + "_Bezel", .zero, glow: max(click, min(1, simd_length(stick))))
        }
        for (index, marker) in markers.enumerated() {
            marker.isHidden = index >= next.touches.count
            guard !marker.isHidden else { continue }
            let x = next.touches[index].x * 0.022, y = 0.0325 + 0.0115 * next.touches[index].y
            marker.simdPosition = V3(x, y, 0.023 - 1.12 * x * x - 4.2 * (y - 0.03) * (y - 0.03))
        }
        return true
    }

    /// Leans towards `direction`, whose length is the share of the full angle.
    private static func tilt(_ direction: SIMD2<Float>, by angle: Float) -> simd_quatf {
        let length = simd_length(direction)
        guard length > 0 else { return simd_quatf(angle: 0, axis: V3(1, 0, 0)) }
        return slipRotation(V3(-direction.y, direction.x, 0) / length, min(1, length) * angle)
    }

    /// Position of a part, for the tests.
    func offset(of name: String) -> V3? { parts[name].map { $0.node.simdPosition - $0.base } }
    func rotation(of name: String) -> simd_quatf? { parts[name]?.node.simdOrientation }

    private func place(_ name: String, _ offset: V3, rotation: simd_quatf = simd_quatf(angle: 0, axis: V3(1, 0, 0)), glow: Float = 0) {
        guard let part = parts[name] else { return }
        part.node.simdPosition = part.base + offset
        part.node.simdOrientation = rotation
        if glow > 0 {
            part.material.emission.contents = NSColor(srgbRed: 0.06, green: 0.49, blue: 1, alpha: 1)
            part.material.emission.intensity = CGFloat(min(1, glow)) * 0.45
        } else {
            part.material.emission.contents = part.emission.contents
            part.material.emission.intensity = part.emission.intensity
        }
    }
}

/// A lit scene with a camera. `turntable` is what a drag or the controller's motion rotates.
final class HardwareStage: @unchecked Sendable {
    enum Layout: Sendable { case hero, gamepad }

    let layout: Layout
    let scene = SCNScene()
    let camera = SCNNode()
    let turntable = SCNNode()
    /// The light for a light page. The stage owns it, so that every view of the stage agrees on it.
    @MainActor private(set) lazy var daylight = HardwareDaylight(stage: self)
    private(set) var console: HardwareRig?
    private(set) var gamepad: HardwareRig?
    /// The model in the floor. It shares the geometry and materials, so every light shows there too.
    private let reflection = SCNNode()
    /// Points of the Controller page's model, for its lowest and highest one in any pose.
    private var surface: [V3] = []
    /// The shadows under the left and the right half of the Controller page's model.
    private let shadows = [SCNNode(), SCNNode()]
    /// The Home page's controller and its reflection, which hover together.
    private var hovering: [SCNNode] = []
    /// The view the design was drawn from.
    let restPose: simd_quatf
    /// What the pair turns around, from the middle of the console's stand. The floor is at zero.
    private static let heroCentre = V3(0.06, 0.17, 0.03)

    private init(layout: Layout) {
        self.layout = layout
        restPose = switch layout {
        case .hero: simd_quatf(angle: 0, axis: V3(0, 1, 0))
        case .gamepad: slipRotation(V3(1, 0, 0), -0.10)
        }
        scene.background.contents = NSColor.clear
        scene.rootNode.addChildNode(turntable)
        turntable.simdOrientation = restPose
        configureCamera()
        configureLights()
    }

    static func make(_ layout: Layout, from folder: URL?) async throws -> HardwareStage {
        let stage = HardwareStage(layout: layout)
        if layout == .hero {
            let rig = try await HardwareLibrary.shared.rig(.console, from: folder)
            rig.node.simdPosition = -heroCentre
            rig.node.simdOrientation = slipRotation(V3(0, 1, 0), 0.816)
            stage.turntable.addChildNode(rig.node)
            stage.console = rig
        }
        let pad = try await HardwareLibrary.shared.rig(.gamepad, from: folder)
        if layout == .hero {
            pad.node.simdPosition = V3(0.1655, 0.0585, 0.110) - heroCentre
            pad.node.simdOrientation = slipRotation(V3(0, 1, 0), -0.13) * slipRotation(V3(1, 0, 0), -0.02)
            pad.node.simdScale = V3(repeating: 1.02)
        }
        stage.turntable.addChildNode(pad.node)
        stage.gamepad = pad
        stage.addReflection()
        return stage
    }

    /// The polished floor, in the scene's height.
    var floor: Float { layout == .hero ? -Self.heroCentre.y : -0.0568 }
    /// What the picture shows above the floor of the Controller page.
    private static let room: Float = 0.118

    private func addReflection() {
        if layout == .gamepad {
            surface = Self.surface(of: turntable)
            addShadows()
        }
        let mirror = SCNNode()
        mirror.simdScale = V3(1, -1, 1)
        mirror.simdPosition = V3(0, 2 * floor, 0)
        for child in turntable.childNodes {
            let copy = child.clone()
            // Lights inside a model would light it twice, and the soft glow has no edge to mirror.
            copy.enumerateHierarchy { node, _ in
                node.light = nil
                if node.name?.hasPrefix("Status_glow") == true { node.isHidden = true }
                if layout == .gamepad { node.renderingOrder = -20 }
            }
            reflection.addChildNode(copy)
        }
        mirror.addChildNode(reflection)
        // A drag on the Home page walks around the pair, floor and all. The Controller page's model turns in the air.
        (layout == .hero ? turntable : scene.rootNode).addChildNode(mirror)
        for rig in [console, gamepad].compactMap({ $0 }) { rig.stand(onFloorAt: floor, fade: layout == .hero ? 0.045 : 0.026) }
        if layout == .hero, let pad = turntable.childNodes.dropFirst().first, let copy = reflection.childNodes.last { hovering = [pad, copy] }
        turn(to: restPose)
    }

    func turn(to pose: simd_quatf) {
        turntable.simdOrientation = pose
        guard layout == .gamepad else { return }
        // Turned, the model reaches lower than at rest: it rises, so it always stands on the floor, and steps back when it would leave the picture.
        let up = pose.inverse.act(V3(0, 1, 0))
        var low = Float.infinity, high = -Float.infinity
        for point in surface {
            let height = simd_dot(point, up)
            low = min(low, height)
            high = max(high, height)
        }
        guard low < high else { return }
        let scale = min(1, Self.room / (high - low)), lift = max(0, floor - low * scale)
        for node in [turntable, reflection] {
            node.simdOrientation = pose
            node.simdScale = V3(repeating: scale)
            node.simdPosition.y = lift
        }
        castShadows(from: pose, scale: scale, lift: lift)
    }

    private func addShadows() {
        for node in shadows {
            let plane = SCNPlane(width: 0.052, height: 0.052), material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = Self.softSpot
            material.writesToDepthBuffer = false
            plane.materials = [material]
            node.geometry = plane
            node.simdOrientation = slipRotation(V3(1, 0, 0), -.pi / 2)
            // Over the reflection, under the model.
            node.renderingOrder = -10
            scene.rootNode.addChildNode(node)
        }
    }

    /// Each half's lowest point casts one, fainter as it rises from the floor.
    private func castShadows(from pose: simd_quatf, scale: Float, lift: Float) {
        // The model's own halves, whichever way they point.
        var halves: [[V3]] = [[], []]
        for point in surface { halves[point.x < 0 ? 0 : 1].append(pose.act(point) * scale) }
        for (node, points) in zip(shadows, halves) {
            guard let low = points.map(\.y).min() else { continue }
            // Every point near the floor counts, so that the shadow glides instead of jumping between two equally low ones.
            var sum = V3.zero, weights: Float = 0
            for point in points {
                let weight = exp((low - point.y) / 0.003)
                sum += point * weight
                weights += weight
            }
            let height = max(0, low + lift - floor)
            node.simdPosition = V3(sum.x / weights, floor, sum.z / weights)
            node.opacity = CGFloat(0.8 * exp(-height / 0.012))
        }
    }

    private static let softSpot = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { rect in
        let colors = (0...8).map { step in
            let t = Double(step) / 8
            return NSColor(srgbRed: 0.01, green: 0.04, blue: 0.13, alpha: (exp(-4.5 * t * t) - exp(-4.5)) / (1 - exp(-4.5)))
        }
        NSGradient(colors: colors)?.draw(in: NSBezierPath(ovalIn: rect), relativeCenterPosition: .zero)
        return true
    }

    /// The outermost point in each of many directions from the middle.
    static func surface(of root: SCNNode) -> [V3] {
        var farthest: [Int: (distance: Float, point: V3)] = [:]
        eachVertex(of: root) { point in
            let distance = simd_length(point)
            guard distance > 0 else { return }
            let key = Int((atan2(point.z, point.x) + .pi) * 14) * 100 + Int(acos(max(-1, min(1, point.y / distance))) * 14)
            if distance > farthest[key]?.distance ?? 0 { farthest[key] = (distance, point) }
        }
        return farthest.values.map(\.point)
    }

    static func eachVertex(of root: SCNNode, _ body: (V3) -> Void) {
        root.enumerateHierarchy { node, _ in
            // Glows, callouts and the nameless touch marks aren't part of its body.
            guard let name = node.name, !name.hasPrefix("Status_glow"), !name.hasPrefix("Callout_"), let source = node.geometry?.sources(for: .vertex).first,
                  source.usesFloatComponents, source.bytesPerComponent == 4, source.componentsPerVector >= 3 else { return }
            let transform = node.simdConvertTransform(matrix_identity_float4x4, to: root)
            source.data.withUnsafeBytes { bytes in
                for index in 0..<source.vectorCount {
                    let at = source.dataOffset + index * source.dataStride
                    func value(_ i: Int) -> Float { bytes.loadUnaligned(fromByteOffset: at + i * 4, as: Float.self) }
                    let moved = transform * SIMD4(value(0), value(1), value(2), 1)
                    body(V3(moved.x, moved.y, moved.z))
                }
            }
        }
    }

    /// Lifts the Home page's controller off the floor, in metres.
    func hover(_ height: Float) {
        for node in hovering { node.simdPosition.y = 0.0585 - Self.heroCentre.y + height }
    }

    func light(_ lamp: HardwareLamp) {
        console?.light(lamp)
        gamepad?.light(lamp == .off ? .off : .blue)
    }

    private func configureCamera() {
        let lens = SCNCamera()
        lens.projectionDirection = .vertical
        lens.zNear = 0.015
        lens.zFar = 5
        lens.wantsHDR = true
        lens.wantsExposureAdaptation = false
        lens.bloomThreshold = 1.1
        lens.bloomIntensity = 0.22
        lens.bloomBlurRadius = 5
        // At the hero's size it only leaves dots along the outlines.
        lens.screenSpaceAmbientOcclusionIntensity = layout == .gamepad ? 0.7 : 0
        lens.screenSpaceAmbientOcclusionRadius = 0.005
        lens.screenSpaceAmbientOcclusionBias = 0.0002
        // The hero's lens stands low and close, as in the design's picture; it was solved from the console's outline there.
        lens.fieldOfView = layout == .hero ? 32.67 : 22
        camera.camera = lens
        switch layout {
        case .hero:
            camera.simdPosition = V3(0.0573, 0.0964, 0.8283) - Self.heroCentre
            camera.simdOrientation = slipRotation(V3(1, 0, 0), 0.083)
        case .gamepad:
            camera.simdPosition = V3(0, -0.0016, 0.393)
        }
        scene.rootNode.addChildNode(camera)
    }

    /// A studio: a soft box overhead and left, falling to midnight blue at the floor. It gives the shell its
    /// gradients and the black parts their highlights.
    private static let studio: NSImage = NSImage(size: NSSize(width: 1024, height: 512), flipped: false) { rect in
        NSGradient(colors: [NSColor(srgbRed: 0.010, green: 0.022, blue: 0.060, alpha: 1), NSColor(srgbRed: 0.05, green: 0.09, blue: 0.20, alpha: 1),
                            NSColor(srgbRed: 0.42, green: 0.50, blue: 0.66, alpha: 1)])?.draw(in: rect, angle: 90)
        NSGradient(colors: [NSColor(white: 1, alpha: 1), NSColor(white: 1, alpha: 0)])?
            .draw(in: NSBezierPath(ovalIn: NSRect(x: 56, y: 248, width: 384, height: 232)), relativeCenterPosition: .zero)
        // Tall lamps with crisp edges: what polished parts show as they turn.
        for (x, width, color) in [(300.0, 26.0, NSColor(white: 1, alpha: 0.9)), (560, 14, NSColor(srgbRed: 0.55, green: 0.76, blue: 1, alpha: 0.8)),
                                  (780, 34, NSColor(srgbRed: 0.30, green: 0.58, blue: 1, alpha: 0.7))] {
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: 190, width: width, height: 230), xRadius: 7, yRadius: 7).fill()
        }
        return true
    }

    /// Soft key from the upper left, cool fill, and a sapphire rim from behind that separates the shell from the page.
    private func configureLights() {
        func add(_ type: SCNLight.LightType, _ color: NSColor, _ intensity: CGFloat, from position: V3) {
            let light = SCNLight()
            light.type = type
            light.color = color
            light.intensity = intensity
            let node = SCNNode()
            node.light = light
            node.simdPosition = position
            node.simdLook(at: .zero)
            scene.rootNode.addChildNode(node)
        }
        scene.lightingEnvironment.contents = Self.studio
        scene.lightingEnvironment.intensity = layout == .hero ? 0.55 : 0.42
        add(.ambient, NSColor(srgbRed: 0.78, green: 0.89, blue: 1, alpha: 1), 110, from: V3(0, 1, 0))
        add(.directional, NSColor(srgbRed: 1, green: 0.99, blue: 0.97, alpha: 1), layout == .hero ? 270 : 90, from: V3(-0.70, 0.95, 0.80))
        add(.directional, NSColor(srgbRed: 0.42, green: 0.72, blue: 1, alpha: 1), 130, from: V3(0.92, 0.4, 0.3))
        add(.directional, NSColor(srgbRed: 0.12, green: 0.46, blue: 1, alpha: 1), layout == .hero ? 380 : 700, from: V3(0.5, 0.15, -1.2))
        add(.directional, NSColor(srgbRed: 0.22, green: 0.55, blue: 1, alpha: 1), layout == .hero ? 320 : 600, from: V3(-0.6, 0.25, -1.2))
        // Lamps close by, so that the light falls off: on the left of the console's big side and above the controller.
        let lamps: [(V3, CGFloat)] = layout == .hero ? [(V3(-0.50, 0.10, -0.04), 0.27), (V3(0.10, 0.04, 0.34), 0.055)] : [(V3(0, 0.14, 0.17), 0.040)]
        for (position, intensity) in lamps {
            let lamp = SCNLight()
            lamp.type = .omni
            lamp.color = NSColor(srgbRed: 1, green: 0.99, blue: 0.96, alpha: 1)
            lamp.intensity = intensity
            lamp.attenuationStartDistance = 0.1
            lamp.attenuationEndDistance = 1.0
            lamp.attenuationFalloffExponent = 1.4
            let source = SCNNode()
            source.light = lamp
            source.simdPosition = position
            scene.rootNode.addChildNode(source)
        }
    }
}
