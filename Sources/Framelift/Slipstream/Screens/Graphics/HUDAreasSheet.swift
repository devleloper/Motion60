// SPDX-License-Identifier: AGPL-3.0-only
// Marking still parts of a game's interface, and checking how generated frames look on a clip.
import Presentation
import RemotePlay
import SwiftUI
import UniformTypeIdentifiers

struct HUDAreasSheet: View {
    @Binding var regions: [HUDRegion]
    let automatic: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var task: Task<Void, Never>?
    @State private var check = HUDAreasCheck()

    var body: some View {
        HUDAreasContent(regions: $regions, check: check, running: task != nil, runBuiltIn: { run(nil) }, openRecording: openRecording, done: { dismiss() })
            .slipRootEnvironment()
            .onDisappear { task?.cancel() }
            .task(id: regions) {
                guard let pair = check.report?.preview else { return }
                await updateComparison(pair, regions: regions)
            }
    }

    private func openRecording() {
        let panel = NSOpenPanel()
        panel.message = L("Choose a video recording")
        panel.directoryURL = VideoRecording.root
        panel.allowedContentTypes = [.movie] + ["h265", "h264"].compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK, let url = panel.url { run(url) }
    }

    private func run(_ url: URL?) {
        guard task == nil else { return }
        check = HUDAreasCheck()
        task = Task {
            defer { task = nil }
            do {
                let report = try await FrameGenerationCheck.run(recording: url)
                try Task.checkCancellation()
                check.report = report
                if let pair = report.preview {
                    check.raw = try FrameGenerationCheck.previewImage(pair.generated)
                    await updateComparison(pair, regions: regions)
                } else {
                    check.message = L("Apple ML returned no usable frames.")
                }
            } catch is CancellationError {
                return
            } catch {
                check.message = SlipMessages.localized(error.localizedDescription)
            }
        }
    }

    private func updateComparison(_ pair: FrameGenerationCheck.Pair, regions: [HUDRegion]) async {
        do {
            let image = try await FrameGenerationCheck.comparison(pair, automatic: automatic, regions: regions)
            if !Task.isCancelled, regions == self.regions { check.protected = image }
        } catch {
            if !Task.isCancelled { check.message = SlipMessages.localized(error.localizedDescription) }
        }
    }
}

/// What a check has found so far.
struct HUDAreasCheck {
    var report: FrameGenerationCheck.Report?
    var raw: CGImage?
    var protected: CGImage?
    var message: String?
}

struct HUDAreasContent: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var regions: [HUDRegion]
    let check: HUDAreasCheck
    let running: Bool
    let runBuiltIn: () -> Void
    let openRecording: () -> Void
    let done: () -> Void
    @State private var split = 0.5

    private var full: Bool { regions.count >= HUDRegion.limit }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("HUD areas")).slipText(20, .semibold).accessibilityAddTraits(.isHeader)
                Text(L("Mark a map, health bar or score that stays still. Generated frames keep those parts untouched."))
                    .slipText(14, .regular, Slip.Palette.sub).fixedSize(horizontal: false, vertical: true)
            }
            picture
            if let report = check.report { results(report) }
            if let message = check.message {
                Text(message).slipText(14, .regular, Slip.Palette.gold).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button(L("Check on the built-in clip"), action: runBuiltIn)
                Button(L("Open a recording…"), action: openRecording)
                if running { ProgressView().controlSize(.small).accessibilityLabel(L("Checking frame generation")) }
                Spacer(minLength: 0)
            }
            .buttonStyle(SlipSecondaryButtonStyle(height: 36)).focusEffectDisabled().disabled(running)
            HStack(spacing: 10) {
                menus
                Spacer(minLength: 12)
                Button(L("Done"), action: done).buttonStyle(SlipPrimaryButtonStyle(minWidth: 130)).focusEffectDisabled()
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 640)
        .slipSheetGlass()
        .slipEscape(done)
    }

    private var menus: some View {
        HStack(spacing: 14) {
            Text(L("Areas: %@ of %@", String(regions.count), String(HUDRegion.limit))).slipText(14, .medium, Slip.Palette.sub).monospacedDigit()
            Menu {
                Button(L("Top left")) { addCorner(x: 0, y: 0) }
                Button(L("Top right")) { addCorner(x: 0.8, y: 0) }
                Button(L("Bottom left")) { addCorner(x: 0, y: 0.8) }
                Button(L("Bottom right")) { addCorner(x: 0.8, y: 0.8) }
            } label: { SlipDisclosureValue(value: L("Add a corner")) }
            .disabled(full)
            Menu {
                ForEach(regions.indices, id: \.self) { index in
                    Button(L("Area %@", String(index + 1))) { regions.remove(at: index) }
                }
            } label: { SlipDisclosureValue(value: L("Remove")) }
            .disabled(regions.isEmpty)
        }
        .menuStyle(.button).buttonStyle(SlipPlainButtonStyle(radius: 6)).menuIndicator(.hidden).fixedSize().focusEffectDisabled()
    }

    private func results(_ report: FrameGenerationCheck.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 16) {
                metric(L("Source"), SlipFormat.fps(report.sourceFPS, digits: 1))
                metric(L("Generated on time"), SlipFormat.fps(report.generatedFPS, digits: 1))
                metric(L("Missed frames"), String(report.missedFrames))
                metric(L("Generation, 95%"), report.interpolationP95.map { SlipFormat.milliseconds($0, digits: 1) } ?? "—")
            }
            Text(L("%@ · the clip is replayed at 30 FPS. What reaches the display isn't measured here.", SlipFormat.size(report.width, report.height)))
                .slipText(13, .regular, Slip.Palette.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).slipText(13, .regular, Slip.Palette.sub).lineLimit(2)
            Text(value).slipText(15, .semibold).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    // MARK: Picture

    @ViewBuilder private var picture: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { proxy in
                let size = proxy.size
                ZStack(alignment: .topLeading) {
                    Slip.Palette.base
                    if let raw = check.raw {
                        frame(raw, size: size)
                        if let protected = check.protected {
                            frame(protected, size: size).mask(alignment: .leading) { Rectangle().frame(width: size.width * split) }
                            Rectangle().fill(Slip.Palette.onAccent).frame(width: 1).offset(x: size.width * split)
                        }
                    } else {
                        Text(L("Drag here to mark an area. Run a check to see a frame underneath.")).slipText(14, .regular, Slip.Palette.muted)
                            .multilineTextAlignment(.center).frame(maxWidth: 320).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    ForEach(regions.indices, id: \.self) { index in
                        let region = regions[index]
                        Rectangle().fill(Slip.Palette.active.opacity(0.14)).overlay { Rectangle().strokeBorder(Slip.Palette.ice, lineWidth: 1.5) }
                            .overlay(alignment: .topLeading) { Text(String(index + 1)).slipText(13, .semibold).padding(5) }
                            .frame(width: size.width * region.width, height: size.height * region.height)
                            .offset(x: size.width * region.x, y: size.height * region.y)
                    }
                    // Marks on a game frame need light colours in both appearances.
                    .environment(\.colorScheme, check.raw == nil ? scheme : .dark)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 6).onEnded { add(from: $0.startLocation, to: $0.location, in: size) })
            }
            .aspectRatio(check.raw.map { CGFloat($0.width) / CGFloat($0.height) } ?? 16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Slip.Radius.button, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(check.raw == nil ? L("HUD areas") : L("Generated frame with and without protection"))
            .accessibilityValue(L("Areas: %@ of %@", String(regions.count), String(HUDRegion.limit)))
            if check.protected != nil {
                HStack(spacing: 12) {
                    Text(L("Protected")).slipText(13, .regular, Slip.Palette.sub)
                    SlipSlider(label: L("Share of the protected picture"), value: $split, range: 0...1, step: 0.05,
                               text: SlipFormat.percent(split), width: .infinity)
                    Text(L("Unprotected")).slipText(13, .regular, Slip.Palette.sub)
                }
            }
        }
    }

    private func frame(_ image: CGImage, size: CGSize) -> some View {
        Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height)
    }

    private func add(from start: CGPoint, to end: CGPoint, in size: CGSize) {
        guard !full, let region = HUDRegion(from: start, to: end, in: size) else { return }
        regions.append(region)
    }

    private func addCorner(x: Double, y: Double) {
        let region = HUDRegion(x: x, y: y, width: 0.2, height: 0.2)
        if !full, !regions.contains(region) { regions.append(region) }
    }
}

extension HUDRegion {
    /// The area between two corners of a drag, cut to the picture; nil when it is too small to protect anything.
    init?(from start: CGPoint, to end: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return nil }
        func share(_ value: CGFloat, _ length: CGFloat) -> Double { Double(min(1, max(0, value / length))) }
        let left = share(min(start.x, end.x), size.width), right = share(max(start.x, end.x), size.width)
        let top = share(min(start.y, end.y), size.height), bottom = share(max(start.y, end.y), size.height)
        self.init(x: left, y: top, width: right - left, height: bottom - top)
        guard box != nil else { return nil }
    }
}
