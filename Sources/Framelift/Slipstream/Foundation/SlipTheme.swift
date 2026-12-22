// SPDX-License-Identifier: AGPL-3.0-only
// Slipstream's design tokens (Figma "Slipstream" v2, pages 02–04). Views take colours, sizes and timings from here.
import AppKit
import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: opacity)
    }
}

extension Color {
    /// A colour with a dark and a light value. It follows the appearance of the view that draws it.
    init(dark: UInt32, light: UInt32, darkOpacity: Double = 1, lightOpacity: Double = 1) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(Color(hex: isDark ? dark : light, opacity: isDark ? darkOpacity : lightOpacity))
        })
    }
}

enum Slip {
    /// Dark is the design's own palette; light is its daylight counterpart. Text keeps at least 4.5:1 on the page.
    enum Palette {
        /// The page.
        static let ink = Color(dark: 0x050B17, light: 0xF4F8FF)
        static let base = Color(dark: 0x071224, light: 0xFFFFFF)
        /// The sidebar's tint over its material.
        static let sidebar = Color(dark: 0x4C8DFF, light: 0xFFFFFF, darkOpacity: 0.10, lightOpacity: 0.45)
        /// Segmented controls, pills and pop-up panels.
        static let shade = Color(dark: 0x0B1930, light: 0xE6EEFA)
        static let panel = Color(dark: 0x0E2040, light: 0xD3E0F3)
        /// Secondary buttons, help cards and vertical rules.
        static let raised = Color(dark: 0x122747, light: 0xDEE8F7)
        /// What is hovered, pressed or chosen on a raised surface.
        static let lifted = Color(dark: 0x183862, light: 0xCBDAF0)
        /// The selected segment.
        static let selected = Color(dark: 0x2A5EAE, light: 0xFFFFFF)
        /// The selected item of the sidebar and of lists.
        static let chosen = Color(dark: 0x3985FF, light: 0x246BFD, darkOpacity: 0.34, lightOpacity: 0.15)
        /// A group of rows on the page.
        static let card = Color(dark: 0xFFFFFF, light: 0xFFFFFF, darkOpacity: 0.055, lightOpacity: 0.55)
        /// The empty part of sliders and switches.
        static let track = Color(dark: 0x183862, light: 0x7A90B4)
        /// The empty part of the glass switches and sliders.
        static let off = Color(dark: 0xFFFFFF, light: 0x1C2B45, darkOpacity: 0.26, lightOpacity: 0.34)
        static let blue = Color(hex: 0x246BFD)
        /// The glass of the blue buttons.
        static let sapphire = Color(dark: 0x2E78FF, light: 0x1A56DC)
        static let active = Color(dark: 0x3985FF, light: 0x246BFD)
        /// The brand mark and the setup's progress.
        static let light = Color(dark: 0x61A5FF, light: 0x1D63EA)
        /// Links, captions, measured values and the focus ring.
        static let ice = Color(dark: 0x8EC1FF, light: 0x1556C8)
        static let sky = Color(dark: 0xB7D9FF, light: 0x0F429E)
        /// The outline of buttons and panels.
        static let border = Color(dark: 0xB7D9FF, light: 0x6E8FC6)
        /// Primary text: white, or navy on a light page.
        static let white = Color(dark: 0xF2F7FF, light: 0x0A1B36)
        /// Text and marks on a blue or red fill, in both appearances.
        static let onAccent = Color(hex: 0xF2F7FF)
        /// Secondary text.
        static let sub = Color(dark: 0xA4B8D4, light: 0x415673)
        static let muted = Color(dark: 0x849ABA, light: 0x4F6280)
        static let green = Color(dark: 0x52D9A0, light: 0x08704C)
        static let gold = Color(dark: 0xF1B965, light: 0x855300)
        static let red = Color(dark: 0xFF707C, light: 0xC0253A)
        /// Shading over pictures.
        static let black = Color(hex: 0x010715)
        /// The hairline between rows: a neutral grey.
        static let line = Color(dark: 0xFFFFFF, light: 0x000000, darkOpacity: 0.20, lightOpacity: 0.17)
        /// The Play button while it disconnects or retries.
        static let dangerFill = Color(dark: 0x522332, light: 0xB32D49)
        /// The button that confirms something destructive.
        static let dangerStrong = Color(hex: 0xB32D49)
    }

    enum Radius {
        static let segment: CGFloat = 8, control: CGFloat = 10, button: CGFloat = 12, card: CGFloat = 15
        static let toolbar: CGFloat = 19, panel: CGFloat = 20
    }

    enum Size {
        static let window = CGSize(width: 1040, height: 680)
        static let minimum = CGSize(width: 820, height: 560)
        static let sidebar: CGFloat = 220
        /// The window buttons sit in its middle.
        static let iconRail: CGFloat = 96
        /// Narrower windows show the sidebar as icons only.
        static let compactBelow: CGFloat = 920
    }

    enum Motion {
        /// Hover, press and switches.
        static let press = Animation.easeOut(duration: 0.13)
        static let selection = Animation.easeInOut(duration: 0.23)
        /// Panels and screens.
        static let panel = Animation.smooth(duration: 0.32)
        /// Entering the game.
        static let entrance = Animation.smooth(duration: 0.42)
        static let reduced = Animation.easeInOut(duration: 0.10)

        static func resolved(_ animation: Animation, reduce: Bool) -> Animation { reduce ? reduced : animation }

        /// One page after another: the old one leaves at once, so their texts never show through each other.
        static var page: AnyTransition { .asymmetric(insertion: .opacity, removal: .identity) }
    }

    /// What a disabled control fades to.
    static let disabledOpacity = 0.47

    /// SF Pro at the design's sizes. Small SF Pro is heavier than the design's Inter: its Regular matches Inter's Medium.
    static func font(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight == .medium && size <= 16 ? .regular : weight)
    }
}

extension View {
    /// The design's text: size, weight and a colour token. SF Pro's own spacing gives Inter's -2% widths.
    func slipText(_ size: CGFloat, _ weight: Font.Weight = .medium, _ color: Color = Slip.Palette.white) -> some View {
        font(Slip.font(size, weight)).foregroundStyle(color)
    }
}

/// Files of the app's `SlipstreamAssets` folder.
enum SlipAssets {
    static let root = AppResourceFolder.url

    static func url(_ path: String) -> URL? {
        guard let url = root?.appendingPathComponent(path), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    @MainActor private static var images: [String: NSImage] = [:]

    @MainActor static func image(_ path: String) -> NSImage? {
        if let cached = images[path] { return cached }
        guard let url = url(path), let image = NSImage(contentsOf: url) else { return nil }
        images[path] = image
        return image
    }
}
