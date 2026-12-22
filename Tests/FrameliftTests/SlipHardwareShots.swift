// SPDX-License-Identifier: AGPL-3.0-only
// The 3D hardware by itself, where the Figma frames have it; see SlipShots.
import AppKit
import simd
import SwiftUI
import Testing
@testable import Framelift

@Suite(.enabled(if: SlipShots.folder != nil), .serialized)
@MainActor
struct SlipHardwareShots {
    private func console(_ name: String, _ lamp: HardwareLamp, dimmed: Bool = false, size: CGSize = Slip.Size.window, scale: Double = 1) async throws {
        try await SlipShots.take("Hardware_\(name)", size: size, wait: 2) {
            ConsolePicture(lamp: lamp, isDimmed: dimmed)
                .frame(width: ConsolePicture.size.width * scale, height: ConsolePicture.size.height * scale)
                .position(x: 202 + (size.width - 202) / 2 - 18, y: 45 + ConsolePicture.size.height * scale / 2)
        }
    }

    @Test func home() async throws {
        try await console("Home", .blue)
        try await console("Wake", .amber, dimmed: true)
        try await console("Offline", .off, dimmed: true)
        try await console("Failed", .red, dimmed: true)
        try await console("Home_small", .blue, size: Slip.Size.minimum, scale: 0.75)
        try await console("Home_large", .blue, size: CGSize(width: 1280, height: 800), scale: 1.3)
    }

    @Test func controller() async throws {
        for (name, callouts) in [("Vibration", [.leftGrip, .rightGrip]), ("Trigger", [.leftTrigger, .rightTrigger]), ("Touch", [.touchpad]),
                                 ("Mapping", [.cross, .circle, .square, .triangle])] as [(String, Set<GamepadCallout>)] {
            try await SlipShots.take("Hardware_\(name)", wait: 2) {
                ZStack {
                    HardwareBackdrop(kind: .glow)
                    HardwareView(layout: .gamepad, callouts: callouts)
                }
                .frame(width: 536, height: 355).position(x: 621, y: 267.5)
            }
        }
    }

    /// Held in ways that used to push the grips into the floor.
    @Test func turned() async throws {
        let poses = [V3(0, 0, 0), V3(-0.7, 0, 0), V3(0.7, 0, 0), V3(0, 0, 0.6), V3(0, 0, -1.57), V3(-0.5, 0.6, 0.4)]
        for (index, turn) in poses.enumerated() {
            let stage = try await HardwareStage.make(.gamepad, from: AppResourceFolder.url)
            let view = HardwareSceneView(stage: stage)
            view.frame = CGRect(x: 0, y: 0, width: 536, height: 355)
            view.setLamp(.blue)
            stage.turn(to: slipRotation(V3(0, 0, 1), turn.z) * slipRotation(V3(0, 1, 0), turn.y) * slipRotation(V3(1, 0, 0), turn.x) * stage.restPose)
            let tiff = try #require(view.snapshot().tiffRepresentation)
            let data = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
            let folder = try #require(SlipShots.folder)
            try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("Turned_\(index).png"))
        }
    }
}
