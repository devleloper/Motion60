// SPDX-License-Identifier: AGPL-3.0-only
import RemotePlay
import SwiftUI

/// Graphics: the preview, the profile and its two choices. Values in, edits out.
struct GraphicsContent: View {
    @Binding var draft: GraphicsDraft
    @Binding var split: Double
    let screenPixels: CGSize?
    let status: GraphicsStatus
    let showAdvanced: () -> Void
    let apply: () -> Void
    /// Set over a running game: a close button appears, and the action saves and returns to it.
    var close: (() -> Void)?
    /// Saves, returns to the game and shows it with or without processing.
    var compare: (() -> Void)?

    private var settings: StreamSettings { draft.settings }
    private var output: String { GraphicsLabels.output(settings, screenPixels: screenPixels) }

    var body: some View {
        SlipPage(title: L("Graphics")) {
            if let compare {
                Button(L("Before / after"), action: compare).buttonStyle(SlipLinkButtonStyle()).focusEffectDisabled()
                    .help(L("Compare with the unprocessed stream") + "  ⇧⌘B")
            }
            if let close { closeButton(close) }
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                // Takes the height that is left, so every control fits the smallest window without scrolling.
                ComparisonPreview(source: GraphicsLabels.source(settings), output: output + " · " + GraphicsLabels.target(settings), split: $split)
                    .frame(minHeight: 80, maxHeight: 640)
                    .layoutPriority(1)
                VStack(alignment: .leading, spacing: 0) {
                    SlipSegmented(label: L("Picture profile"), segments: GraphicsProfile.allCases.map {
                        .init(value: $0, title: $0.title, help: GraphicsLabels.help($0))
                    }, selection: Binding(get: { draft.profile }, set: { draft.select($0) }))
                    Text(GraphicsLabels.summary(draft.profile, output: output)).slipText(14, .medium, Slip.Palette.sub)
                        .lineLimit(1).frame(height: 16).padding(.top, 12).padding(.bottom, 28)
                    choice(L("Output resolution")) {
                        SlipSegmented(label: L("Output resolution"), segments: [
                            .init(value: OutputResolution.automatic, title: L("Auto"), help: L("Every pixel of the screen, without stretching")),
                            .init(value: .fhd, title: "1080p", help: GraphicsLabels.outputOption(.fhd)),
                            .init(value: .qhd, title: "1440p", help: GraphicsLabels.outputOption(.qhd)),
                            .init(value: .uhd, title: "4K", help: GraphicsLabels.outputOption(.uhd)),
                        ], selection: $draft.setting(\.outputResolution))
                    }
                    choice(L("Target frame rate")) {
                        SlipSegmented(label: L("Target frame rate"), segments: [
                            .init(value: false, title: L("Original"), help: L("The frames of the PS5 stream only")),
                            .init(value: true, title: "60 FPS", help: L("60 FPS with frame generation")),
                        ], selection: $draft.setting(\.generateFrames))
                    }
                    .padding(.top, 16)
                }
                .slipCard(vertical: 12).padding(.top, 14)
                footer.padding(.top, 21).padding(.bottom, 38)
            }
        }
    }

    private func choice(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 16) {
            Text(title).slipText(15).lineLimit(1).fixedSize().offset(y: 0.5).accessibilityHidden(true)
                // Both controls start at the same place in a narrow window too.
                .frame(minWidth: 146, alignment: .leading)
            Spacer(minLength: 0)
            control().frame(maxWidth: 454)
        }
    }

    private func closeButton(_ close: @escaping () -> Void) -> some View {
        Button(action: close) { SlipIconView(.close, size: 25) }
            .buttonStyle(SlipIconButtonStyle(size: 44)).focusEffectDisabled().keyboardShortcut(.cancelAction)
            .help(L("Close")).accessibilityLabel(L("Close"))
            .padding(.vertical, -6.5).padding(.trailing, -1.5)
    }

    private var footer: some View {
        HStack(spacing: 20) {
            Button(action: showAdvanced) {
                HStack(spacing: 8) {
                    SlipIconView(.settings, size: 17)
                    Text(L("Advanced settings"))
                }
            }
            .buttonStyle(SlipSecondaryButtonStyle(minWidth: 218)).focusEffectDisabled()
            GraphicsStatusText(status: status, action: close != nil && draft.hasChanges ? L("Resume saves the changes.") : nil).multilineTextAlignment(.center).frame(maxWidth: .infinity)
            Button(action: apply) {
                HStack(spacing: 8) {
                    SlipIconView(.check, size: 17)
                    Text(close == nil ? L("Apply profile") : L("Resume"))
                }
            }
            .buttonStyle(SlipPrimaryButtonStyle()).focusEffectDisabled()
            .disabled(close == nil && !draft.hasChanges)
        }
        .frame(height: 40)
    }
}

struct GraphicsStatusText: View {
    let status: GraphicsStatus
    /// Said first over a running game, where closing the page drops the edits.
    var action: String?

    var body: some View {
        let text = join(status.text)
        // A long list of settings goes to the tooltip where the line has no room for it.
        ViewThatFits(in: .vertical) {
            Text(text).fixedSize(horizontal: false, vertical: true)
            Text(join(status.brief)).fixedSize(horizontal: false, vertical: true)
        }
        .slipText(13, .regular, Slip.Palette.sub).help(text)
        .accessibilityElement(children: .ignore).accessibilityLabel(text).accessibilityHidden(text.isEmpty)
    }

    private func join(_ detail: String?) -> String { [action, detail].compactMap { $0 }.joined(separator: " ") }
}

extension Binding where Value == GraphicsDraft {
    /// One setting of the draft; writing it also settles which profile is selected.
    func setting<Field>(_ path: WritableKeyPath<StreamSettings, Field>) -> Binding<Field> {
        Binding<Field>(get: { wrappedValue.settings[keyPath: path] }, set: { new in wrappedValue.edit { $0[keyPath: path] = new } })
    }
}
