// SPDX-License-Identifier: AGPL-3.0-only
// The frame of Settings: the page title, the categories, the rule and the open category's pane.
import SwiftUI

struct SettingsLayout<Pane: View>: View {
    @Binding var section: SettingsSection
    @ViewBuilder var pane: Pane

    var body: some View {
        SlipPage(title: L("Settings")) {
            EmptyView()
        } content: {
            GeometryReader { proxy in
                // Beside the narrow rail the window has 664 pt left for both columns.
                let compact = proxy.size.width < 700
                HStack(alignment: .top, spacing: 0) {
                    SettingsSectionList(section: $section, width: compact ? 164 : 183)
                    Rectangle().fill(Slip.Palette.line).frame(width: 1).frame(maxHeight: 461)
                        .padding(.top, 17).padding(.bottom, 24).padding(.leading, compact ? 12 : 22)
                        .accessibilityHidden(true)
                    ScrollView {
                        pane
                            .frame(maxWidth: 600, alignment: .topLeading)
                            .padding(.leading, compact ? 20 : 34).padding(.trailing, 16).padding(.top, 30)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    // A new section starts at its top.
                    .id(section)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(section.title)
                }
                .padding(.leading, -6)
            }
        }
    }
}

private struct SettingsSectionList: View {
    @Binding var section: SettingsSection
    let width: CGFloat

    var body: some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(SettingsSection.allCases) { SettingsSectionItem(target: $0, section: $section) }
            }
            .padding(.top, 17).padding(.bottom, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.never)
        .frame(width: width)
        .onMoveCommand { direction in
            switch direction {
            case .up: move(-1)
            case .down: move(1)
            default: break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Settings sections"))
    }

    private func move(_ step: Int) {
        let all = SettingsSection.allCases
        guard let index = all.firstIndex(of: section), all.indices.contains(index + step) else { return }
        section = all[index + step]
    }
}

private struct SettingsSectionItem: View {
    let target: SettingsSection
    @Binding var section: SettingsSection
    private var selected: Bool { section == target }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Slip.Radius.control, style: .continuous) }

    var body: some View {
        Button { section = target } label: {
            Text(target.title).slipText(15, .medium, selected ? Slip.Palette.white : Slip.Palette.sub).lineLimit(1)
                .padding(.leading, 13)
                .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .leading)
                .modifier(SlipSelection(selected: selected, shape: shape))
        }
        .buttonStyle(SlipPlainButtonStyle())
        .focusEffectDisabled()
        .slipAnimation(Slip.Motion.selection, value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A pane: its title, when its changes take effect, and its rows. An "i" opens its card here, over the rows.
struct SettingsPane<Rows: View>: View {
    @Environment(\.slipReduceMotion) private var reduceMotion
    let section: SettingsSection
    var caption: String?
    /// The open explanation; given only by shots.
    @State var help: SlipHelp? = nil
    @ViewBuilder var rows: Rows

    var body: some View {
        ScrollViewReader { scroll in
            VStack(alignment: .leading, spacing: 0) {
                Text(section.title).slipText(20, .semibold).lineLimit(1).frame(height: 24).accessibilityAddTraits(.isHeader)
                if let caption { SlipCaption(text: caption).lineLimit(1).padding(.top, 8) }
                Color.clear.frame(height: 26)
                SlipRows { rows }
                    .frame(maxWidth: .infinity, alignment: .leading).slipCard()
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .environment(\.slipHelpInPlace, $help)
            // Room for the card of a row at the bottom.
            .padding(.bottom, help == nil ? 32 : 200)
            .overlayPreferenceValue(SlipHelpAnchors.self, alignment: .topLeading) { anchors in
                GeometryReader { proxy in
                    if let help, let anchor = anchors[help.title] {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: proxy[anchor].y + 11).allowsHitTesting(false)
                            SlipHelpCard(help: help) { self.help = nil }
                                .frame(minHeight: 180, alignment: .top)
                                .background(Slip.Palette.raised, in: RoundedRectangle(cornerRadius: Slip.Radius.card, style: .continuous))
                                .id(Self.cardID)
                        }
                        // The design's card is a little wider than the rows.
                        .padding(.leading, -10).padding(.trailing, -13)
                        .transition(.opacity)
                    }
                }
            }
            .slipAnimation(Slip.Motion.panel, value: help)
            .onChange(of: help) { _, open in
                guard open != nil else { return }
                Task { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { scroll.scrollTo(Self.cardID) } }
            }
        }
    }

    private static var cardID: String { "help" }
}

/// When a change takes effect. One wording for every pane.
enum SettingsApply {
    static var reconnect: String { L("Changes apply after reconnecting.") }
}
