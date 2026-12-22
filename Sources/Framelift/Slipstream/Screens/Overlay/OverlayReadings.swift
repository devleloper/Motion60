// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// The measured numbers in the corner: one line that a click opens into rows. A number that wasn't measured is a dash,
/// and the last values of a stream that is reconnecting are dimmed and named as such.
struct OverlayReadings: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    let readings: SessionReadings
    @Binding var expanded: Bool
    /// The detailed statistics drawn into the picture, which stay when the controls hide.
    @Binding var onPicture: Bool

    var body: some View {
        // Nothing animates here: the numbers change every second.
        VStack(alignment: .leading, spacing: 0) {
            line
            if expanded { rows }
        }
        .frame(width: expanded ? 275 : nil, alignment: .leading)
        .overlayPlate(radius: Slip.Radius.button)
        .transaction { $0.animation = nil }
    }

    private var line: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 8) {
                Circle().fill(live ? Slip.Palette.green : differentiate ? .clear : Slip.Palette.gold)
                    .overlay { if !live, differentiate { Circle().strokeBorder(Slip.Palette.gold, lineWidth: 1.5) } }
                    .frame(width: 7, height: 7).accessibilityHidden(true)
                HStack(spacing: 0) {
                    Text(ReadingText.fps(readings.presentedFPS)).frame(minWidth: 55, alignment: .leading)
                    separator
                    Text(ReadingText.shortSize(readings.output)).frame(minWidth: 39)
                    separator
                    Text(ReadingText.milliseconds(readings.videoMs)).frame(minWidth: 39, alignment: .leading)
                }
                .slipText(14, .medium, live ? Slip.Palette.sub : Slip.Palette.muted).monospacedDigit().lineLimit(1)
            }
            .padding(.leading, 14).padding(.trailing, 17)
            .frame(minWidth: expanded ? 275 : 259, minHeight: 40, maxHeight: 40, alignment: .leading)
        }
        .buttonStyle(SlipPlainButtonStyle(radius: Slip.Radius.button)).focusEffectDisabled()
        .fixedSize()
        .help([stale, expanded ? L("Collapse") : L("Show all readings")].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityLabel(L("Performance"))
        .accessibilityValue([stale, ReadingText.fps(readings.presentedFPS), ReadingText.shortSize(readings.output),
                             ReadingText.milliseconds(readings.videoMs)].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(expanded ? L("Collapse") : L("Show all readings"))
    }

    private var separator: some View { Text(verbatim: "·").frame(width: 38) }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(L("Source##overlay"), ReadingText.fps(readings.receivedFPS))
            row(L("Generated##overlay"), ReadingText.fps(readings.generatedFPS))
            row(L("Presented##overlay"), ReadingText.fps(readings.presentedFPS))
            row(L("Output##overlay"), ReadingText.size(readings.output))
            row(L("Video delay##overlay"), ReadingText.milliseconds(readings.videoMs))
                .help(L("From arrival on this Mac to the screen. The controller, network and PS5 are not included."))
            HStack(spacing: 8) {
                Text(stale ?? L("Current session")).slipText(13, .medium, live ? Slip.Palette.muted : Slip.Palette.gold)
                Spacer(minLength: 0)
                Button { onPicture.toggle() } label: {
                    HStack(spacing: 5) {
                        if onPicture { SlipIconView(.check, size: 11) }
                        Text(L("In the picture"))
                    }
                }
                .buttonStyle(SlipLinkButtonStyle(size: 13)).focusEffectDisabled().padding(.trailing, -8)
                .help(L("Detailed statistics that stay when the controls hide") + "  ⇧⌘O")
                .accessibilityAddTraits(onPicture ? .isSelected : [])
            }
            .frame(height: 26)
        }
        .padding(.leading, 18).padding(.trailing, 21).padding(.top, 6).padding(.bottom, 6)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(title).slipText(14, .medium, Slip.Palette.sub)
            Spacer(minLength: 0)
            Text(value).slipText(14, .semibold, live ? Slip.Palette.white : Slip.Palette.muted).monospacedDigit()
        }
        .lineLimit(1).frame(height: 28)
        .accessibilityElement(children: .combine)
    }

    private var live: Bool { readings.freshness == .live }
    private var stale: String? { live ? nil : L("Last measured values") }
}
