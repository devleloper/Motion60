// SPDX-License-Identifier: AGPL-3.0-only
// Stream window: native fullscreen on the chosen display, hidden cursor, and the stream's keyboard
// shortcuts. Every other key event passes through untouched; controller input never comes here.
import AppKit
import RemotePlay
import SwiftUI

@MainActor
package protocol StreamWindowDelegate: AnyObject {
    /// Cmd+Shift+Q / window closed by the user, and Esc when the window has no controls.
    func streamWindowRequestedLeave()
    /// Esc: show the stream controls, or close what they have open.
    func streamWindowPressedEscape()
    /// The controls appeared or left; while they are away their view isn't in the window at all.
    func streamWindowControlsChanged(visible: Bool)
    /// The window finished entering or leaving full screen, by any route.
    func streamWindowFullscreenChanged(_ fullscreen: Bool)
    func streamWindowToggledOverlay(_ visible: Bool)
    /// Cmd+Shift+L: arm/disarm the latency probe (the user presses Options).
    func streamWindowToggledLatencyProbe()
    /// Cmd+Shift+B: before/after comparison (the stream as it arrives vs the processed picture).
    func streamWindowToggledCompare()
}

extension StreamWindowDelegate {
    package func streamWindowPressedEscape() { streamWindowRequestedLeave() }
    package func streamWindowControlsChanged(visible: Bool) {}
    package func streamWindowFullscreenChanged(_ fullscreen: Bool) {}
}

/// The passcode question in the app's language, which this module doesn't know.
package struct LoginPromptText {
    package var title = "PS5 Login Passcode"
    package var message = "Enter your PS5 user’s four-digit passcode."
    package var signIn = "Sign In"
    package var cancel = "Cancel"
    package init() {}
}

/// Fullscreen windows need key status for shortcuts.
private final class StreamWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Holds the controls and takes clicks only while they are shown: they stay in the window for the length of their
/// fade, and a click then belongs to the picture.
final class ControlsHost: NSView {
    var acceptsClicks = false
    override func hitTest(_ point: NSPoint) -> NSView? { acceptsClicks ? super.hitTest(point) : nil }
    override func resizeSubviews(withOldSize oldSize: NSSize) { subviews.forEach { $0.frame = bounds } }

    /// Tab: to the first control, then from one to the next. The hosting view itself takes no focus, and the
    /// window's own key loop doesn't reach a view that was added later.
    func moveFocus(backward: Bool) {
        guard let window, let content = subviews.first else { return }
        // SwiftUI links its key views forwards only, so the order is collected first. The hosting view loses its link to
        // them when a page has taken the toolbar's place and left again.
        var stops: [NSView] = []
        var next = content.nextValidKeyView ?? firstKeyView(in: content)
        while let view = next, view !== content, view.isDescendant(of: self), !stops.contains(view), stops.count < 100 {
            stops.append(view)
            next = view.nextValidKeyView
        }
        guard !stops.isEmpty else { return }
        let current = (window.firstResponder as? NSView).flatMap(stops.firstIndex)
        let target = current.map { ($0 + (backward ? stops.count - 1 : 1)) % stops.count } ?? (backward ? stops.count - 1 : 0)
        window.makeFirstResponder(stops[target])
    }

    private func firstKeyView(in view: NSView) -> NSView? {
        for child in view.subviews {
            if child.canBecomeKeyView { return child }
            if let found = firstKeyView(in: child) { return found }
        }
        return nil
    }
}

@MainActor
package final class StreamWindowController: NSObject, NSWindowDelegate {
    package let presenterView: MetalPresenterView
    package weak var delegate: StreamWindowDelegate?

    private let window: StreamWindow
    private weak var loginParent: NSWindow?
    private weak var loginPrompt: NSWindow?
    private weak var loginPromptParent: NSWindow?
    package private(set) var hasShown = false
    private let wantsFullscreen: Bool
    package var overlayVisible: Bool
    private var eventMonitor: Any?
    private var menuObservers: [NSObjectProtocol] = []
    private var trackingMenu = false
    private var cursorHidden = false
    private var closingProgrammatically = false
    private var didClose = false
    private let targetScreen: NSScreen
    /// Puts the stream's display on a multiple of 60 Hz while the window is up.
    private let refreshMatcher = DisplayRefreshMatcher()
    /// Debug logs on: the latency probe (Cmd+Shift+L) is available.
    private let debugTools: Bool

    /// Drawn above the picture while shown and removed from the window otherwise, so play keeps the
    /// presenter's layer alone in the window and the direct display path stays possible.
    private var controlsView: ControlsHost?
    package private(set) var controlsVisible = false
    /// Keeps the controls up: an open panel, the pointer over them, keyboard focus in them or VoiceOver.
    package var controlsHeld = false { didSet { if controlsHeld != oldValue { scheduleControlsHide() } } }
    private var controlsHide: DispatchWorkItem?
    private var lastPointer: NSPoint?
    static let controlsHideDelay: TimeInterval = 3

    package init(settings: StreamSettings, title: String, debugTools: Bool, loginParent: NSWindow?) {
        self.loginParent = loginParent
        let screen = settings.targetDisplayID.flatMap(DisplayCatalog.screen(for:)) ?? NSScreen.main ?? NSScreen.screens[0]
        targetScreen = screen
        wantsFullscreen = settings.fullscreen
        overlayVisible = settings.showOverlay
        self.debugTools = debugTools

        // 16:9 window centred on the target screen; fullscreen then expands it on that same screen.
        let visible = screen.visibleFrame
        let width = min(visible.width * 0.8, 1600)
        let size = NSSize(width: width, height: (width * 9 / 16).rounded())
        let origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)

        // No `screen:` argument: with one, AppKit treats the rect as relative to that screen's origin and a
        // TV to the right of the laptop would get its offset applied twice. This rect is global.
        window = StreamWindow(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        presenterView = MetalPresenterView(frame: NSRect(origin: .zero, size: size), settings: settings)
        super.init()

        window.title = title
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        // The game's window and its alerts stay dark in both appearances of the app.
        window.appearance = NSAppearance(named: .darkAqua)
        window.collectionBehavior = [.fullScreenPrimary, .managed]
        window.contentAspectRatio = NSSize(width: 16, height: 9)
        window.contentMinSize = NSSize(width: 854, height: 480)  // room for the controls
        window.tabbingMode = .disallowed
        window.delegate = self

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        presenterView.autoresizingMask = [.width, .height]
        presenterView.frame = container.bounds
        container.addSubview(presenterView)
        if presenterView.fixedPixels != nil {
            // Keep a fixed 16:9 drawable undistorted even on a 16:10 or ultrawide display.
            let v = presenterView
            v.translatesAutoresizingMaskIntoConstraints = false
            let fillWidth = v.widthAnchor.constraint(equalTo: container.widthAnchor)
            fillWidth.priority = .defaultHigh
            NSLayoutConstraint.activate([
                v.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                v.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                v.widthAnchor.constraint(equalTo: v.heightAnchor, multiplier: 16.0 / 9.0),
                v.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor),
                v.heightAnchor.constraint(lessThanOrEqualTo: container.heightAnchor),
                fillWidth
            ])
        }
        window.contentView = container
    }

    /// The screen the stream is actually on (may differ from the request if AppKit moved the window).
    package var screen: NSScreen { window.screen ?? targetScreen }

    package func show() {
        guard !hasShown, !closingProgrammatically else { return }
        hasShown = true
        // Fullscreen happens on whichever screen holds the window, so make sure it's the target first.
        if window.screen != targetScreen {
            let frame = window.frame
            let visible = targetScreen.visibleFrame
            window.setFrameOrigin(NSPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2))
        }
        // Before the window and fullscreen appear: a mode switch can blank the display briefly.
        refreshMatcher.match(window.screen ?? targetScreen)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        installEventMonitor()
        hideCursor()
        if wantsFullscreen, !window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
    }

    package func close() {
        guard !closingProgrammatically else { return }
        closingProgrammatically = true
        dismissLoginPrompt()
        teardownInput()
        guard window.styleMask.contains(.fullScreen) else { return finishClose() }
        // Leave fullscreen first so the Space animates away instead of leaving an empty black Space.
        window.toggleFullScreen(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.finishClose() }
    }

    private func finishClose() {
        guard !didClose else { return }
        didClose = true
        window.orderOut(nil)
        window.close()
    }

    // MARK: Controls

    package func installControls(_ view: NSView) {
        let host = ControlsHost(frame: view.frame)
        host.addSubview(view)
        controlsView = host
        window.acceptsMouseMovedEvents = true
    }

    package var isFullscreen: Bool { window.styleMask.contains(.fullScreen) }

    package func toggleFullscreen() {
        guard hasShown, !closingProgrammatically else { return }
        window.toggleFullScreen(nil)
    }

    /// Brings a running stream back in front of the main window.
    package func focus() {
        guard hasShown, !closingProgrammatically else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    package func setControlsVisible(_ visible: Bool) {
        guard let controlsView, let container = window.contentView, hasShown, !closingProgrammatically || !visible else { return }
        if visible {
            guard !controlsVisible else { return scheduleControlsHide() }
            controlsVisible = true
            controlsView.acceptsClicks = true
            scheduleControlsHide()
            showCursor()
            if controlsView.superview == nil {
                controlsView.frame = container.bounds
                controlsView.autoresizingMask = [.width, .height]
                controlsView.alphaValue = 0
                container.addSubview(controlsView, positioned: .above, relativeTo: presenterView)
            }
            fadeControls(to: 1) {}
        } else {
            controlsHide?.cancel()
            guard controlsVisible else { return }
            controlsVisible = false
            controlsView.acceptsClicks = false
            controlsHeld = false
            if window.isKeyWindow { hideCursor() }
            window.makeFirstResponder(nil)
            fadeControls(to: 0) { [weak self] in
                guard let self, !self.controlsVisible else { return }
                self.controlsView?.removeFromSuperview()
            }
        }
        delegate?.streamWindowControlsChanged(visible: visible)
    }

    /// Before a part of the controls that has the keyboard focus goes away. SwiftUI would hand the focus to the toolbar,
    /// and the controls would then stay up over the game.
    package func releaseFocus() { window.makeFirstResponder(nil) }

    private func fadeControls(to alpha: CGFloat, then finished: @escaping @MainActor () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.1 : 0.2
            controlsView?.animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated(finished)
        }
    }

    private func scheduleControlsHide() {
        controlsHide?.cancel()
        guard controlsVisible, !controlsHeld, !NSWorkspace.shared.isVoiceOverEnabled else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Hiding would also hide the cursor over the open menu.
            if self.trackingMenu { self.scheduleControlsHide() } else { self.setControlsVisible(false) }
        }
        controlsHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.controlsHideDelay, execute: work)
    }

    /// Mouse events are observed, never swallowed. A deliberate move or a click shows the controls.
    private func pointerEvent(_ event: NSEvent) {
        guard controlsView != nil else { return }
        if event.type == .leftMouseDown {
            // With the controls up, their view decides what a click on the picture does.
            guard !controlsVisible, event.locationInWindow.y < window.contentLayoutRect.maxY else { return }
            // After this event has gone to the picture: shown now, the controls would get the same click and close again.
            DispatchQueue.main.async { [weak self] in self?.setControlsVisible(true) }
            return
        }
        let point = event.locationInWindow
        defer { lastPointer = point }
        guard let last = lastPointer else { return }
        if controlsVisible {
            scheduleControlsHide()
        } else if hypot(point.x - last.x, point.y - last.y) > 3 {
            setControlsVisible(true)
        }
    }

    // MARK: Cursor (balanced hide/unhide)

    private func hideCursor() {
        guard !cursorHidden else { return }
        NSCursor.hide()
        cursorHidden = true
    }

    private func showCursor() {
        guard cursorHidden else { return }
        NSCursor.unhide()
        cursorHidden = false
    }

    // MARK: Login prompt

    /// The PSN login passcode (4 digits) the console asks for when the user has one set.
    package func promptForLoginPin(_ text: LoginPromptText = LoginPromptText(), completion: @escaping (String?) -> Void) {
        guard loginPrompt == nil, !closingProgrammatically else { return }
        let parent =
            hasShown
            ? window
            : (loginParent ?? NSApp.mainWindow ?? NSApp.windows.first { $0 !== window && $0.isVisible && $0.canBecomeKey })
        guard let parent else {
            completion(nil)
            return
        }
        showCursor()
        let alert = NSAlert()
        alert.messageText = text.title
        alert.informativeText = text.message
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: text.signIn)
        alert.addButton(withTitle: text.cancel)
        alert.window.initialFirstResponder = field
        loginPrompt = alert.window
        loginPromptParent = parent
        if !parent.isVisible { parent.makeKeyAndOrderFront(nil) }
        alert.beginSheetModal(for: parent) { [weak self] response in
            self?.loginPrompt = nil
            self?.loginPromptParent = nil
            if let self, self.hasShown, !self.closingProgrammatically, !self.controlsVisible { self.hideCursor() }
            completion(response == .alertFirstButtonReturn ? field.stringValue : nil)
        }
    }

    package func dismissLoginPrompt() {
        guard let prompt = loginPrompt, let parent = loginPromptParent else { return }
        parent.endSheet(prompt, returnCode: .cancel)
    }

    // MARK: Private

    private func installEventMonitor() {
        guard eventMonitor == nil else { return }
        let center = NotificationCenter.default
        menuObservers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.trackingMenu = true }
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.trackingMenu = false }
            }
        ]
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved, .leftMouseDown]) { [weak self] event in
            guard let self, !self.trackingMenu, event.window === self.window, self.window.attachedSheet == nil else { return event }
            guard event.type == .keyDown else {
                self.pointerEvent(event)
                return event
            }
            return self.route(event)
        }
    }

    private func route(_ event: NSEvent) -> NSEvent? {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.keyCode == 53, mods.subtracting([.function, .numericPad]).isEmpty {
            // A held key repeats, and this is a toggle.
            if !event.isARepeat { delegate?.streamWindowPressedEscape() }
            return nil
        }
        if event.keyCode == 48, mods.subtracting(.shift).isEmpty, let controlsView {
            setControlsVisible(true)
            // Controls that were just added have their key views after the next layout.
            DispatchQueue.main.async { controlsView.moveFocus(backward: mods.contains(.shift)) }
            return nil
        }
        // The system's Log Out, which ended the stream in earlier versions: it still does, and never logs out during a game.
        if key == "q", mods == [.command, .shift] {
            delegate?.streamWindowRequestedLeave()
            return nil
        }
        if key == "o", mods == [.command, .shift] {
            overlayVisible.toggle()
            delegate?.streamWindowToggledOverlay(overlayVisible)
            return nil
        }
        if key == "b", mods == [.command, .shift] {
            delegate?.streamWindowToggledCompare()
            return nil
        }
        if event.keyCode == 37, mods == [.command, .shift] {  // L, swallowed without debug logs
            guard debugTools else { return nil }
            delegate?.streamWindowToggledLatencyProbe()
            if !overlayVisible {
                overlayVisible = true  // the probe reports in the overlay
                delegate?.streamWindowToggledOverlay(true)
            }
            return nil
        }
        return event
    }

    private func teardownInput() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        menuObservers.forEach { NotificationCenter.default.removeObserver($0) }
        menuObservers.removeAll()
        trackingMenu = false
        controlsHide?.cancel()
        controlsView?.removeFromSuperview()
        controlsView = nil
        controlsVisible = false
        showCursor()
    }

    // MARK: NSWindowDelegate

    package func windowDidEnterFullScreen(_ notification: Notification) {
        if !closingProgrammatically { delegate?.streamWindowFullscreenChanged(true) }
    }

    package func windowDidExitFullScreen(_ notification: Notification) {
        if closingProgrammatically { finishClose() } else { delegate?.streamWindowFullscreenChanged(false) }
    }

    package func windowDidBecomeKey(_ notification: Notification) {
        if !closingProgrammatically, !controlsVisible { hideCursor() }
    }

    package func windowDidResignKey(_ notification: Notification) { showCursor() }

    package func windowDidChangeScreen(_ notification: Notification) {
        guard hasShown, !closingProgrammatically, let screen = window.screen else { return }
        refreshMatcher.match(screen)
    }

    package func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard closingProgrammatically else {
            // Closing by the red button: let the coordinator stop the session, which then closes us.
            delegate?.streamWindowRequestedLeave()
            return false
        }
        return true
    }

    package func windowWillClose(_ notification: Notification) {
        teardownInput()
        refreshMatcher.restore()
    }
}
