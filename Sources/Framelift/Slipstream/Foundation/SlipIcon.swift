// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// The design's 24 pt line icons, exported from Figma as vectors and tinted with the foreground style.
enum SlipIcon: String, CaseIterable {
    case home = "Home", graphics = "Graphics", performance = "Performance", controller = "Controller"
    case profile = "Profile", settings = "Settings", play = "Play", frames = "Frames", upscale = "Upscale", network = "Network"
    case display = "Display", optimize = "Optimize", record = "Record", camera = "Camera"
    case power = "Power", sound = "Sound", mic = "Mic", check = "Check", next = "Next", back = "Back"
    case down = "Down", info = "Info", close = "Close", battery = "Battery", refresh = "Refresh", brand = "Brand"

    var path: String { "Icons/\(rawValue).svg" }
}

struct SlipIconView: View {
    let icon: SlipIcon
    var size: CGFloat = 20

    init(_ icon: SlipIcon, size: CGFloat = 20) {
        self.icon = icon
        self.size = size
    }

    var body: some View {
        Group {
            if let image = SlipAssets.image(icon.path) {
                Image(nsImage: image).renderingMode(.template).resizable().interpolation(.high)
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The Slipstream mark and name.
struct SlipBrand: View {
    var body: some View {
        HStack(spacing: 8) {
            SlipIconView(.brand, size: 28).foregroundStyle(Slip.Palette.light)
            Text(verbatim: "Slipstream").slipText(19, .bold)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Slipstream"))
    }
}
