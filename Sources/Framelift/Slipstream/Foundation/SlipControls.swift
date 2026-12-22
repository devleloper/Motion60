// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// A glass switch over a native Toggle, so keyboard, VoiceOver and bindings stay native.
struct SlipSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { configuration.label }
            .buttonStyle(SlipSwitchLook(isOn: configuration.isOn))
            .focusEffectDisabled()
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

private struct SlipSwitchLook: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.colorSchemeContrast) private var contrast
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        Capsule().fill(isOn ? Slip.Palette.active.opacity(0.85) : Slip.Palette.off)
            .glassEffect(.regular.tint(isOn ? Slip.Palette.active.opacity(0.6) : nil), in: Capsule())
            .overlay { SlipGlassRim(shape: Capsule(), strength: 0.6) }
            .overlay { if contrast == .increased { Capsule().strokeBorder(Slip.Palette.white, lineWidth: 1) } }
            .overlay(alignment: isOn ? .leading : .trailing) {
                if differentiate {
                    Text(verbatim: isOn ? "I" : "O").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(isOn ? Slip.Palette.onAccent : Slip.Palette.white).padding(.horizontal, 6)
                }
            }
            .overlay(alignment: isOn ? .trailing : .leading) { SlipGlassKnob(held: configuration.isPressed).padding(3) }
            .overlay { SlipFocusRing(shape: Capsule()).padding(-4) }
            .frame(width: 48, height: 25)
            .opacity(enabled ? 1 : Slip.disabledOpacity)
            .contentShape(Capsule())
            .slipAnimation(Slip.Motion.selection, value: isOn)
    }
}

/// The segmented control: one selected segment slides between equal cells. Arrow keys move the selection.
struct SlipSegmented<Value: Hashable>: View {
    struct Segment: Identifiable {
        let value: Value
        let title: String
        var help: String? = nil
        var enabled = true
        var id: Value { value }
    }

    let label: String
    let segments: [Segment]
    @Binding var selection: Value
    var height: CGFloat = 36
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(spacing: Self.gap) {
            ForEach(segments) { segment in
                let selected = segment.value == selection
                Button { selection = segment.value } label: {
                    Text(segment.title)
                        .slipText(14, .medium, selected ? Slip.Palette.white : Slip.Palette.sub)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .buttonStyle(SlipSegmentButtonStyle(selected: selected, available: segment.enabled))
                .focusEffectDisabled()
                .disabled(!segment.enabled)
                .help(segment.help ?? segment.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background { thumb }
        .padding(3)
        .frame(height: height)
        .modifier(SlipControlFill(shape: Capsule(), fill: Slip.Palette.shade, interactive: false))
        .opacity(enabled ? 1 : Slip.disabledOpacity)
        .slipAnimation(Slip.Motion.selection, value: selection)
        .onMoveCommand { direction in
            switch direction {
            case .left: move(-1)
            case .right: move(1)
            default: break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    /// One pane of glass that slides under the chosen title.
    private var thumb: some View {
        GeometryReader { proxy in
            if let index = segments.firstIndex(where: { $0.value == selection }) {
                let width = (proxy.size.width - Self.gap * CGFloat(segments.count - 1)) / CGFloat(segments.count)
                Capsule().fill(Slip.Palette.selected.opacity(0.8))
                    .glassEffect(.regular.tint(Slip.Palette.selected.opacity(0.5)), in: Capsule())
                    .overlay { SlipGlassRim(shape: Capsule(), strength: 0.6) }
                    .overlay { if contrast == .increased { Capsule().strokeBorder(Slip.Palette.ice, lineWidth: 1.5) } }
                    .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
                    .frame(width: max(0, width)).offset(x: (width + Self.gap) * CGFloat(index))
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private static var gap: CGFloat { 2 }

    private func move(_ step: Int) {
        guard let index = segments.firstIndex(where: { $0.value == selection }) else { return }
        var next = index + step
        while segments.indices.contains(next) {
            if segments[next].enabled { selection = segments[next].value; return }
            next += step
        }
    }
}

private struct SlipSegmentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    let selected: Bool
    /// False for a segment that can't be chosen: it gets the design's darker cell. A disabled control fades as a whole.
    let available: Bool
    private var shape: Capsule { Capsule() }

    func makeBody(configuration: Configuration) -> some View {
        SlipButtonChrome(pressed: configuration.isPressed) { hovering, _ in
            configuration.label
                .background {
                    if !available { shape.fill(Slip.Palette.base) } else if hovering, enabled, !selected { shape.fill(Slip.Palette.raised) }
                }
                .overlay { SlipFocusRing(shape: shape) }
                .contentShape(Rectangle())
        }
    }
}

/// The design's slider with its value beside it. VoiceOver gets a native one.
struct SlipSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let text: String
    /// The only values that can be chosen, in rising order; nil for every step of the range.
    var stops: [Double]? = nil
    /// The track's greatest length.
    var width: CGFloat = 225
    /// From the track's end to the value's; a longer text takes more.
    var valueWidth: CGFloat = 60
    var valueColor = Slip.Palette.ice

    var body: some View {
        HStack(spacing: 16) {
            SlipSliderTrack(fraction: (value - range.lowerBound) / (range.upperBound - range.lowerBound)) { fraction in
                set(range.lowerBound + fraction * (range.upperBound - range.lowerBound))
            } move: { move($0) }
                .frame(maxWidth: width)
            Text(text).slipText(15, .medium, valueColor).monospacedDigit().lineLimit(1)
                .frame(minWidth: valueWidth - 16, alignment: .trailing)
        }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: set), in: range) { Text(label) }
                .accessibilityValue(text)
                .accessibilityAdjustableAction { move($0 == .increment ? 1 : -1) }
        }
    }

    private func set(_ new: Double) {
        let snapped = stops?.min { abs($0 - new) < abs($1 - new) } ?? Self.snapped(new, in: range, step: step)
        if snapped != value { value = snapped }
    }

    /// One step up (1) or down (-1).
    private func move(_ direction: Double) {
        guard let stops else { return set(value + direction * step) }
        if let next = direction > 0 ? stops.first(where: { $0 > value }) : stops.last(where: { $0 < value }) { value = next }
    }

    static func snapped(_ value: Double, in range: ClosedRange<Double>, step: Double) -> Double {
        let steps = ((value - range.lowerBound) / step).rounded()
        return min(range.upperBound, max(range.lowerBound, range.lowerBound + steps * step))
    }
}

private struct SlipSliderTrack: View {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    @GestureState private var held = false
    /// Where on the knob the drag holds it, so that taking the knob doesn't move it.
    @State private var grip: CGFloat?
    let fraction: Double
    let drag: (Double) -> Void
    /// One step down (-1) or up (1), from the arrow keys.
    let move: (Double) -> Void

    private static let knob: CGFloat = 27

    var body: some View {
        GeometryReader { proxy in
            // The knob stays on the track at both ends.
            let travel = max(1, proxy.size.width - Self.knob), start = travel * min(1, max(0, fraction))
            ZStack(alignment: .leading) {
                Capsule().fill(Slip.Palette.off).frame(height: 6)
                    .overlay { if contrast == .increased { Capsule().strokeBorder(Slip.Palette.sub, lineWidth: 1) } }
                Capsule().fill(Slip.Palette.active).frame(width: start + Self.knob / 2, height: 6)
                SlipGlassKnob(held: held)
                    .overlay { SlipFocusRing(shape: Capsule(), adjust: move).padding(-5) }
                    .offset(x: start)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle().inset(by: -8))
            .gesture(DragGesture(minimumDistance: 0).updating($held) { _, held, _ in held = true }
                .onChanged { touch in
                    let from = touch.startLocation.x
                    let grip = grip ?? (from >= start && from <= start + Self.knob ? from - start : Self.knob / 2)
                    self.grip = grip
                    // A press on the knob changes nothing until it moves.
                    if touch.translation != .zero || grip == Self.knob / 2 { drag(min(1, max(0, (touch.location.x - grip) / travel))) }
                })
            .onChange(of: held) { if !held { grip = nil } }
        }
        .frame(height: 24)
        .opacity(enabled ? 1 : Slip.disabledOpacity)
        // Like a native slider: Tab reaches it when macOS moves the focus through every control.
        .focusable(enabled, interactions: .activate)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            switch direction {
            case .left, .down: move(-1)
            case .right, .up: move(1)
            default: break
            }
        }
    }
}

// MARK: Rows

extension EnvironmentValues {
    /// The card draws the lines, so its rows don't.
    @Entry var slipCardLines = false
}

extension ContainerValues {
    /// A row, which gets a line above it unless it is the card's first.
    @Entry var slipRow = false
}

/// The hairline between rows.
struct SlipLine: View {
    var body: some View { Rectangle().fill(Slip.Palette.line).frame(height: 1).accessibilityHidden(true) }
}

/// The rows of one card, with lines only between them.
struct SlipRows<Rows: View>: View {
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: rows) { all in
                // Not above a button or an error: they belong to what is before them.
                let lined = Set(zip(all, all.dropFirst()).filter { $1.containerValues.slipRow }.map { $0.0.id })
                ForEach(all) { row in
                    row.overlay(alignment: .bottom) { if lined.contains(row.id) { SlipLine() } }
                }
            }
        }
        .environment(\.slipCardLines, true)
    }
}

/// One line of a settings list: a title with an optional explanation button beside it, and the control on the right.
/// `height` includes the hairline below.
struct SlipRow<Trailing: View>: View {
    let title: String
    var help: SlipHelp? = nil
    var detail: String? = nil
    var height: CGFloat = 54
    @Environment(\.slipCardLines) private var cardLines
    @ViewBuilder let trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(title).slipText(15).lineLimit(2)
                        if let help { SlipHelpButton(help: help) }
                    }
                    if let detail {
                        Text(detail).slipText(13, .regular, Slip.Palette.sub).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                trailing
            }
            .padding(.vertical, detail == nil ? 0 : 8)
            .frame(minHeight: height - 1)
            SlipLine().opacity(cardLines ? 0 : 1)
        }
        .containerValue(\.slipRow, true)
    }
}

struct SlipToggleRow: View {
    let title: String
    var help: SlipHelp? = nil
    var detail: String? = nil
    var height: CGFloat = 54
    @Binding var isOn: Bool

    var body: some View {
        SlipRow(title: title, help: help, detail: detail, height: height) {
            Toggle(title, isOn: $isOn).toggleStyle(SlipSwitchStyle()).labelsHidden()
        }
    }
}

struct SlipValueRow: View {
    let title: String
    var help: SlipHelp? = nil
    var detail: String? = nil
    var height: CGFloat = 54
    let value: String

    var body: some View {
        SlipRow(title: title, help: help, detail: detail, height: height) {
            Text(value).slipText(15, .medium, Slip.Palette.sub).monospacedDigit().lineLimit(1).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A row whose value opens something: another screen or a sheet.
struct SlipActionRow: View {
    let title: String
    var detail: String? = nil
    var height: CGFloat = 54
    let value: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            SlipRow(title: title, detail: detail, height: height) { SlipDisclosureValue(value: value) }
        }
        .buttonStyle(SlipPlainButtonStyle(radius: 10, outset: 10))
        .focusEffectDisabled()
        .containerValue(\.slipRow, true)
    }
}

/// A row whose value is chosen from a native menu.
struct SlipMenuRow<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        var enabled = true
        var id: Value { value }
    }

    let title: String
    var help: SlipHelp? = nil
    var detail: String? = nil
    var height: CGFloat = 54
    /// Shown instead of the chosen option's title, when the menu needs a longer wording than the row.
    var value: String? = nil
    let options: [Option]
    @Binding var selection: Value

    var body: some View {
        SlipRow(title: title, help: help, detail: detail, height: height) {
            Menu {
                Picker(title, selection: $selection) {
                    ForEach(options) { Text($0.title).tag($0.value).disabled(!$0.enabled) }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: {
                SlipDisclosureValue(value: shownValue ?? "—")
            }
            .menuStyle(.button).buttonStyle(SlipPlainButtonStyle(radius: 6)).menuIndicator(.hidden).fixedSize()
            .focusEffectDisabled()
            .accessibilityLabel(title)
            .accessibilityValue(shownValue ?? "")
        }
    }

    private var shownValue: String? { value ?? options.first { $0.value == selection }?.title }
}

struct SlipDisclosureValue: View {
    let value: String
    var color = Slip.Palette.sub

    var body: some View {
        HStack(spacing: 14) {
            Text(value).slipText(15, .medium, color).lineLimit(1)
            SlipIconView(.next, size: 16).foregroundStyle(Slip.Palette.sub)
        }
        // Past the icon's own margin, so the arrow itself ends where the other values do.
        .padding(.leading, 4).padding(.trailing, -4).padding(.vertical, 5)
    }
}

/// The spaced capitals over a group of rows.
struct SlipCaption: View {
    let text: String

    var body: some View {
        Text(text).font(Slip.font(13, .semibold)).foregroundStyle(Slip.Palette.sub)
            .accessibilityLabel(text)
    }
}

/// The height of `slipFadingFoot`.
let slipFootFade: CGFloat = 28

// MARK: Help

struct SlipHelp: Equatable {
    let title: String
    let text: String
}

/// Where an "i" button opens its explanation when a screen shows it in place, over its own rows, instead of in a popover.
extension EnvironmentValues {
    @Entry var slipHelpInPlace: Binding<SlipHelp?>?
}

/// The middle of each "i" button by its explanation's title, for the screen that places the card.
struct SlipHelpAnchors: PreferenceKey {
    static var defaultValue: [String: Anchor<CGPoint>] { [:] }
    static func reduce(value: inout [String: Anchor<CGPoint>], nextValue: () -> [String: Anchor<CGPoint>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The "i" button and its popover.
struct SlipHelpButton: View {
    @Environment(\.slipHelpInPlace) private var inPlace
    @Environment(\.padRole) private var padRole
    let help: SlipHelp
    @State private var popover = false
    private var shown: Bool { inPlace.map { $0.wrappedValue == help } ?? popover }

    var body: some View {
        Button {
            if let inPlace { inPlace.wrappedValue = shown ? nil : help } else { popover.toggle() }
        } label: {
            SlipIconView(.info, size: 16).foregroundStyle(Slip.Palette.muted).frame(width: 28, height: 28)
        }
        .buttonStyle(SlipPlainButtonStyle(radius: 14))
        .focusEffectDisabled()
        .environment(\.padRole, shown ? .standard : padRole)
        .help(L("About “%@”", help.title))
        .accessibilityLabel(L("About “%@”", help.title))
        .anchorPreference(key: SlipHelpAnchors.self, value: .center) { [help.title: $0] }
        .popover(isPresented: $popover, arrowEdge: .bottom) {
            SlipHelpCard(help: help) { popover = false }.frame(width: 440)
        }
    }
}

/// An explanation: the title, a close button and the text. It fills the width it is given.
struct SlipHelpCard: View {
    let help: SlipHelp
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text(help.title).slipText(17, .semibold).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(action: close) { SlipIconView(.close, size: 22) }
                    .buttonStyle(SlipIconButtonStyle(size: 30)).focusEffectDisabled()
                    .keyboardShortcut(.cancelAction)
                    .help(L("Close")).accessibilityLabel(L("Close"))
            }
            Text(help.text).slipText(15, .regular, Slip.Palette.sky)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .padding(.leading, 24).padding(.trailing, 21).padding(.top, 16).padding(.bottom, 28)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
    }
}

// MARK: Panels

extension View {
    /// Fades the foot of a scrolling page, which says that there is more. Give the content `slipFootFade` of room below.
    func slipFadingFoot() -> some View {
        mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: slipFootFade)
            }
        }
    }
}

/// A short message, such as "Screenshot saved".
struct SlipMessagePill: View {
    let text: String
    var minWidth: CGFloat = 354

    var body: some View {
        Text(text).slipText(15).lineLimit(2).multilineTextAlignment(.center)
            .padding(.horizontal, 24).padding(.vertical, 10)
            .frame(minWidth: minWidth, minHeight: 42)
            .overlayPlate(radius: 21)
    }
}

/// Where the setup is: finished steps are lit, the current one is a dash.
struct SlipProgressDots: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let index: Int
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { step in
                Capsule().fill(step <= index ? Slip.Palette.light : contrast == .increased ? Slip.Palette.muted : Slip.Palette.track.opacity(0.75))
                    .frame(width: step == index ? 24 : 6, height: 6)
            }
        }
        .slipAnimation(Slip.Motion.selection, value: index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Step %@ of %@", String(index + 1), String(count)))
    }
}

// MARK: Small pieces

struct SlipSeparator: View {
    var height: CGFloat = 14
    var body: some View { Rectangle().fill(Slip.Palette.white.opacity(0.35)).frame(width: 1, height: height).accessibilityHidden(true) }
}

struct SlipStatusDot: View {
    let color: Color
    var body: some View { Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true) }
}

struct SlipBattery: View {
    /// 0…1
    let level: Double
    var charging = false

    var body: some View {
        HStack(spacing: 8) {
            SlipIconView(.battery, size: 19).foregroundStyle(level <= 0.2 && !charging ? Slip.Palette.red : Slip.Palette.green)
            Text(SlipFormat.percent(level)).slipText(14, .medium, Slip.Palette.sub).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(charging ? L("Battery %@, charging", SlipFormat.percent(level)) : L("Battery %@", SlipFormat.percent(level)))
    }
}

/// The round icon over the artwork of the sign-in and code steps.
struct SlipTile: View {
    let icon: SlipIcon
    var body: some View {
        SlipIconView(icon, size: 44).foregroundStyle(Slip.Palette.onAccent).frame(width: 90, height: 90)
            .background(Slip.Palette.blue.opacity(0.8), in: Circle()).glassEffect(.clear, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A picture whose edges dissolve into the page.
struct SlipArtwork: View {
    @Environment(\.colorScheme) private var scheme
    let path: String

    /// The page is glass, so the pictures have versions with real transparency for each appearance.
    private var cutout: NSImage? {
        SlipAssets.image((path as NSString).deletingPathExtension + (scheme == .light ? "_light.png" : "_dark.png"))
    }

    var body: some View {
        if let cutout {
            Image(nsImage: cutout).resizable().interpolation(.high).aspectRatio(contentMode: .fit).accessibilityHidden(true)
        } else if let image = SlipAssets.image(path) {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.26),
                                           .init(color: .black, location: 0.76), .init(color: .clear, location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                }
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.105),
                                           .init(color: .black, location: 0.81), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .accessibilityHidden(true)
        }
    }
}
