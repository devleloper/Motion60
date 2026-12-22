// SPDX-License-Identifier: AGPL-3.0-only
// The background of the disk image window, made of the app's own models and panes. scripts/gen_dmg_layout.py takes
// it from here and places the icons; the positions below and there belong together. See SlipShots.
import SwiftUI
import Testing
@testable import Framelift

@Suite(.enabled(if: SlipShots.folder != nil), .serialized)
@MainActor
struct SlipInstallerShots {
    /// Cut off by the script: the shot's window has its buttons there.
    static let cut = 40.0
    static let size = CGSize(width: 660, height: 500)
    static let icons = (app: 190.0, folder: 470.0, y: 316.0)

    @Test func background() async throws {
        try await SlipShots.take("Installer_Background", size: CGSize(width: Self.size.width, height: Self.size.height + Self.cut), wait: 2) {
            ZStack(alignment: .topLeading) {
                ZStack {
                    HardwareBackdrop(kind: .glow)
                    HardwareView(layout: .hero, allowsRotation: false)
                }
                .frame(width: 356, height: 236).position(x: Self.size.width / 2 + 6, y: 121)
                Color.clear.frame(width: 532 - 32, height: 180).slipCard(vertical: 0)
                    .position(x: Self.size.width / 2, y: Self.icons.y + 6)
                HStack(spacing: -22) {
                    ForEach([0.25, 0.55, 1], id: \.self) { SlipIconView(.next, size: 40).foregroundStyle(Slip.Palette.active.opacity($0)) }
                }
                .position(x: Self.size.width / 2, y: Self.icons.y)
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .padding(.top, Self.cut)
        }
    }
}
