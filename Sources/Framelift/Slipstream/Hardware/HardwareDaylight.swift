// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SceneKit

/// The studio's light for a light page: a bright, even room without bloom or a strong blue rim. Turning it off
/// restores exactly the light the stage was built with.
@MainActor
final class HardwareDaylight {
    private unowned let stage: HardwareStage
    private let night: (room: Any?, roomIntensity: CGFloat, bloom: CGFloat)
    private let lights: [(light: SCNLight, intensity: CGFloat)]
    private(set) var isOn = false

    init(stage: HardwareStage) {
        self.stage = stage
        let room = stage.scene.lightingEnvironment
        night = (room.contents, room.intensity, stage.camera.camera?.bloomIntensity ?? 0)
        lights = stage.scene.rootNode.childNodes.compactMap(\.light).filter { $0.type == .directional }.map { ($0, $0.intensity) }
    }

    /// True when the picture has to be drawn again.
    func set(_ on: Bool) -> Bool {
        guard on != isOn else { return false }
        isOn = on
        stage.scene.lightingEnvironment.contents = on ? Self.room : night.room
        stage.scene.lightingEnvironment.intensity = on ? 0.45 : night.roomIntensity
        stage.camera.camera?.bloomIntensity = on ? 0 : night.bloom
        for (index, entry) in lights.enumerated() {
            // The key, the fill, then the rims from behind.
            entry.light.intensity = !on ? entry.intensity : index == 0 ? 120 : index == 1 ? entry.intensity : entry.intensity * 0.25
        }
        return true
    }

    private static let room = NSImage(size: NSSize(width: 256, height: 128), flipped: false) { rect in
        NSGradient(colors: [NSColor(srgbRed: 0.56, green: 0.66, blue: 0.82, alpha: 1), NSColor(srgbRed: 0.79, green: 0.85, blue: 0.94, alpha: 1), .white])?
            .draw(in: rect, angle: 90)
        NSGradient(colors: [NSColor(white: 1, alpha: 1), NSColor(white: 1, alpha: 0)])?
            .draw(in: NSBezierPath(ovalIn: NSRect(x: 14, y: 62, width: 96, height: 58)), relativeCenterPosition: .zero)
        return true
    }
}
