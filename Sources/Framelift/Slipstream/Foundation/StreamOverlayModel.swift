// SPDX-License-Identifier: AGPL-3.0-only
import Combine
import Foundation

/// What the controls over the running stream show. It holds view state only; every action goes through AppModel
/// and StreamCoordinator.
@MainActor
final class StreamOverlayModel: ObservableObject {
    enum Panel: Equatable {
        case graphics, display, performance, controller, audio, microphone, leave
    }

    /// A short answer to an action, shown above the toolbar for a few seconds.
    struct Notice: Equatable, Identifiable {
        let id = UUID()
        var text: String
        var detail: String?
        /// English text for the notice line in the picture, which has Latin glyphs only. It takes over when the
        /// controls hide before the notice has run out.
        var pictureText: String?
        /// The button that caused it, lit while the notice shows.
        var tool: OverlayTool?
        /// What a click on it opens.
        var opens: Panel?
        var until: Date
    }

    /// Set by the stream window; the controls' view is out of the window while false.
    @Published var visible = false
    /// `.graphics` is a page that covers the picture, the others lie over it.
    @Published var panel: Panel? {
        didSet {
            if oldValue == .graphics, panel != .graphics {
                advancedGraphics = false
                onGraphicsClosed?()
            }
            updateHold()
        }
    }
    /// The Graphics page shows its second page.
    @Published var advancedGraphics = false
    /// Performance readings: one line, or every row.
    @Published var expandedReadings = false
    @Published private(set) var notice: Notice?
    /// When the recording in progress began.
    @Published private(set) var recordingSince: Date?
    /// Follows the recording for as long as one stream's controls exist.
    var recordingObserver: AnyCancellable?
    /// The button pressed last. The next notice is its answer: some, such as a screenshot's, take a moment.
    var acted: OverlayTool?
    /// The pointer or the keyboard focus is on the controls.
    var engaged = false { didSet { updateHold() } }

    var onHoldChanged: ((Bool) -> Void)?
    /// Called before the page leaves the view.
    var onGraphicsClosed: (() -> Void)?
    private var held = false

    func toggle(_ target: Panel) { panel = panel == target ? nil : target }

    /// The readings open as one line, then with every row, then close.
    func cycleReadings() {
        if panel != .performance {
            expandedReadings = false
            panel = .performance
        } else if !expandedReadings {
            expandedReadings = true
        } else {
            panel = nil
        }
    }

    /// Esc: from the second Graphics page to the first, then out of whatever is open. False when nothing was.
    func stepBack() -> Bool {
        guard panel != nil else { return false }
        if advancedGraphics { advancedGraphics = false } else { panel = nil }
        return true
    }

    /// The notice that shows a device or a setting opens its panel; pressed while its panel is open, that closes.
    func open(_ target: Panel) {
        notice = nil
        acted = nil
        panel = target
    }

    func show(_ text: String, detail: String? = nil, pictureText: String? = nil, opens: Panel? = nil, seconds: Double = 2, now: Date = Date()) {
        notice = Notice(text: text, detail: detail, pictureText: pictureText, tool: acted, opens: opens, until: now.addingTimeInterval(seconds))
        acted = nil
    }

    /// While recording, the running time says what "Recording" would.
    var shownNotice: Notice? { recordingSince != nil && saysRecording ? nil : notice }
    private var saysRecording: Bool { notice?.text == L("Recording") }

    func recordingChanged(_ recording: Bool, now: Date = Date()) {
        // Hidden until now, it was never timed out.
        if !recording, saysRecording { notice = nil }
        recordingSince = recording ? now : nil
    }

    /// Removes `expired`, unless a newer notice has replaced it.
    func clear(_ expired: Notice) {
        if notice?.id == expired.id { notice = nil }
    }

    /// The controls left the window: nothing of them is hovered, focused or open any more. A stale `engaged` would
    /// keep the next appearance from ever reporting a change. Returns the notice that was still showing.
    @discardableResult
    func controlsHidden() -> Notice? {
        defer { notice = nil }
        visible = false
        panel = nil
        engaged = false
        acted = nil
        return notice
    }

    func reset() {
        notice = nil
        panel = nil
        engaged = false
        visible = false
        expandedReadings = false
        recordingSince = nil
        recordingObserver = nil
        acted = nil
        onHoldChanged = nil
        onGraphicsClosed = nil
        held = false
    }

    private func updateHold() {
        let next = panel != nil || engaged
        guard next != held else { return }
        held = next
        onHoldChanged?(next)
    }
}
