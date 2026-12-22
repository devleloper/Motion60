// SPDX-License-Identifier: AGPL-3.0-only
import Presentation
import RemotePlay
import SwiftUI

/// "Advanced graphics". It edits the same draft as the page before. "Done" saves it; Esc only goes back.
struct GraphicsAdvancedContent: View {
    @Binding var draft: GraphicsDraft
    let displays: [DisplayInfo]
    let support: GraphicsSupport
    let status: GraphicsStatus
    /// The check of HUD areas renders its own frames, so it isn't offered beside a running game.
    let streaming: Bool
    let showAreas: () -> Void
    let back: () -> Void
    let done: () -> Void
    /// The settings the design doesn't draw, on the page's second half.
    @State var showsMore = false

    private static let margin: CGFloat = 32

    private var settings: StreamSettings { draft.settings }

    var body: some View {
        SlipPage(title: L("Advanced graphics"), subtitle: L("Changes apply to the custom profile.")) {
            EmptyView()
        } content: {
            GeometryReader { proxy in
                VStack(spacing: 0) {
                    ScrollView {
                        ZStack(alignment: .top) {
                            if showsMore { moreRows.transition(.opacity) } else { mainRows.transition(.opacity) }
                        }
                        .slipCard(vertical: 12)
                        // Lower in the design's window, where everything fits.
                        .padding(.top, proxy.size.height > 500 ? 43 : 26).padding(.bottom, slipFootFade)
                        // The card is wider than the rows, and the scroll view would cut it.
                        .frame(width: proxy.size.width).padding(.leading, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id(showsMore)
                    .slipFadingFoot()
                    // The scroll bar sits in the page's margin; an always-visible one would shift the rows otherwise.
                    .padding(.trailing, -Self.margin).padding(.leading, -14)
                    .scrollBounceBehavior(.basedOnSize)
                    footer.padding(.top, 8).padding(.trailing, 1).padding(.bottom, 30)
                }
            }
        }
        .slipAnimation(Slip.Motion.selection, value: showsMore)
        .background {
            Button(L("Back"), action: back).keyboardShortcut(.cancelAction).opacity(0).focusable(false).accessibilityHidden(true)
        }
    }

    private var footer: some View {
        HStack(spacing: 20) {
            Button(showsMore ? L("Main settings") : L("More settings")) { showsMore.toggle() }
                .buttonStyle(SlipLinkButtonStyle()).focusEffectDisabled().fixedSize().padding(.leading, -8)
            GraphicsStatusText(status: status).multilineTextAlignment(.trailing).frame(maxWidth: .infinity, alignment: .trailing)
            Button(action: done) {
                HStack(spacing: 8) {
                    SlipIconView(.check, size: 17)
                    Text(L("Done"))
                }
            }
            .buttonStyle(SlipPrimaryButtonStyle(minWidth: 180)).focusEffectDisabled()
        }
        .frame(height: 40)
    }

    // MARK: The design's rows

    private var mainRows: some View {
        SlipRows {
            enhancement.padding(.bottom, 22).containerValue(\.slipRow, true)
            SlipToggleRow(title: L("Frame generation"), help: GraphicsLabels.generationHelp, isOn: $draft.setting(\.generateFrames))
            sharpness
            SlipToggleRow(title: L("Subtitle protection"), isOn: $draft.setting(\.protectSubtitles))
                .help(L("Finds subtitles and still parts of the game's interface and keeps them out of generated frames, so text doesn't smear."))
            SlipActionRow(title: L("HUD protection"), value: areas, action: showAreas).disabled(streaming)
                .help(L("Mark a map, health bar or score yourself, and check frame generation on a clip"))
            SlipToggleRow(title: L("60 Hz sync"), isOn: $draft.setting(\.lockSixtyHz))
                .help(L("On a 120 Hz display, asks macOS for 60 even refreshes per second. It can add one refresh of delay. Starts with the next connection."))
            SlipMenuRow(title: L("Source stream quality"),
                        options: [StreamPreset.p1080fps30, .p1080fps60, .p720fps30, .p720fps60].map { .init(value: $0, title: GraphicsLabels.stream($0)) },
                        selection: Binding(get: { StreamPreset(settings: settings) ?? .p1080fps30 }, set: { preset in draft.edit { preset.apply(to: &$0) } }))
                .help(L("What the PS5 is asked to send. Remote Play sends 1080p at most. Choose 30 FPS for games that run at 30: the stream then has no repeated frames."))
            SlipMenuRow(title: L("Display"), value: displays.first { $0.id == settings.targetDisplayID }?.name, options: displayOptions,
                        selection: $draft.setting(\.targetDisplayID))
        }
    }

    private var enhancement: some View {
        HStack(spacing: 16) {
            Text(L("Enhancement")).slipText(15).lineLimit(1).offset(y: 0.5).accessibilityHidden(true)
            Spacer(minLength: 0)
            // Apple ML is offered only where it runs.
            SlipSegmented(label: L("Enhancement"), segments: [Upscaler.metalFX, .sharp, .appleML].map {
                .init(value: $0, title: PictureLabels.upscaler($0), help: GraphicsLabels.enhancementHelp(support: support),
                      enabled: $0 != .appleML || support.appleMLUpscaling)
            }, selection: $draft.setting(\.upscaler))
            .frame(maxWidth: 466)
        }
        .overlay(alignment: .bottomTrailing) {
            if let note = GraphicsLabels.enhancementNote(settings, support: support) {
                Text(note).slipText(13, .regular, Slip.Palette.sub).lineLimit(1).fixedSize().offset(y: 19)
            }
        }
    }

    private var sharpness: some View {
        // Shown as a share of the strongest setting; the stored value runs to 1.5.
        let range = StreamSettingsLimits.sharpnessRange
        return HStack(spacing: 16) {
            Text(L("Sharpness")).slipText(15).lineLimit(1).accessibilityHidden(true)
            Spacer(minLength: 0)
            SlipSlider(label: L("Sharpness"), value: $draft.setting(\.sharpness), range: range, step: 0.05,
                       text: SlipFormat.percent(settings.sharpness / range.upperBound), width: 383, valueWidth: 61)
        }
        .padding(.trailing, 12).padding(.top, 9)
        .frame(height: 59, alignment: .center)
        .containerValue(\.slipRow, true)
        .help(L("Contrast sharpening after the picture is enlarged. High values also bring out compression noise."))
    }

    private var areas: String { streaming ? L("Available when no game is running") : GraphicsLabels.hudAreas(settings.hudRegions.count) }

    private var displayOptions: [SlipMenuRow<UInt32?>.Option] {
        var options: [SlipMenuRow<UInt32?>.Option] = [.init(value: nil, title: L("This window's display"))]
        options += displays.map { .init(value: $0.id, title: $0.refreshHz > 0 ? "\($0.name) · \(SlipFormat.hertz($0.refreshHz))" : $0.name) }
        // A monitor that was unplugged stays chosen until another one is.
        if let id = settings.targetDisplayID, !displays.contains(where: { $0.id == id }) {
            options.append(.init(value: id, title: L("Display disconnected")))
        }
        return options
    }

    // MARK: The rest

    private var moreRows: some View {
        SlipRows {
            SlipMenuRow(title: L("Frame generator"), help: SlipHelp(title: L("Frame generator"), text: L("Metal Motion takes about 3 ms per 1080p frame pair. Apple ML takes about 11 ms and copes better with particles and smoke. Measured on an M4 Pro.")),
                        options: InterpolatorKind.allCases.reversed().map {
                            .init(value: $0, title: SettingsLabels.interpolator($0), enabled: $0 != .appleML || support.appleMLGeneration)
                        }, selection: $draft.setting(\.interpolator))
            SlipToggleRow(title: GraphicsLabels.crosshairHelp.title, help: GraphicsLabels.crosshairHelp, isOn: $draft.setting(\.reticleInputProtection))
                .disabled(!settings.protectSubtitles)
            SlipToggleRow(title: L("Skip generation at scene cuts"), help: SlipHelp(title: L("Skip generation at scene cuts"), text: L("Repeats a frame instead of blending two different scenes.")),
                          isOn: $draft.setting(\.sceneCutFallback))
            SlipToggleRow(title: L("Start fullscreen"), help: SlipHelp(title: L("Start fullscreen"), text: L("In a window macOS adds about one more refresh of delay.")),
                          isOn: $draft.setting(\.fullscreen))
            SlipMenuRow(title: L("Output buffers"), help: SlipHelp(title: L("Output buffers"), text: L("Three buffers let the picture go straight to the display. Two can drop fewer frames on a slow Mac, but may cost one refresh of delay.")),
                        options: DisplayBuffering.allCases.reversed().map { .init(value: $0, title: SettingsLabels.buffering($0)) },
                        selection: $draft.setting(\.displayBuffering))
            SlipMenuRow(title: L("Colour"), help: SlipHelp(title: L("Colour"), text: L("How dark tones are shown. Auto follows the stream.")),
                        options: ColourMode.allCases.map { .init(value: $0, title: GraphicsLabels.colour($0)) }, selection: $draft.setting(\.colourMode))
            SlipMenuRow(title: L("More modes"), help: SlipHelp(title: L("More modes"), text: L("Ready combinations besides the profiles. The 1440p ones also turn on the on-screen statistics.")),
                        value: mode.map(GraphicsLabels.title) ?? L("Choose"),
                        options: GraphicsLabels.extraModes.map { .init(value: $0, title: GraphicsLabels.title($0)) },
                        selection: Binding(get: { mode }, set: { if let mode = $0 { draft.apply(mode) } }))
        }
    }

    private var mode: PictureMode? { PictureMode.matching(settings, among: GraphicsLabels.extraModes) }
}
