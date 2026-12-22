// SPDX-License-Identifier: AGPL-3.0-only
// Liquid Glass for the whole app. The page is solid, the sidebar shows the desktop through it, and the controls and
// panels are glass on them. Glass never lies on glass: what is inside a glass surface uses a plain translucent fill.
// macOS makes all of it opaque by itself under Reduce Transparency.
import AppKit
import SwiftUI

extension EnvironmentValues {
    /// True inside a glass surface. Controls there use a plain fill, because glass can't refract other glass.
    @Entry var slipOnGlass = false
}

/// Glass in `shape`, with a wash of `wash` between the glass and the content that keeps the text legible.
private struct SlipGlassSurface<S: InsettableShape>: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: S
    let wash: Color
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .environment(\.slipOnGlass, true)
            .background { shape.fill(wash.opacity(contrast == .increased ? 1 : opacity)) }
            .glassEffect(.regular, in: shape)
            .overlay { if contrast == .increased { shape.strokeBorder(Slip.Palette.border, lineWidth: 1).allowsHitTesting(false) } }
    }
}

/// A group of rows: a quiet pane on the page. It has no lens of its own, because its controls are the glass here.
private struct SlipCard: ViewModifier {
    @Environment(\.pixelLength) private var pixel
    @Environment(\.colorSchemeContrast) private var contrast
    let horizontal: CGFloat
    let vertical: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Slip.Radius.panel, style: .continuous)
        content.background {
            shape.fill(Slip.Palette.card)
                .overlay {
                    if contrast == .increased {
                        shape.strokeBorder(Slip.Palette.border, lineWidth: 1)
                    } else {
                        shape.strokeBorder(LinearGradient(colors: [Slip.Palette.line, Slip.Palette.line.opacity(0.35)], startPoint: .top, endPoint: .bottom), lineWidth: pixel)
                    }
                }
                .padding(.horizontal, -horizontal).padding(.vertical, -vertical)
        }
    }
}

/// The light along the edge of a glass control: a hairline that catches the light above, fades along the sides and
/// returns faintly below, with a soft glow inside it that gives the glass its thickness.
struct SlipGlassRim<S: InsettableShape>: View {
    @Environment(\.pixelLength) private var pixel
    let shape: S
    var strength = 1.0

    var body: some View {
        // One pixel of a standard display is twice as wide as one of a Retina display.
        let light = strength * (pixel < 1 ? 1 : 0.6)
        ZStack {
            shape.strokeBorder(Self.gradient([(0.26 * light, 0), (0, 0.4), (0, 0.75), (0.09 * light, 1)]), lineWidth: 2.5)
                .blur(radius: 1.2).clipShape(shape)
            shape.strokeBorder(Self.gradient([(0.66 * light, 0), (0.12 * light, 0.32), (0.03 * light, 0.65), (0.26 * light, 1)]), lineWidth: pixel)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private static func gradient(_ stops: [(opacity: Double, location: Double)]) -> LinearGradient {
        LinearGradient(stops: stops.map { .init(color: .white.opacity($0.opacity), location: $0.location) },
                       startPoint: .top, endPoint: .bottom)
    }
}

/// Coloured glass: the blue and the red buttons. The fill under the lens keeps the title legible on any page.
struct SlipTintedGlass<S: InsettableShape>: ViewModifier {
    @Environment(\.pixelLength) private var pixel
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    let shape: S
    let tint: Color
    var brightness = 0.0

    func body(content: Content) -> some View {
        content
            .background { shape.fill(tint.opacity(contrast == .increased ? 1 : scheme == .light ? 0.92 : 0.74)).brightness(brightness - (contrast == .increased && scheme == .dark ? 0.14 : 0)) }
            .glassEffect(.regular.tint(tint.opacity(0.85)).interactive(), in: shape)
            // On a light page the system draws a grey line around the glass; here the edge is the button's own colour.
            .overlay { if scheme == .light { shape.inset(by: -pixel).strokeBorder(tint, lineWidth: pixel).brightness(brightness).allowsHitTesting(false) } }
            .overlay { SlipGlassRim(shape: shape) }
    }
}

/// What is chosen in a list or the sidebar.
struct SlipSelection<S: InsettableShape>: ViewModifier {
    @Environment(\.slipOnGlass) private var onGlass
    @Environment(\.colorSchemeContrast) private var contrast
    let selected: Bool
    let shape: S

    func body(content: Content) -> some View {
        content.background {
            if selected {
                Group {
                    if onGlass { shape.fill(Slip.Palette.chosen) } else { shape.fill(Slip.Palette.chosen).glassEffect(.regular, in: shape) }
                }
                .overlay { SlipGlassRim(shape: shape, strength: 0.4) }
                .overlay { if contrast == .increased { shape.strokeBorder(Slip.Palette.ice, lineWidth: 1) } }
            }
        }
    }
}

/// The knob of switches and sliders: solid at rest, a clear lens while it is held.
struct SlipGlassKnob: View {
    @Environment(\.slipReduceMotion) private var reduceMotion
    let held: Bool

    var body: some View {
        Capsule().fill(Slip.Palette.onAccent.opacity(held ? 0.18 : 0.94)).frame(width: 27, height: 19)
            .glassEffect(.clear.interactive(), in: Capsule())
            .overlay { SlipGlassRim(shape: Capsule(), strength: held ? 1 : 0.6) }
            .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
            .scaleEffect(held && !reduceMotion ? 1.28 : 1)
            .slipAnimation(Slip.Motion.press, value: held)
    }
}

/// The fill of a control: interactive glass on a page, a plain fill inside a glass surface.
struct SlipControlFill<S: InsettableShape>: ViewModifier {
    @Environment(\.slipOnGlass) private var onGlass
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: S
    let fill: Color
    var enabled = true
    var interactive = true

    func body(content: Content) -> some View {
        if onGlass || !enabled || contrast == .increased {
            content.background(fill.opacity(onGlass && !interactive && contrast != .increased ? 0.6 : 1), in: shape)
        } else {
            content.background(fill.opacity(0.55), in: shape).glassEffect(.regular.interactive(interactive), in: shape)
        }
    }
}

/// The sidebar's own surface, the one see-through part of the window: the system's sidebar material over the desktop.
/// Over a running game the page around it is already glass, so only the tint is left.
struct SlipSidebarGlass: View {
    @Environment(\.slipOnGlass) private var onGlass
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            if !onGlass {
                SlipSidebarMaterial()
                // Keeps the text legible on any desktop.
                Slip.Palette.ink.opacity(contrast == .increased ? 1 : 0.42)
            }
            Slip.Palette.sidebar
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

private struct SlipSidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Gives an AppKit window the page's colour and the system's large corners.
@MainActor
enum SlipWindowChrome {
    static func apply(to window: NSWindow) {
        window.backgroundColor = NSColor(Slip.Palette.ink)
        window.titlebarSeparatorStyle = .none
        // macOS rounds windows with a unified toolbar more, and centres the window buttons in the taller bar.
        if window.toolbar == nil {
            let toolbar = NSToolbar()
            window.toolbar = toolbar
        }
        window.toolbarStyle = .unified
    }
}

extension View {
    /// The solid page of the main window.
    func slipPageBackground() -> some View { background { Slip.Palette.ink.ignoresSafeArea() } }

    /// A sheet: glass over the window it belongs to.
    func slipSheetGlass() -> some View {
        environment(\.slipOnGlass, true).background(Slip.Palette.shade.opacity(0.6)).presentationBackground(.regularMaterial)
    }

    /// A group of rows or controls on the page. The glass reaches a little past them, so they keep their place.
    func slipCard(horizontal: CGFloat = 14, vertical: CGFloat = 8) -> some View {
        modifier(SlipCard(horizontal: horizontal, vertical: vertical))
    }

    func slipGlass(_ shape: some InsettableShape, wash: Color = Slip.Palette.shade, opacity: Double = 0.6) -> some View {
        modifier(SlipGlassSurface(shape: shape, wash: wash, opacity: opacity))
    }

    /// The floating surface of menus and pop-ups.
    func slipPanel(radius: CGFloat = Slip.Radius.panel) -> some View {
        slipGlass(RoundedRectangle(cornerRadius: radius, style: .continuous), opacity: 0.72)
    }
}
