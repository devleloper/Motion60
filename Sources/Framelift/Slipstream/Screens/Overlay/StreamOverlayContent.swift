// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// What the toolbar shows: the stream's state, never a guess about it.
struct OverlayState: Equatable {
    var visible = true
    var panel: StreamOverlayModel.Panel?
    var streaming = true
    var generating = true
    var muted = false
    var microphone = false
    var recording = false
    var fullscreen = true
    /// The statistics drawn into the picture's top left corner are on.
    var pictureStatistics = false
    /// The button whose answer is showing.
    var acted: OverlayTool?

    /// The framed buttons: an open panel, a notice that is showing, silenced sound and a running recording. What
    /// is simply on, such as frame generation, is lit instead.
    func selected(_ tool: OverlayTool) -> Bool {
        if acted == tool { return true }
        return switch tool {
        case .graphics: panel == .graphics
        case .display: panel == .display
        case .performance: panel == .performance
        case .controller: panel == .controller
        case .audio: panel == .audio || muted
        case .record: recording
        case .leave: panel == .leave
        case .frames, .microphone, .capture, .window: false
        }
    }

    /// The picture can be captured, and the microphone opened, only while it runs. What is on can always be stopped.
    func enabled(_ tool: OverlayTool) -> Bool {
        switch tool {
        case .capture: streaming
        case .record: streaming || recording
        case .microphone: streaming || microphone
        default: true
        }
    }
}

/// Everything drawn over the game: the toolbar, one panel above it, the answer to the last action and the readings,
/// or the Graphics page instead of them all.
/// Glass resamples the moving picture, so it exists only while the controls or a message are on screen.
struct StreamOverlayContent<Panel: View>: View {
    @State private var hovering = false
    @State private var focused = false
    let state: OverlayState
    let notice: StreamOverlayModel.Notice?
    var recordingSince: Date?
    let perform: (OverlayTool) -> Void
    var open: (StreamOverlayModel.Panel) -> Void = { _ in }
    let hide: () -> Void
    /// The pointer or the keyboard focus came to the controls, or left them.
    let engage: (Bool) -> Void
    let expire: (StreamOverlayModel.Notice) -> Void
    @ViewBuilder let panel: (StreamOverlayModel.Panel) -> Panel

    var body: some View {
        ZStack {
            if state.panel == .graphics { page.transition(.opacity) } else { controls.transition(.opacity) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        // Over a game the controls are dark in both appearances of the app.
        .environment(\.colorScheme, .dark)
        .slipAnimation(Slip.Motion.panel, value: state.panel)
        .slipAnimation(Slip.Motion.panel, value: notice)
        .onChange(of: hovering || focused) { _, engaged in engage(engaged) }
        .onChange(of: state.visible) { _, visible in
            // The view stays alive while it is out of the window, where the pointer can't be seen leaving.
            if !visible { hovering = false }
        }
        .onChange(of: state.panel == .graphics) { _, covered in
            // The toolbar leaves without reporting that the pointer and the focus left it.
            if covered { hovering = false; focused = false }
        }
        .task(id: notice?.id) {
            guard let notice else { return }
            AccessibilityNotification.Announcement([notice.text, notice.detail].compactMap { $0 }.joined(separator: ". ")).post()
            do { try await Task.sleep(for: .seconds(max(0, notice.until.timeIntervalSinceNow))) } catch { return }
            expire(notice)
        }
    }

    /// The stream's messages, such as a lost connection, still show above the page.
    private var page: some View {
        panel(.graphics).overlay(alignment: .top) {
            if let notice { OverlayNoticeView(notice: notice, open: open).padding(.top, 108).transition(.opacity) }
        }
    }

    private var controls: some View {
        ZStack {
            Color.clear.contentShape(Rectangle()).onTapGesture(perform: hide)
                .accessibilityElement().accessibilityAddTraits(.isButton).accessibilityLabel(L("Hide controls"))
                .accessibilityAction(.default, hide).accessibilitySortPriority(-1)
            if state.panel == .performance {
                panel(.performance).modifier(Tracked(hovering: $hovering))
                    // The statistics in the picture start in the top left corner.
                    .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: state.pictureStatistics ? .topTrailing : .topLeading)
            }
            // One container: the glass pieces share a sample of the picture and flow into each other.
            GlassEffectContainer(spacing: 10) { VStack(spacing: 0) {
                Spacer(minLength: 0)
                if let notice {
                    OverlayNoticeView(notice: notice, open: open).modifier(Tracked(hovering: $hovering)).padding(.bottom, panelAbove == nil ? 17 : 12)
                } else if let recordingSince, panelAbove == nil {
                    RecordingPill(since: recordingSince).padding(.bottom, 17)
                }
                if let panelAbove { panel(panelAbove).modifier(Tracked(hovering: $hovering)).padding(.bottom, 17) }
                OverlayToolbar(state: state, showsHints: (state.panel == nil || state.panel == .performance) && notice == nil && recordingSince == nil, perform: perform, focused: $focused)
                    .modifier(Tracked(hovering: $hovering))
            } }
            .padding(.bottom, 30)
            if state.panel == .leave { panel(.leave).modifier(Tracked(hovering: $hovering)) }
        }
    }

    private var panelAbove: StreamOverlayModel.Panel? {
        switch state.panel {
        case .display, .controller, .audio: state.panel
        case .graphics, .performance, .leave, .microphone, nil: nil
        }
    }
}

private struct Tracked: ViewModifier {
    @Binding var hovering: Bool

    /// Every move counts, so a pointer that was already here when the controls came back is noticed too.
    func body(content: Content) -> some View {
        content.onContinuousHover { phase in
            switch phase {
            case .active: if !hovering { hovering = true }
            case .ended: hovering = false
            }
        }
        .transition(.opacity)
    }
}

extension View {
    /// The glass plate under every piece of the overlay. The wash keeps white text legible over a bright picture.
    func overlayPlate(radius: CGFloat = Slip.Radius.panel) -> some View {
        slipGlass(RoundedRectangle(cornerRadius: radius, style: .continuous), wash: Slip.Palette.ink, opacity: 0.5)
    }
}

/// The answer to the last action. One that names a setting or a device is a button that opens its panel.
private struct OverlayNoticeView: View {
    let notice: StreamOverlayModel.Notice
    let open: (StreamOverlayModel.Panel) -> Void

    var body: some View {
        if let panel = notice.opens {
            Button { open(panel) } label: { pill }
                .buttonStyle(SlipPlainButtonStyle(radius: Slip.Radius.button)).focusEffectDisabled()
                .accessibilityHint(L("Opens its settings"))
        } else {
            pill.allowsHitTesting(false).accessibilityElement(children: .combine)
        }
    }

    private var pill: some View {
        SlipMessagePill(text: [notice.text, detail].compactMap { $0 }.joined(separator: "   ·   ")).frame(maxWidth: 640)
    }

    /// Where a screenshot went is only spoken; Settings opens the folder.
    private var detail: String? { notice.tool == .capture ? nil : notice.detail
    }
}

/// How long the recording in progress has run.
private struct RecordingPill: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            SlipMessagePill(text: L("Recording##overlay") + "   ·   " + ReadingText.elapsed(context.date.timeIntervalSince(since))).monospacedDigit()
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .transition(.opacity)
    }
}
