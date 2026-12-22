// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// The page: the picture and the frame rate above two columns of readings, the actions below.
struct PerformanceContent: View {
    struct Actions {
        var optimize: () -> Void = {}
        var openReport: () -> Void = {}
        var toggleCompare: () -> Void = {}
    }

    let state: PerformanceState
    let targetFPS: Int
    var actions = Actions()

    private static let rowHeight: CGFloat = 47

    var body: some View {
        SlipPage(title: L("Performance"), subtitle: state.subtitle) { EmptyView() } content: {
            GeometryReader { proxy in
                let size = proxy.size, low = size.height < 540
                let gap: CGFloat = size.width < 700 ? 16 : 24
                let column = (size.width - gap) / 2
                // What the four rows and the actions leave, with a line of advice between them.
                let upper = size.height - Self.rowHeight * 4 - (low ? state.advice == nil ? 86 : 104 : 130)
                VStack(alignment: .leading, spacing: 0) {
                    artwork(upper: upper, column: column)
                        .overlay(alignment: .bottomLeading) { rate(width: min(360, column - 32)).padding(.bottom, 20).offset(x: column + gap + 16) }
                    HStack(alignment: .top, spacing: gap) {
                        rows(state.rows.prefix(4)).slipCard(vertical: 0)
                        rows(state.rows.dropFirst(4)).slipCard(vertical: 0)
                    }
                    .frame(height: Self.rowHeight * 4, alignment: .top)
                    if let advice = state.advice {
                        Text(L(advice.title)).slipText(13, .regular, Slip.Palette.sub).lineLimit(1).padding(.top, 10)
                    }
                    Spacer(minLength: 0)
                    footer.padding(.bottom, low ? 30 : 43)
                }
                .transaction { $0.animation = nil }
            }
        }
    }

    /// Reaches a little under the title and to the rows, where its edges have faded out.
    private func artwork(upper: CGFloat, column: CGFloat) -> some View {
        let width = min((upper + 24) * 1.509, column * 1.272)
        return Color.clear.frame(height: upper)
            .overlay(alignment: .bottomLeading) {
                SlipArtwork(path: "Images/phase.jpg").frame(width: width, height: width / 1.509).offset(x: -21, y: 12)
            }
            .allowsHitTesting(false)
    }

    // MARK: The frame rate

    private func rate(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(state.headline).font(Slip.font(54, .bold)).tracking(-1.08).foregroundStyle(state.readings.presentedFPS == nil ? Slip.Palette.muted : Slip.Palette.white).monospacedDigit().lineLimit(1)
                .frame(height: 66).padding(.leading, -3).offset(y: -2)
                .help(L("Target  ·  %@", SlipFormat.fps(Double(targetFPS))))
            Text(L("Presented FPS")).slipText(15, .semibold, Slip.Palette.sub).frame(height: 18)
            Text(state.composition).slipText(15, .medium, Slip.Palette.ice).monospacedDigit()
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 17, alignment: .topLeading).padding(.top, 16)
                .help(L("Frames from the PS5 and frames made on this Mac, shown on screen each second."))
            FrameIntervalChart(bars: state.bars).frame(height: 60, alignment: .bottom).padding(.top, 1)
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Readings

    private func rows(_ rows: ArraySlice<PerformanceState.Row>) -> some View {
        VStack(spacing: 0) {
            ForEach(rows) { row in
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Text(row.title).slipText(15, .medium, Slip.Palette.sub)
                        Spacer(minLength: 0)
                        Text(row.value).slipText(15, .semibold).monospacedDigit().textSelection(.enabled)
                    }
                    .lineLimit(1).frame(height: 17).padding(.top, 16)
                    Spacer(minLength: 0)
                    SlipLine().opacity(row.id == rows.last?.id ? 0 : 1)
                }
                .frame(height: Self.rowHeight).contentShape(Rectangle())
                .help(row.help).accessibilityElement(children: .combine).accessibilityHint(row.help)
            }
        }
    }

    // MARK: Actions

    private var footer: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                if state.hasReport {
                    Button(L("Report"), action: actions.openReport)
                        .help(L("Smoothness over the last minute, and saving it as a CSV file"))
                }
                if state.isStreaming {
                    // Switches the running game between the source picture and the processed one, like ⇧⌘B there.
                    Button(state.comparing ? L("Return to the processed picture") : L("Compare with the source picture"), action: actions.toggleCompare)
                        .help(L("Turns frame generation and enhancement off and on in the game. ⇧⌘B in the game window."))
                }
            }
            .buttonStyle(SlipLinkButtonStyle()).lineLimit(1).padding(.leading, -8)
            Spacer(minLength: 0)
            Button(action: actions.optimize) {
                HStack(spacing: 8) {
                    SlipIconView(.optimize, size: 17)
                    Text(L("Optimize for My Mac"))
                }
            }
            .buttonStyle(SlipPrimaryButtonStyle(minWidth: 278))
            .help(L("Measure how fast this Mac generates frames"))
        }
        .focusEffectDisabled().frame(height: 40)
    }
}

/// One bar per second: its 95% frame interval against the usual one of this session. A dot marks the uneven ones.
private struct FrameIntervalChart: View {
    let bars: [PerformanceState.Bar]
    /// Room above the bars for the dots.
    private static let dots: CGFloat = 7

    var body: some View {
        Canvas { context, size in
            let step = (size.width + 3) / CGFloat(PerformanceState.barLimit)
            for (index, bar) in bars.enumerated() {
                let height = (size.height - Self.dots) * bar.height, x = CGFloat(index) * step, top = size.height - height
                context.fill(Path(roundedRect: CGRect(x: x, y: top, width: step - 3, height: height), cornerRadius: 1),
                             with: .color(bar.uneven ? Slip.Palette.ice : Slip.Palette.active))
                if bar.uneven {
                    context.fill(Path(ellipseIn: CGRect(x: x + (step - 3) / 2 - 2, y: top - 6, width: 4, height: 4)), with: .color(Slip.Palette.ice))
                }
            }
        }
        .help(bars.isEmpty ? "" : L("Frame intervals, one bar per second. A dot marks an uneven second."))
        .accessibilityElement()
        .accessibilityLabel(L("Frame intervals"))
        .accessibilityValue(L("Uneven seconds: %@ of %@", String(bars.count(where: \.uneven)), String(bars.count)))
        .accessibilityHidden(bars.isEmpty)
    }
}
