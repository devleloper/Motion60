// SPDX-License-Identifier: AGPL-3.0-only
// The rings that mark a part of the 3D controller. They live in the scene, so they stay on the part while the
// model turns, and a part facing away hides its ring.
import AppKit
import SceneKit

enum GamepadCallout: String, CaseIterable {
    case leftGrip, rightGrip, leftTrigger, rightTrigger, touchpad, cross, circle, square, triangle, create, home

    /// Metres in the model's space, just above the surface.
    var anchor: V3 {
        switch self {
        case .leftGrip: V3(-0.0458, -0.0235, 0.0135)
        case .rightGrip: V3(0.0458, -0.0235, 0.0135)
        case .leftTrigger: V3(-0.0385, 0.0475, 0.018)
        case .rightTrigger: V3(0.0385, 0.0475, 0.018)
        case .touchpad: V3(0, 0.0245, 0.0245)
        case .cross: V3(0.0494, 0.0097, 0.0232)
        case .circle: V3(0.0601, 0.0206, 0.0224)
        case .square: V3(0.0386, 0.0209, 0.0244)
        case .triangle: V3(0.0493, 0.0318, 0.0224)
        case .create: V3(-0.0366, 0.0378, 0.0218)
        case .home: V3(0, 0.0008, 0.0232)
        }
    }

    /// The grips' inner side, the triggers and the middle are black, everything else is white.
    fileprivate var isOnDark: Bool {
        switch self {
        case .leftGrip, .rightGrip, .leftTrigger, .rightTrigger, .home: true
        case .touchpad, .cross, .circle, .square, .triangle, .create: false
        }
    }

    fileprivate var nodeName: String { "Callout_" + rawValue }
}

extension HardwareRig {
    /// Shows a ring on exactly these parts. True when that changed the picture.
    @discardableResult
    func mark(_ callouts: Set<GamepadCallout>) -> Bool {
        guard kind == .gamepad else { return false }
        var changed = false
        for callout in GamepadCallout.allCases {
            let existing = node.childNode(withName: callout.nodeName, recursively: false)
            if callouts.contains(callout), existing == nil {
                node.addChildNode(Self.ring(callout))
                changed = true
            } else if !callouts.contains(callout), let existing {
                existing.removeFromParentNode()
                changed = true
            }
        }
        return changed
    }

    private static func ring(_ callout: GamepadCallout) -> SCNNode {
        let plane = SCNPlane(width: 0.0108, height: 0.0108)
        if let material = plane.firstMaterial {
            material.lightingModel = .constant
            material.diffuse.contents = callout.isOnDark ? darkRing : lightRing
            material.writesToDepthBuffer = false
            material.isDoubleSided = true
        }
        let node = SCNNode(geometry: plane)
        node.name = callout.nodeName
        node.simdPosition = callout.anchor
        node.renderingOrder = 10
        node.castsShadow = false
        node.constraints = [SCNBillboardConstraint()]
        return node
    }

    private static let darkRing = ringImage(fill: 0.22), lightRing = ringImage(fill: 0.48)

    /// 26 pt with a 10 pt dot in the design; drawn at 5x. The design's 46% needs two fills here: SceneKit blends in
    /// linear light, where the same blue comes out much brighter on black.
    private static func ringImage(fill: Double) -> NSImage { NSImage(size: NSSize(width: 130, height: 130), flipped: false) { rect in
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 3, dy: 3))
        NSColor(Slip.Palette.blue).withAlphaComponent(fill).setFill()
        ring.fill()
        NSColor(Slip.Palette.sky).withAlphaComponent(0.46).setStroke()
        ring.lineWidth = 5
        ring.stroke()
        NSColor(Slip.Palette.onAccent).setFill()
        NSBezierPath(ovalIn: rect.insetBy(dx: 40, dy: 40)).fill()
        return true
    } }
}
