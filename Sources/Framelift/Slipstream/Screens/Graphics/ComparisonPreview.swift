// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// The split picture on Graphics. It is an illustration: one still with a softened copy on the left, whatever the
/// settings are. Only the captions come from the settings.
struct ComparisonPreview: View {
    static let defaultSplit = 0.5
    private static let limits = 0.03...0.97

    let source: String
    let output: String
    @Binding var split: Double
    @State private var sourceWidth: CGFloat = 0
    @State private var outputWidth: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let x = size.width * split
            ZStack(alignment: .topLeading) {
                still(in: size)
                still(in: size).blur(radius: 1.4, opaque: true)
                    .mask(alignment: .leading) { Rectangle().frame(width: x) }
                contrast
                captions(split: x, width: size.width)
                handle.position(x: x, y: size.height / 2)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .contentShape(shape)
            .gesture(DragGesture(minimumDistance: 0).onChanged { move(to: $0.location.x / max(1, size.width)) })
        }
        .overlay { SlipFocusRing(shape: shape) }
        // Left and right leave it out: on a controller they lead to the sidebar.
        .environment(\.padRole, nil)
        // Focus by keyboard only, like the buttons around it: the page doesn't open with a ring on the picture.
        .focusable(interactions: .activate)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            switch direction {
            case .left: move(to: split - 0.05)
            case .right: move(to: split + 0.05)
            default: break
            }
        }
        .pointerStyle(.columnResize)
        .help(L("An illustration, not your game. Drag, or use the arrow keys, to compare."))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Before and after illustration"))
        .accessibilityValue(L("Source %@, target %@. Divider at %@", source, output, SlipFormat.percent(split)))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: move(to: split + 0.1)
            case .decrement: move(to: split - 0.1)
            @unknown default: break
            }
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 14, style: .continuous) }

    private func move(to value: Double) { split = min(max(value, Self.limits.lowerBound), Self.limits.upperBound) }

    /// The still fills the frame from its middle; both halves use the same rectangle, so they stay aligned.
    @ViewBuilder private func still(in size: CGSize) -> some View {
        if let image = SlipAssets.image("Images/coast.jpg") {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                .frame(width: size.width, height: size.height).clipped()
        } else {
            Slip.Palette.shade
        }
    }

    private var contrast: some View {
        LinearGradient(stops: [.init(color: Slip.Palette.black.opacity(0.62), location: 0), .init(color: Slip.Palette.black.opacity(0), location: 0.36),
                               .init(color: Slip.Palette.black.opacity(0), location: 0.7), .init(color: Slip.Palette.black.opacity(0.35), location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }

    /// A caption leaves when the divider reaches it, instead of being cut in half.
    private func captions(split x: CGFloat, width: CGFloat) -> some View {
        HStack(spacing: 24) {
            caption(L("Source"), source).onGeometryChange(for: CGFloat.self, of: \.size.width) { sourceWidth = $0 }
                .opacity(x > sourceWidth + 18 ? 1 : 0)
            Spacer(minLength: 0)
            caption(L("Target"), output).onGeometryChange(for: CGFloat.self, of: \.size.width) { outputWidth = $0 }
                .opacity(width - x > outputWidth + 18 ? 1 : 0)
        }
        .padding(.horizontal, 18).padding(.top, 17)
        // They lie on a shaded picture in both appearances.
        .environment(\.colorScheme, .dark)
    }

    private func caption(_ title: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
            Text(value).monospacedDigit()
        }
        .slipText(14, .semibold).lineLimit(1).fixedSize()
    }

    private var handle: some View {
        ZStack {
            Rectangle().fill(Slip.Palette.onAccent).frame(width: 2)
            Circle().fill(Slip.Palette.onAccent).frame(width: 36, height: 36)
            HStack(spacing: 0) {
                SlipIconView(.back, size: 16)
                SlipIconView(.next, size: 16)
            }
            .foregroundStyle(Slip.Palette.black)
        }
        .frame(width: 44)
    }
}
