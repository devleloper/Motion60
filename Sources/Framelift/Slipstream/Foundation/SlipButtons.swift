// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

extension EnvironmentValues {
    /// A panel lies over the page. Its controls are disabled, so neither Tab nor a click reaches them, but keep their look.
    @Entry var slipCovered = false
    var slipLooksEnabled: Bool { isEnabled || slipCovered }
}

/// Hover, press, focus and contrast handling shared by the design's button shapes.
struct SlipButtonChrome<Content: View>: View {
    @Environment(\.slipReduceMotion) private var reduceMotion
    @State private var hovering = false
    let pressed: Bool
    let content: (_ hovering: Bool, _ pressed: Bool) -> Content

    init(pressed: Bool, @ViewBuilder content: @escaping (_ hovering: Bool, _ pressed: Bool) -> Content) {
        self.pressed = pressed
        self.content = content
    }

    var body: some View {
        content(hovering, pressed)
            .scaleEffect(pressed && !reduceMotion ? 0.98 : 1)
            .onHover { hovering = $0 }
            .animation(Slip.Motion.resolved(Slip.Motion.press, reduce: reduceMotion), value: hovering)
            .animation(Slip.Motion.resolved(Slip.Motion.press, reduce: reduceMotion), value: pressed)
    }
}

/// The 3 pt ice ring drawn around the control the keyboard or a controller has selected. Pair with `.focusEffectDisabled()`.
/// Around a blue or red button it stands 5 pt off, or it wouldn't show.
struct SlipFocusRing<S: InsettableShape>: View {
    @Environment(\.isFocused) private var focused
    @Environment(\.padRole) private var role
    let shape: S
    /// The page's main button, where a controller starts.
    var isPrimary = false
    /// One step down (-1) or up (1), for a control that left and right change.
    var adjust: ((Double) -> Void)? = nil
    @State private var target = PadTarget()

    var body: some View {
        ZStack {
            PadAnchor(target: target, role: isPrimary && role == .standard ? .primary : role, adjust: adjust)
            if target.isFocused || (focused && !PadFocus.shared.isShown) { shape.strokeBorder(Slip.Palette.ice, lineWidth: 3) }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension View {
    /// Esc and a controller's circle button do this where no visible button has them.
    func slipEscape(_ action: @escaping () -> Void) -> some View {
        background {
            Button(L("Close"), action: action).keyboardShortcut(.cancelAction).opacity(0).focusable(false).accessibilityHidden(true)
        }
    }
}

// MARK: Play

/// The states of the design's "Play • Primary" component.
enum PlayButtonKind: Equatable {
    case play, wake, connecting, connected, resume, disconnect, failed

    var icon: SlipIcon {
        switch self {
        case .play, .wake, .resume: .play
        case .connecting, .failed: .refresh
        case .connected: .check
        case .disconnect: .power
        }
    }

    /// Only the states that wait for a press glow.
    fileprivate var glows: Bool { self == .play || self == .wake || self == .resume }
}

private struct PlayButtonStyle: ButtonStyle {
    @Environment(\.slipLooksEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    let kind: PlayButtonKind

    func makeBody(configuration: Configuration) -> some View {
        SlipButtonChrome(pressed: configuration.isPressed) { hovering, pressed in
            configuration.label
                .foregroundStyle(enabled ? Slip.Palette.onAccent : Slip.Palette.white)
                .frame(minWidth: 210, minHeight: 54, maxHeight: 54)
                .modifier(PlayFill(kind: kind, enabled: enabled, brightness: pressed ? -0.08 : hovering ? 0.07 : 0))
                .overlay { if contrast == .increased { Capsule().strokeBorder(Slip.Palette.white, lineWidth: 2) } }
                .overlay { SlipFocusRing(shape: Capsule(), isPrimary: true).padding(-5) }
                .contentShape(Capsule())
                .shadow(color: enabled && kind.glows && !pressed ? Color(hex: 0x176DFF, opacity: 0.34) : .clear, radius: 12, y: 6)
                .opacity(enabled ? 1 : Slip.disabledOpacity)
        }
    }
}

private struct PlayFill: ViewModifier {
    let kind: PlayButtonKind
    let enabled: Bool
    let brightness: Double

    func body(content: Content) -> some View {
        if enabled {
            content.modifier(SlipTintedGlass(shape: Capsule(), tint: kind == .disconnect || kind == .failed ? Slip.Palette.dangerFill : Slip.Palette.sapphire,
                                             brightness: brightness))
        } else {
            content.background(Slip.Palette.raised, in: Capsule())
        }
    }
}

/// The one primary session action.
struct PlayButton: View {
    let kind: PlayButtonKind
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                SlipIconView(kind.icon, size: 18)
                // The design's long titles, such as "Включить и играть", are smaller so the button keeps its width.
                Text(title).font(Slip.font(title.count > 14 ? 15 : 17, .semibold)).lineLimit(1)
            }
            .padding(.horizontal, 20)
        }
        .buttonStyle(PlayButtonStyle(kind: kind))
        .focusEffectDisabled()
    }
}

// MARK: Actions

/// What the primary and secondary buttons share: a 40 pt capsule, 15 pt semibold.
private struct SlipActionBody: View {
    @Environment(\.slipLooksEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    let label: ButtonStyleConfiguration.Label
    let tint: Color
    var brightness: Double = 0
    var isPrimary = false
    let minWidth: CGFloat
    let height: CGFloat

    private var shape: Capsule { Capsule() }

    var body: some View {
        label
            .font(Slip.font(15, .semibold)).foregroundStyle(enabled ? Slip.Palette.onAccent : Slip.Palette.white).lineLimit(1)
            .padding(.horizontal, 20)
            .frame(minWidth: minWidth, minHeight: height, maxHeight: height)
            .modifier(SlipActionFill(tint: tint, enabled: enabled, brightness: brightness))
            .overlay { if contrast == .increased { shape.strokeBorder(Slip.Palette.border, lineWidth: 2) } }
            .overlay { SlipFocusRing(shape: shape, isPrimary: isPrimary).padding(-5) }
            .contentShape(shape)
            .opacity(enabled ? 1 : Slip.disabledOpacity)
    }
}

private struct SlipActionFill: ViewModifier {
    let tint: Color
    let enabled: Bool
    let brightness: Double

    func body(content: Content) -> some View {
        if enabled {
            content.modifier(SlipTintedGlass(shape: Capsule(), tint: tint, brightness: brightness))
        } else {
            content.background(Slip.Palette.raised, in: Capsule())
        }
    }
}

/// The blue action of a page. An icon goes in front of the title at 17 pt, 8 pt apart.
struct SlipPrimaryButtonStyle: ButtonStyle {
    var minWidth: CGFloat = 194
    var height: CGFloat = 40

    func makeBody(configuration: Configuration) -> some View {
        SlipButtonChrome(pressed: configuration.isPressed) { hovering, pressed in
            SlipActionBody(label: configuration.label, tint: Slip.Palette.sapphire, brightness: pressed ? -0.08 : hovering ? 0.06 : 0,
                           isPrimary: true, minWidth: minWidth, height: height)
        }
    }
}

/// The quiet button beside or below it, and the red one that confirms something destructive.
struct SlipSecondaryButtonStyle: ButtonStyle {
    enum Role { case normal, danger }

    var role = Role.normal
    var minWidth: CGFloat = 0
    var height: CGFloat = 40

    func makeBody(configuration: Configuration) -> some View {
        SlipButtonChrome(pressed: configuration.isPressed) { hovering, pressed in
            switch role {
            case .normal:
                SlipQuietBody(label: configuration.label, fill: pressed ? Slip.Palette.panel : hovering ? Slip.Palette.lifted : Slip.Palette.raised,
                              minWidth: minWidth, height: height)
            case .danger:
                SlipActionBody(label: configuration.label, tint: Slip.Palette.dangerStrong, brightness: pressed ? -0.06 : hovering ? 0.05 : 0,
                               minWidth: minWidth, height: height)
            }
        }
    }
}

/// The quiet button: glass on a page, a plain fill inside a glass panel.
private struct SlipQuietBody: View {
    @Environment(\.slipLooksEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    let label: ButtonStyleConfiguration.Label
    let fill: Color
    let minWidth: CGFloat
    let height: CGFloat

    private var shape: Capsule { Capsule() }

    var body: some View {
        label
            .font(Slip.font(15, .semibold)).foregroundStyle(Slip.Palette.white).lineLimit(1)
            .padding(.horizontal, 20)
            .frame(minWidth: minWidth, minHeight: height, maxHeight: height)
            .modifier(SlipControlFill(shape: shape, fill: fill, enabled: enabled))
            .overlay { if contrast == .increased { shape.strokeBorder(Slip.Palette.border, lineWidth: 2) } }
            .overlay { SlipFocusRing(shape: shape) }
            .contentShape(shape)
            .opacity(enabled ? 1 : Slip.disabledOpacity)
    }
}

/// Text actions such as "Choose another profile".
struct SlipLinkButtonStyle: ButtonStyle {
    @Environment(\.slipLooksEnabled) private var enabled
    var size: CGFloat = 13

    func makeBody(configuration: Configuration) -> some View {
        SlipButtonChrome(pressed: configuration.isPressed) { hovering, _ in
            configuration.label
                .font(Slip.font(size))
                .foregroundStyle(!enabled ? Slip.Palette.muted : hovering ? Slip.Palette.sky : Slip.Palette.ice)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .overlay { SlipFocusRing(shape: RoundedRectangle(cornerRadius: 6)) }
                .contentShape(Rectangle())
        }
    }
}

/// An icon button; give it an accessibility label and `.help`.
struct SlipIconButtonStyle: ButtonStyle {
    @Environment(\.slipLooksEnabled) private var enabled
    var selected = false
    var size: CGFloat = 44
    /// The same as `size` unless given.
    var height: CGFloat? = nil
    var tint = Slip.Palette.white
    /// The icon while selected: ice for a white one unless given.
    var selectedTint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        SlipButtonChrome(pressed: configuration.isPressed) { hovering, pressed in
            configuration.label
                .foregroundStyle(!enabled ? Slip.Palette.muted.opacity(0.6)
                                 : selected ? selectedTint ?? (tint == Slip.Palette.white ? Slip.Palette.ice : tint) : tint)
                .frame(width: size, height: height ?? size)
                .background(selected || pressed ? Slip.Palette.lifted : hovering && enabled ? Slip.Palette.raised : .clear,
                            in: RoundedRectangle(cornerRadius: Slip.Radius.button, style: .continuous))
                .overlay { SlipFocusRing(shape: RoundedRectangle(cornerRadius: Slip.Radius.button, style: .continuous)) }
                .contentShape(Rectangle())
        }
    }
}

/// Rows and labels that act like buttons but keep their own look.
struct SlipPlainButtonStyle: ButtonStyle {
    @Environment(\.slipLooksEnabled) private var enabled
    var radius: CGFloat = Slip.Radius.control
    /// How far the highlight reaches past the label on both sides.
    var outset: CGFloat = 0

    func makeBody(configuration: Configuration) -> some View {
        SlipButtonChrome(pressed: configuration.isPressed) { hovering, pressed in
            configuration.label
                .background {
                    if enabled, hovering || pressed {
                        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Slip.Palette.white.opacity(pressed ? 0.09 : 0.055))
                            .padding(.horizontal, -outset)
                    }
                }
                .overlay { SlipFocusRing(shape: RoundedRectangle(cornerRadius: radius, style: .continuous)).padding(.horizontal, -outset) }
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : Slip.disabledOpacity)
        }
    }
}
