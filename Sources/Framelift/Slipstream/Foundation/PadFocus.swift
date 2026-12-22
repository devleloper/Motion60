// SPDX-License-Identifier: AGPL-3.0-only
// The app's own menus from a controller. Every control draws a SlipFocusRing, and the ring tells PadFocus where the
// control is. PadFocus moves between them by their places on screen and presses them with an ordinary click, so a
// control needs no code of its own and a disabled one stays out of reach.
import AppKit
import Controllers
import SwiftUI

/// One control a controller can reach.
@MainActor @Observable
final class PadTarget {
    enum Role {
        case standard
        /// The page's main button, where the selection starts.
        case primary
        /// In the sidebar.
        case navigation
    }

    fileprivate(set) var isFocused = false { didSet { marker?.isHidden = !isFocused } }
    @ObservationIgnored weak var view: NSView?
    /// Nil for something that only looks like a control.
    @ObservationIgnored var role: Role? = .standard
    @ObservationIgnored var isEnabled = true
    /// One step down (-1) or up (1), for a control that left and right change.
    @ObservationIgnored var adjust: ((Double) -> Void)?
    /// The ring of a system button, which has no SlipFocusRing.
    @ObservationIgnored fileprivate var marker: NSView?
}

extension EnvironmentValues {
    @Entry var padRole: PadTarget.Role? = .standard
}

/// Tells PadFocus where the control under it is.
struct PadAnchor: NSViewRepresentable {
    @Environment(\.isEnabled) private var enabled
    let target: PadTarget
    let role: PadTarget.Role?
    let adjust: ((Double) -> Void)?

    final class Anchor: NSView {
        var target: PadTarget?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let target { PadFocus.shared.changed(target) }
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.target = target
        target.view = view
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) {
        target.role = role
        target.adjust = adjust
        guard target.isEnabled != enabled else { return }
        target.isEnabled = enabled
        PadFocus.shared.changed(target)
    }
}

@MainActor @Observable
final class PadFocus {
    static let shared = PadFocus()
    /// Marks this class's own clicks, which must not count as the user's mouse.
    private static let clickNumber = -60

    /// The main window. Only it, its sheets and its popovers follow the controller.
    @ObservationIgnored weak var root: NSWindow?
    /// Opens the screen before (-1) or after (1) the current one; false when there is none.
    @ObservationIgnored var switchScreen: ((Int) -> Bool)?

    /// A game is on the screen, or comes back after a dropped connection: the controller is still the game's.
    @ObservationIgnored var isInGame: () -> Bool = { false }

    private let targets = NSHashTable<PadTarget>.weakObjects()
    /// The buttons of a system alert, for as long as it is open.
    @ObservationIgnored private var alert: (window: NSWindow, buttons: [PadTarget])?
    @ObservationIgnored private var current: PadTarget?
    /// The last selection in the main window, to return to from a sheet.
    @ObservationIgnored private weak var beforeSheet: PadTarget?
    /// The ring shows from the first command until the mouse or the keyboard is used.
    private(set) var isShown = false
    @ObservationIgnored private var openMenus = 0
    @ObservationIgnored private var settling: DispatchWorkItem?
    /// Another screen is coming in and the old one's controls are still there.
    @ObservationIgnored private var isSwitching = false

    private init() {
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ action: @escaping @MainActor (PadFocus) -> Void) {
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }
        }
        observe(NSMenu.didBeginTrackingNotification) { $0.openMenus += 1 }
        observe(NSMenu.didEndTrackingNotification) { $0.openMenus = max(0, $0.openMenus - 1) }
        observe(NSWindow.willBeginSheetNotification) { $0.settleSoon() }
        observe(NSWindow.didEndSheetNotification) { $0.settleSoon() }
        NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.noticed(event) }
            return event
        }
    }

    /// From any thread. An open menu runs the main run loop in its own mode, which the main queue doesn't reach.
    nonisolated static func post(_ command: PadCommand) {
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { shared.handle(command) } }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    // MARK: Commands

    func handle(_ command: PadCommand) {
        guard NSApp.isActive, !isInGame() else { return }
        if openMenus > 0 { return pressInMenu(command) }
        guard let window = scope else { return }
        NSCursor.setHiddenUntilMouseMoves(true)
        switch command {
        case .back: _ = Self.key(.escape, in: window).map(window.performKeyEquivalent)
        case .previousScreen, .nextScreen:
            guard window === root, switchScreen?(command == .nextScreen ? 1 : -1) == true else { return }
            // The new page's main control gets the selection once the old page has gone (Slip.Motion.panel).
            focus(nil)
            beforeSheet = nil
            isShown = true
            isSwitching = true
            settle(after: 0.4)
        case _ where isSwitching: break
        case .select:
            guard let target = shownTarget(in: window), let view = target.view else { return show(in: window) }
            // Scrolled out of sight: back to it first, so a press never lands on what nobody sees.
            if view.visibleRect.contains(CGPoint(x: view.bounds.midX, y: view.bounds.midY)) { click(target) } else { focus(target) }
        case .up, .down, .left, .right:
            guard let target = shownTarget(in: window) else { return show(in: window) }
            if let adjust = target.adjust, command == .left || command == .right { return adjust(command == .left ? -1 : 1) }
            move(command, from: target, in: window)
        }
    }

    private func move(_ command: PadCommand, from target: PadTarget, in window: NSWindow) {
        guard let view = target.view else { return }
        let vertical = command == .up || command == .down
        // Up and down stay in the sidebar or in the page.
        let others = reachable(in: window).filter { $0 !== target && (!vertical || ($0.role == .navigation) == (target.role == .navigation)) }
        func next(_ group: [PadTarget]) -> PadTarget? {
            Self.next(from: Self.frame(target), command, among: group.map(Self.frame)).map { group[$0] }
        }
        // A page scrolls to its end before the selection leaves it.
        if vertical, let scroll = view.enclosingScrollView {
            if let next = next(others.filter { $0.view?.enclosingScrollView === scroll }) { return focus(next) }
            if Self.scroll(scroll, command == .up ? -1 : 1) { return }
        }
        if let next = next(others.filter(Self.isInView)) { return focus(next) }
        // Nothing but text that way, such as the help above its Done button.
        if vertical, target.role != .navigation, let page = Self.page(in: window) { _ = Self.scroll(page, command == .up ? -1 : 1) }
    }

    /// The nearest of `frames` in a direction, in window coordinates. Up and down go row by row, wherever in the row its
    /// control is; left and right stay in the row if they can.
    static func next(from: CGRect, _ command: PadCommand, among frames: [CGRect]) -> Int? {
        func score(_ to: CGRect) -> CGFloat? {
            let ahead: CGFloat, aside: CGFloat, off: CGFloat, turn: CGFloat
            switch command {
            case .left, .right:
                // A row can have a button of its own inside it.
                if from.contains(to) || to.contains(from) {
                    ahead = command == .left ? from.midX - to.midX : to.midX - from.midX
                } else {
                    ahead = command == .left ? from.minX - to.maxX : to.minX - from.maxX
                }
                aside = max(0, to.minY - from.maxY, from.minY - to.maxY)
                off = abs(to.midY - from.midY)
                turn = 3
            case .up, .down:
                ahead = command == .up ? to.minY - from.maxY : from.minY - to.maxY
                aside = max(0, to.minX - from.maxX, from.minX - to.maxX)
                off = abs(to.midX - from.midX)
                turn = 0.05
            default: return nil
            }
            // Rings of neighbours can overlap a little.
            return ahead < -6 ? nil : max(0, ahead) + turn * (aside + 0.1 * off)
        }
        return frames.indices.compactMap { index in score(frames[index]).map { (index, $0) } }.min { $0.1 < $1.1 }?.0
    }

    // MARK: Selection

    /// A control came, went, or became enabled or disabled.
    func changed(_ target: PadTarget) {
        if target.view?.window != nil { targets.add(target) }
        settleSoon()
    }

    /// The selection never stays on something that is gone. Later, when the new page has its layout.
    private func settleSoon() {
        if isShown, settling == nil { settle(after: 0.15) }
    }

    private func settle(after delay: TimeInterval) {
        settling?.cancel()
        let work = DispatchWorkItem { [self] in
            settling = nil
            isSwitching = false
            guard isShown, let window = scope, shownTarget(in: window) == nil else { return }
            show(in: window)
        }
        settling = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func shownTarget(in window: NSWindow) -> PadTarget? {
        guard isShown, let current, Self.isReachable(current, in: window) else { return nil }
        return current
    }

    /// Shows the ring, where it was if it can.
    private func show(in window: NSWindow) {
        isShown = true
        focus(choice(in: window))
    }

    private func choice(in window: NSWindow) -> PadTarget? {
        let choices = reachable(in: window)
        if let current, choices.contains(where: { $0 === current }) { return current }
        if window === root, let beforeSheet, choices.contains(where: { $0 === beforeSheet }) { return beforeSheet }
        // Disabled where it stands, such as a button that has started its work: the nearest one takes over. Without a
        // sidebar the whole page has been covered, and the new one starts at its main button.
        let isCovered = window === root && !choices.contains { $0.role == .navigation }
        if !isCovered, let current, let view = current.view, view.window === window {
            let from = Self.frame(current)
            return choices.min { Self.distance(from, Self.frame($0)) < Self.distance(from, Self.frame($1)) }
        }
        let visible = choices.filter(Self.isInView)
        let content = visible.filter { $0.role != .navigation }
        return content.first { $0.role == .primary } ?? (content.isEmpty ? visible : content).min {
            let a = Self.frame($0), b = Self.frame($1)
            return abs(a.midY - b.midY) > 8 ? a.midY > b.midY : a.minX < b.minX
        }
    }

    private func focus(_ target: PadTarget?) {
        if target !== current { current?.isFocused = false }
        current = target
        guard let target, let view = target.view else { return }
        if view.window === root { beforeSheet = target }
        target.isFocused = true
        // With room for the row around the control and a title above it.
        view.scrollToVisible(view.bounds.insetBy(dx: 0, dy: -48))
    }

    private func hide() {
        isShown = false
        current?.isFocused = false
    }

    private func noticed(_ event: NSEvent) {
        guard isShown, openMenus == 0 else { return }
        switch event.type {
        case .mouseMoved where event.deltaX == 0 && event.deltaY == 0: return
        case .leftMouseDown where event.eventNumber == Self.clickNumber: return
        default: hide()
        }
    }

    // MARK: Windows

    /// The window the controller drives: the main one, or what is open over it. Nil while another window has the keyboard.
    private var scope: NSWindow? {
        guard var window = root, window.isVisible else { return nil }
        var isKey = window.isKeyWindow
        while let above = window.attachedSheet ?? window.childWindows?.last(where: { child in
            child.isVisible && targets.allObjects.contains { Self.isReachable($0, in: child) }
        }) {
            window = above
            isKey = isKey || window.isKeyWindow
        }
        return isKey ? window : nil
    }

    private func reachable(in window: NSWindow) -> [PadTarget] {
        let own = targets.allObjects.filter { Self.isReachable($0, in: window) }
        if !own.isEmpty || window === root {
            alert = nil
            return own
        }
        if alert?.window !== window { alert = (window, Self.targets(for: Self.buttons(in: window.contentView))) }
        return alert?.buttons.filter { Self.isReachable($0, in: window) } ?? []
    }

    private static func isReachable(_ target: PadTarget, in window: NSWindow) -> Bool {
        guard target.isEnabled, target.role != nil, let view = target.view else { return false }
        return view.window === window && !view.isHiddenOrHasHiddenAncestor && !view.bounds.isEmpty
    }

    /// Whole, not scrolled out of sight.
    private static func isInView(_ target: PadTarget) -> Bool {
        target.view.map { $0.visibleRect.height > $0.bounds.height - 1 } == true
    }

    private static func buttons(in view: NSView?) -> [NSButton] {
        guard let view, !view.isHidden else { return [] }
        if let button = view as? NSButton { return button.isEnabled ? [button] : [] }
        return view.subviews.flatMap(buttons)
    }

    /// The selection starts at the alert's own default, but never at a button that deletes something.
    private static func targets(for buttons: [NSButton]) -> [PadTarget] {
        let start = buttons.first { $0.keyEquivalent == "\r" && !$0.hasDestructiveAction } ?? buttons.first { $0.keyEquivalent == "\u{1b}" }
        return buttons.map { target($0, role: $0 === start ? .primary : .standard) }
    }

    private static func target(_ button: NSButton, role: PadTarget.Role) -> PadTarget {
        let ring = NSView(frame: button.bounds)
        ring.autoresizingMask = [.width, .height]
        ring.wantsLayer = true
        ring.layer?.borderWidth = 3
        ring.layer?.borderColor = NSColor.keyboardFocusIndicatorColor.withAlphaComponent(1).cgColor
        ring.layer?.cornerRadius = min(button.bounds.height / 2, 14)
        ring.isHidden = true
        button.addSubview(ring)
        let target = PadTarget()
        target.view = button
        target.marker = ring
        target.role = role
        return target
    }

    // MARK: Events

    private func click(_ target: PadTarget) {
        guard let view = target.view, let window = view.window else { return }
        if let button = view as? NSButton { return button.performClick(nil) }
        let place = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: Self.clickNumber, clickCount: 1,
                               pressure: type == .leftMouseDown ? 1 : 0).map { NSApp.postEvent($0, atStart: false) }
        }
    }

    private enum Key: UInt16 {
        case escape = 53, enter = 36, left = 123, right = 124, down = 125, up = 126

        var characters: String {
            switch self {
            case .escape: "\u{1b}"
            case .enter: "\r"
            case .left: "\u{F702}"
            case .right: "\u{F703}"
            case .down: "\u{F701}"
            case .up: "\u{F700}"
            }
        }
    }

    private static func key(_ key: Key, in window: NSWindow?) -> NSEvent? {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: key.rawValue > 100 ? [.numericPad, .function] : [],
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0, context: nil,
                         characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.rawValue)
    }

    /// A native menu already understands the keyboard.
    private func pressInMenu(_ command: PadCommand) {
        let key: Key
        switch command {
        case .up: key = .up
        case .down: key = .down
        case .left: key = .left
        case .right: key = .right
        case .select: key = .enter
        case .back: key = .escape
        case .previousScreen, .nextScreen: return
        }
        Self.key(key, in: root).map { NSApp.postEvent($0, atStart: false) }
    }

    // MARK: Geometry

    /// In window coordinates, where up is more.
    private static func frame(_ target: PadTarget) -> CGRect { target.view.map { $0.convert($0.bounds, to: nil) } ?? .zero }

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat { hypot(a.midX - b.midX, a.midY - b.midY) }

    /// The largest part of a window that has more than it shows.
    private static func page(in window: NSWindow) -> NSScrollView? {
        func pages(_ view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return (scroll.documentView?.frame.height ?? 0) > scroll.contentView.bounds.height + 1 ? [scroll] : [] }
            return view.isHidden ? [] : view.subviews.flatMap(pages)
        }
        return window.contentView.map(pages)?.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// Scrolls a page of text on by a step; false at its end.
    private static func scroll(_ view: NSScrollView, _ direction: CGFloat) -> Bool {
        guard let document = view.documentView else { return false }
        let clip = view.contentView
        let end = max(0, document.frame.height - clip.bounds.height)
        let step = (document.isFlipped ? direction : -direction) * 120
        let y = min(end, max(0, clip.bounds.minY + step))
        guard abs(y - clip.bounds.minY) > 1 else { return false }
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
        view.reflectScrolledClipView(clip)
        return true
    }
}
