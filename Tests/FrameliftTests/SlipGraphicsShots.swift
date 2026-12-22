// SPDX-License-Identifier: AGPL-3.0-only
// Graphics with invented settings; see SlipShots.
import SwiftUI
import Testing
@testable import Framelift
@testable import Presentation
@testable import RemotePlay

@Suite(.enabled(if: SlipShots.folder != nil), .serialized)
@MainActor
struct SlipGraphicsShots {
    private static let qhd = CGSize(width: 2560, height: 1440)
    private static let studio = DisplayInfo(id: 9, name: "Studio Display", refreshHz: 60, isBuiltIn: false)
    /// Everything runs here, whatever Mac takes the pictures.
    private static let support = GraphicsSupport(appleMLUpscaling: true, appleMLGeneration: true)

    /// A draft with an edit, so the action is available like in the design.
    private static func draft(_ profile: GraphicsProfile, _ change: (inout StreamSettings) -> Void = { _ in }) -> GraphicsDraft {
        var saved = StreamSettings()
        PictureMode.light.apply(to: &saved)
        saved.targetDisplayID = studio.id
        var draft = GraphicsDraft(saved: saved)
        draft.select(profile == .custom ? .smooth : profile)
        if profile == .custom { draft.select(.custom) }
        draft.edit(change)
        return draft
    }

    private struct Page: View {
        @State var draft: GraphicsDraft
        @State var split = ComparisonPreview.defaultSplit
        var advanced = false
        var more = false
        var streaming = false
        var inGame = false
        var notice: String?
        var awaiting: [ReconnectSetting] = []
        var screen: CGSize? = SlipGraphicsShots.qhd

        var body: some View {
            if inGame {
                // As in the stream's window: over the picture, in place of the toolbar.
                ZStack {
                    Image(nsImage: SlipAssets.image("Images/coast.jpg")!).resizable()
                    StreamOverlayContent(state: OverlayState(panel: .graphics), notice: notice.map { .init(text: $0, until: .distantFuture) },
                                         perform: { _ in }, hide: {}, engage: { _ in }, expire: { _ in }) { _ in
                        OverlayGraphicsPage(displays: DisplayCatalog.displays().map { DisplayInfo(id: $0.id, name: "Studio Display", refreshHz: 60, isBuiltIn: false) },
                                            open: { _, _ in }) { content }
                    }
                }
            } else {
                SidebarLayout(screen: .constant(.graphics), display: "Studio Display", openDisplay: {}) { content }
            }
        }

        @ViewBuilder private var content: some View {
            let status = GraphicsStatus(draft: draft, streaming: streaming, awaiting: awaiting)
            if advanced {
                GraphicsAdvancedContent(draft: $draft, displays: [SlipGraphicsShots.studio], support: SlipGraphicsShots.support, status: status,
                                        streaming: streaming, showAreas: {}, back: {}, done: {}, showsMore: more)
            } else {
                GraphicsContent(draft: $draft, split: $split, screenPixels: screen, status: status, showAdvanced: {}, apply: {},
                                close: inGame ? {} : nil, compare: inGame ? {} : nil)
            }
        }
    }

    /// The design's frames with its values where the app has them: the profiles draw to the screen's own pixels here.
    @Test(arguments: [AppLanguage.russian, .english]) func pages(_ language: AppLanguage) async throws {
        let prefix = language == .russian ? "RU_" : "EN_"
        func take(_ name: String, _ page: Page) async throws { try await SlipShots.take(prefix + name, language: language) { page } }
        for (start, inGame) in [("", false), ("Game", true)] {
            func page(_ draft: GraphicsDraft, split: Double = 0.5, screen: CGSize = Self.qhd) -> Page { Page(draft: draft, split: split, inGame: inGame, screen: screen) }
            try await take(start + "Graphics", page(Self.draft(.auto)))
            try await take(start + "Compare", page(Self.draft(.auto), split: 0.73))
            try await take(start + "Smooth", page(Self.draft(.smooth)))
            try await take(start + "Quality", page(Self.draft(.quality), screen: CGSize(width: 3840, height: 2160)))
            try await take(start + "Latency", page(Self.draft(.lowLatency)))
            try await take(start + "Custom", page(Self.draft(.custom) { $0.outputResolution = .qhd }))
        }
        try await take("Advanced", Page(draft: Self.draft(.auto) { $0.sharpness = 0.8; $0.lockSixtyHz = true; $0.streamFPS = 30 }, advanced: true))
        try await take("Advanced_more", Page(draft: Self.draft(.auto), advanced: true, more: true))
        try await take("Advanced_Apple_ML", Page(draft: Self.draft(.auto) { $0.upscaler = .appleML; $0.sharpness = 1.5 }, advanced: true, streaming: true))
    }

    @Test(arguments: [AppLanguage.russian, .english]) func sizes(_ language: AppLanguage) async throws {
        let prefix = language == .russian ? "RU_" : "EN_"
        for (name, size) in [("820_", Slip.Size.minimum), ("1280_", CGSize(width: 1280, height: 800))] {
            func take(_ title: String, _ page: Page) async throws {
                try await SlipShots.take(prefix + name + title, size: size, language: language) { page }
            }
            try await take("Graphics", Page(draft: Self.draft(.auto)))
            // Everything that waits for a reconnect, in a window whose size isn't known.
            try await take("GamePlaying", Page(draft: Self.draft(.auto) { $0.fullscreen = false; $0.lockSixtyHz = true; $0.outputResolution = .fhd; $0.targetDisplayID = nil },
                                               streaming: true, inGame: true))
            try await take("Advanced", Page(draft: Self.draft(.auto), advanced: true))
            try await take("Advanced_more", Page(draft: Self.draft(.auto), advanced: true, more: true, streaming: true))
        }
    }

    /// The stream's window has its own smallest size, and fills the display in full screen.
    @Test func streamWindow() async throws {
        let small = CGSize(width: 854, height: 480), lost = "Unstable connection. Lower the bitrate in Settings or use a wired connection."
        try await SlipShots.take("RU_854_Game", size: small) { Page(draft: Self.draft(.quality), inGame: true) }
        try await SlipShots.take("EN_854_GameNotice", size: small, language: .english) {
            Page(draft: Self.draft(.auto) { $0.lockSixtyHz = true; $0.outputResolution = .fhd }, streaming: true, inGame: true, notice: lost)
        }
        try await SlipShots.take("RU_854_GameAdvanced", size: small) { Page(draft: Self.draft(.auto), advanced: true, streaming: true, inGame: true) }
        try await SlipShots.take("RU_1440_Game", size: CGSize(width: 1440, height: 810)) { Page(draft: Self.draft(.auto), inGame: true) }
    }

    /// Nothing to save, and a game that still runs with the settings from before.
    @Test func saved() async throws {
        let draft = GraphicsDraft(saved: GraphicsProfile.smooth.applied(to: StreamSettings()))
        try await SlipShots.take("RU_saved_Graphics") { Page(draft: draft) }
        try await SlipShots.take("RU_saved_Playing") { Page(draft: draft, streaming: true, awaiting: [.stream, .output]) }
    }

    @Test func areas() async throws {
        try await SlipShots.take("RU_HUD_areas", size: CGSize(width: 640, height: 640)) {
            HUDAreasContent(regions: .constant([HUDRegion(x: 0.03, y: 0.7, width: 0.2, height: 0.24)]), check: HUDAreasCheck(), running: false,
                            runBuiltIn: {}, openRecording: {}, done: {})
        }
    }
}
