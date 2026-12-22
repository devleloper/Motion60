// SPDX-License-Identifier: AGPL-3.0-only
// Renders the app's views with fixture data into PNG files, to compare them with the Figma frames:
//   SLIP_SHOTS=/folder [SLIP_SHOTS_ONLY=Home] xcrun swift test --no-parallel --filter Shots
// Off without SLIP_SHOTS. It never touches AppModel, so no real console, account or setting is read or shown.
import AppKit
import SwiftUI
import Testing
@testable import Framelift

@MainActor
enum SlipShots {
    nonisolated static var folder: String? { ProcessInfo.processInfo.environment["SLIP_SHOTS"] }

    private typealias CaptureFunction = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    /// Capturing the process's own window needs no screen recording permission.
    private static let capture: CaptureFunction? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage")
        .map { unsafeBitCast($0, to: CaptureFunction.self) }

    /// Writes `<name>.png` at the design's logical size (1x) and `<name>@2x.png` when the display is Retina.
    static func take(_ name: String, size: CGSize = Slip.Size.window, language: AppLanguage = .russian, reduceMotion: Bool = true,
                     wait: Double = 0.6, @ViewBuilder _ view: () -> some View) async throws {
        guard let folder else { return }
        if let only = ProcessInfo.processInfo.environment["SLIP_SHOTS_ONLY"], !name.contains(only) { return }
        LanguageStore.shared.language = language
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 40, y: 40), size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["SLIP_SHOTS_LIGHT"] == nil ? .darkAqua : .aqua)
        SlipWindowChrome.apply(to: window)
        let host = NSHostingView(rootView: view()
            .frame(width: size.width, height: size.height).slipPageBackground().ignoresSafeArea()
            .slipRootEnvironment().environment(\.slipReduceMotion, reduceMotion))
        // Otherwise the view asks for its height plus the title bar, and the shot comes out squeezed.
        host.sizingOptions = []
        host.safeAreaRegions = []
        window.contentView = host
        let screen = NSScreen.screens.max { $0.backingScaleFactor < $1.backingScaleFactor }?.visibleFrame ?? .zero
        window.setFrame(CGRect(origin: CGPoint(x: screen.minX + 20, y: screen.minY + 20), size: size), display: true)
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .seconds(wait))
        // Bounds ignoring the shadow, best resolution.
        let image = try #require(capture?(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0 | 1 << 3)?.takeRetainedValue())
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try write(image, to: folder + "/\(name).png", size: size)
        if CGFloat(image.width) > size.width * 1.5 {
            try write(image, to: folder + "/\(name)@2x.png", size: CGSize(width: image.width, height: image.height))
        }
    }

    private static func write(_ image: CGImage, to path: String, size: CGSize) throws {
        let context = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        let rep = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }
}

@Suite(.enabled(if: SlipShots.folder != nil), .serialized)
@MainActor
struct FoundationShots {
    /// RU / Home and the 820×560 and 1280×800 frames beside it.
    @Test func sidebar() async throws {
        for (name, size, language) in [("RU_1040", Slip.Size.window, AppLanguage.russian), ("EN_1040", Slip.Size.window, .english),
                                       ("RU_820", Slip.Size.minimum, .russian), ("RU_1280", CGSize(width: 1280, height: 800), .russian)] {
            try await SlipShots.take("Foundation_Sidebar_" + name, size: size, language: language) {
                HStack(spacing: 0) {
                    Sidebar(screen: .constant(.home), compact: size.width < Slip.Size.compactBelow, display: "Studio Display") {}
                    Spacer(minLength: 0)
                }
            }
        }
    }

    /// Laid out like the component set, 248 pt apart.
    @Test func playButtons() async throws {
        for language in AppLanguage.allCases {
            try await SlipShots.take("Foundation_Play_" + language.rawValue, size: CGSize(width: 1016, height: 300), language: language) {
                let titles: [(PlayButtonKind, String)] = language == .russian
                    ? [(.play, "Играть"), (.wake, "Включить и играть"), (.connecting, "Подключение"), (.connected, "Подключено"),
                       (.resume, "Продолжить"), (.disconnect, "Отключиться"), (.failed, "Повторить")]
                    : [(.play, "Play"), (.wake, "Wake & Play"), (.connecting, "Connecting"), (.connected, "Connected"),
                       (.resume, "Resume"), (.disconnect, "Disconnect"), (.failed, "Try again")]
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(210), spacing: 38), count: 4), spacing: 38) {
                    ForEach(titles, id: \.1) { PlayButton(kind: $0.0, title: $0.1) {} }
                    PlayButton(kind: .play, title: titles[0].1) {}.disabled(true)
                }
            }
        }
    }

    /// The Settings frames' positions, with each kind of row.
    @Test func settingsRows() async throws {
        try await SlipShots.take("Foundation_Rows") {
            HStack(spacing: 0) {
                Sidebar(screen: .constant(.settings), compact: false, display: "Studio Display") {}
                SlipPage(title: L("Settings")) { EmptyView() } content: {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(L("Audio")).slipText(20, .semibold).frame(height: 24).padding(.top, 30)
                        SlipCaption(text: "Применяется сразу").frame(height: 13).padding(.top, 27).padding(.bottom, 20)
                        SlipValueRow(title: "Вывод звука", value: "Динамики Mac")
                        SlipToggleRow(title: "Генерация кадров", help: SlipHelp(title: "Генерация кадров", text: "…"), isOn: .constant(true))
                        SlipToggleRow(title: "HDR", isOn: .constant(false))
                        SlipActionRow(title: "Профиль", value: "Авто") {}
                        SlipRow(title: "Громкость", trailingInset: 0) { SlipSlider(label: "Громкость", value: .constant(72), range: 0...100, step: 1, text: "72%", valueColor: Slip.Palette.white) }
                        HStack(spacing: 20) {
                            Button { } label: { HStack(spacing: 8) { SlipIconView(.refresh, size: 17); Text(verbatim: "Повторить настройку") } }
                                .buttonStyle(SlipSecondaryButtonStyle(minWidth: 224))
                            Button { } label: { HStack(spacing: 8) { SlipIconView(.power, size: 17); Text(verbatim: "Отключиться") } }
                                .buttonStyle(SlipSecondaryButtonStyle(role: .danger, minWidth: 178))
                        }
                        .padding(.top, 40)
                    }
                    .frame(width: 502).padding(.leading, 234)
                }
            }
        }
    }

    /// RU / Graphics below its picture, and the pieces other frames use.
    @Test func controls() async throws {
        try await SlipShots.take("Foundation_Controls") {
            HStack(spacing: 0) {
                Sidebar(screen: .constant(.graphics), compact: false, display: "Studio Display") {}
                SlipPage(title: L("Graphics"), subtitle: "Последний сеанс") {
                    SlipBattery(level: 0.82)
                } content: {
                    VStack(alignment: .leading, spacing: 20) {
                        SlipHelpCard(help: SlipHelp(title: "Генерация кадров", text: "Добавляет промежуточные кадры для плавного движения при 30 FPS. Возможны задержка и размытые края. В динамичных играх отключите функцию, если важнее быстрый отклик.")) {}
                            .frame(width: 525)
                        HStack(spacing: 24) {
                            SlipMessagePill(text: "Снимок сохранён")
                            SlipProgressDots(index: 1, count: 3)
                            SlipTile(icon: .network)
                        }
                        SlipSegmented(label: "x", segments: GraphicsProfile.allCases.map { .init(value: $0, title: $0.title, enabled: $0 != .custom) },
                                      selection: .constant(.auto))
                        HStack {
                            Button { } label: { HStack(spacing: 8) { SlipIconView(.settings, size: 17); Text(L("Advanced")) } }
                                .buttonStyle(SlipSecondaryButtonStyle(minWidth: 218))
                            Spacer()
                            Button(L("Close")) {}.buttonStyle(SlipPrimaryButtonStyle()).disabled(true)
                            Button { } label: { HStack(spacing: 8) { SlipIconView(.check, size: 17); Text(verbatim: "Применить") } }
                                .buttonStyle(SlipPrimaryButtonStyle())
                        }
                        SlipSlider(label: "x", value: .constant(80), range: 0...100, step: 5, text: "80%", width: 410, valueWidth: 78)
                    }
                }
            }
        }
    }

    /// Every icon as a template image, tinted.
    @Test func icons() async throws {
        try await SlipShots.take("Foundation_Icons", size: CGSize(width: 800, height: 480)) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(90)), count: 8), spacing: 24) {
                ForEach(SlipIcon.allCases, id: \.self) { icon in
                    VStack(spacing: 8) {
                        SlipIconView(icon, size: 48).foregroundStyle(Slip.Palette.gold)
                        Text(verbatim: icon.rawValue).slipText(11, .regular, Slip.Palette.sub)
                    }
                }
            }
        }
    }
}
