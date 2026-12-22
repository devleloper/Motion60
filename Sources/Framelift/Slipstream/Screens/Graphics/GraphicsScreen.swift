// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Presentation
import RemotePlay
import SwiftUI

/// Graphics with the app's settings behind it. Edits stay in a draft until "Apply profile"; leaving the screen drops them.
struct GraphicsScreen: View {
    /// What the page needs over a running game. "Resume" and the comparison save first, the close button and Esc don't.
    struct InGame {
        /// Held outside, because Esc in the stream's window goes through StreamCoordinator.
        let advanced: Binding<Bool>
        /// Closes the page.
        let resume: () -> Void
        /// Switches the game between the processed and the source picture.
        let compare: () -> Void
    }

    var game: InGame?
    /// Also announces the stream's phase; the coordinator itself changes every second and isn't observed here.
    @EnvironmentObject private var model: AppModel
    @State private var edited: GraphicsDraft?
    @State private var ownAdvanced = false
    @State private var showsAreas = false
    @State private var split = ComparisonPreview.defaultSplit

    private var draft: Binding<GraphicsDraft> {
        Binding(get: { edited ?? GraphicsDraft(saved: model.settings) }, set: { edited = $0 })
    }

    private var streaming: Bool { model.coordinator.isActive }
    private var advanced: Binding<Bool> { game?.advanced ?? $ownAdvanced }

    /// Saved, but not in use before the next connection.
    private var awaiting: [ReconnectSetting] {
        model.coordinator.runningSettings.map { ReconnectSetting.changed(from: $0, to: model.effectiveSettings) } ?? []
    }

    var body: some View {
        let status = GraphicsStatus(draft: draft.wrappedValue, streaming: streaming, awaiting: awaiting)
        ZStack {
            if advanced.wrappedValue {
                GraphicsAdvancedContent(draft: draft, displays: model.displays, support: .current, status: status, streaming: streaming,
                                        showAreas: { showsAreas = true }, back: { advanced.wrappedValue = false }) {
                    apply()
                    advanced.wrappedValue = false
                }
                .transition(Slip.Motion.page)
            } else {
                GraphicsContent(draft: draft, split: $split, screenPixels: screenPixels, status: status, showAdvanced: { advanced.wrappedValue = true },
                                apply: {
                                    apply()
                                    game?.resume()
                                }, close: game?.resume,
                                compare: game.map { game in
                                    {
                                        let showedSource = model.coordinator.isComparing
                                        apply()
                                        game.resume()
                                        // Saving another picture ends the comparison by itself.
                                        if model.coordinator.isComparing == showedSource { game.compare() }
                                    }
                                })
                    .transition(Slip.Motion.page)
            }
        }
        .slipAnimation(Slip.Motion.panel, value: advanced.wrappedValue)
        .onAppear { model.refreshDisplays() }
        .onChange(of: model.settings) { _, settings in
            var next = draft.wrappedValue
            next.rebase(on: settings)
            edited = next
        }
        .onChange(of: streaming) { if streaming { showsAreas = false } }
        .sheet(isPresented: $showsAreas) {
            // The areas are drawn in their own window and save at once; the draft follows them.
            HUDAreasSheet(regions: $model.settings.hudRegions, automatic: draft.wrappedValue.settings.protectSubtitles)
        }
    }

    private func apply() {
        var next = draft.wrappedValue
        next.rebase(on: model.settings)
        guard next.hasChanges else { return }
        model.settings = next.settings
        next.rebase(on: next.settings)
        edited = next
    }

    /// The pixels of the screen the stream would open on.
    private var screenPixels: CGSize? { HomeDisplay.screen(for: draft.wrappedValue.settings.targetDisplayID).map(HomeDisplay.pixels) }
}
