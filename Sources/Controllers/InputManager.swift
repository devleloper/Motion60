// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Combine
import Foundation
import GameController
import RemotePlay

/// The controller options in Settings.
package struct InputSettings: Codable, Equatable, Sendable {
    package var touchpad: TouchpadMode
    package var feedback: DualSenseFeedbackMode
    package var mapping: ControllerMapping
    /// Limits on the console's effects; `.strong` passes them through unchanged.
    package var vibration: ControllerEffectIntensity = .strong { didSet { if vibration != .off { lastVibration = vibration } } }
    package var triggers: ControllerEffectIntensity = .strong { didSet { if triggers != .off { lastTriggers = triggers } } }
    /// The strengths to return to when an effect is switched on again.
    package private(set) var lastVibration = ControllerEffectIntensity.strong
    package private(set) var lastTriggers = ControllerEffectIntensity.strong

    package var vibrationOn: Bool {
        get { vibration != .off }
        set { vibration = newValue ? lastVibration : .off }
    }
    package var triggersOn: Bool {
        get { triggers != .off }
        set { triggers = newValue ? lastTriggers : .off }
    }

    /// The defaults behave like a DualSense connected to the PS5 itself: every effect at full strength, touches and swipes, the usual buttons.
    package init(touchpad: TouchpadMode = .touchAndClick, feedback: DualSenseFeedbackMode = .automatic, mapping: ControllerMapping = ControllerMapping()) {
        self.touchpad = touchpad
        self.feedback = feedback
        self.mapping = mapping
    }

    /// Whether the controller behaves like one connected to the PS5 itself.
    package var matchesConsole: Bool {
        touchpad == .touchAndClick && feedback != .compatible && !(mapping.enabled && ControllerMapping.sources.contains { mapping[$0] != $0 }) && vibration == .strong && triggers == .strong
    }

    /// The defaults again. The user's own button layout stays saved, only switched off.
    package mutating func matchConsole() {
        var mapping = mapping
        mapping.enabled = false
        self = InputSettings(mapping: mapping)
    }

    /// Missing effect limits keep their defaults, so settings saved before they existed still decode.
    package init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        touchpad = try c.decode(TouchpadMode.self, forKey: .touchpad)
        feedback = try c.decode(DualSenseFeedbackMode.self, forKey: .feedback)
        mapping = try c.decode(ControllerMapping.self, forKey: .mapping)
        vibration = (try? c.decodeIfPresent(ControllerEffectIntensity.self, forKey: .vibration)) ?? .strong
        triggers = (try? c.decodeIfPresent(ControllerEffectIntensity.self, forKey: .triggers)) ?? .strong
        func last(_ level: ControllerEffectIntensity, _ key: CodingKeys) -> ControllerEffectIntensity {
            guard level == .off else { return level }
            let saved = (try? c.decodeIfPresent(ControllerEffectIntensity.self, forKey: key)) ?? .strong
            return saved == .off ? .strong : saved
        }
        lastVibration = last(vibration, .lastVibration)
        lastTriggers = last(triggers, .lastTriggers)
    }
}

package final class InputManager: ObservableObject, @unchecked Sendable {
    @Published package private(set) var controllerStatus: ControllerStatus?
    /// The full effects were asked for, but this DualSense gets the standard ones.
    @Published package private(set) var usesFallbackEffects = false
    package var controllerName: String? { controllerStatus?.connected?.name }

    package var sink: ControllerSink? {
        get { sinkLock.lock(); defer { sinkLock.unlock() }; return _sink }
        set { sinkLock.lock(); _sink = newValue; sinkLock.unlock() }
    }

    static let tickHz: Double = 200
    /// Ticks between battery readings: 15 s.
    private static let batteryTicks = 3000

    /// What the settings screen's 3D controller shows. Written from the tick only while a view observes it.
    package let mirror = ControllerMirror()

    /// The controller's commands for the app's own menus, on the input queue. None come while a stream has the
    /// controller. Set it before `start`.
    package var onPadCommand: (@Sendable (PadCommand) -> Void)?

    private let sinkLock = NSLock()
    private var _sink: ControllerSink?
    /// Input sampling and sending only; console feedback runs on ControllerFeedback's own queue.
    private let queue = DispatchQueue(label: "framelift.input", qos: .userInteractive)
    private let feedback = ControllerFeedback()

    // Everything below is owned by `queue`.
    private var running = false
    private var observers: [NSObjectProtocol] = []
    private var timer: DispatchSourceTimer?
    private var controller: GCController?
    private var controllerTransport: DualSenseTransport?
    private var watchedControllers: [GCController] = []
    private var controllerConfirmed = false
    /// The setting the current controller was attached with; a change re-attaches it.
    private var attachedFeedbackMode = DualSenseFeedbackMode.automatic
    private var lastSent: ControllerSnapshot?
    private var timing = InputTiming()
    /// Reset whenever the controller changes or input stops.
    private var snapshotBuilder = ControllerSnapshotBuilder()
    private var navigator = PadNavigator()
    private var inputSettings: InputSettings
    private var ticksToBattery = 0
    private var battery: ControllerBattery?

    package init(settings: InputSettings) {
        inputSettings = settings
        snapshotBuilder.touchpadMode = settings.touchpad
        feedback.setUserIntensity(haptic: settings.vibration, trigger: settings.triggers)
        feedback.onFallback = { [weak self] fallback in
            DispatchQueue.main.async { if self?.usesFallbackEffects != fallback { self?.usesFallbackEffects = fallback } }
        }
    }

    deinit { timer?.cancel() }

    // MARK: Lifecycle

    package func start() {
        GCController.shouldMonitorBackgroundEvents = true
        queue.async { [self] in
            guard !running else { return }
            running = true
            let center = NotificationCenter.default
            observers.append(
                center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: nil) { [weak self] _ in
                    self?.queue.async { self?.refreshControllers() }
                })
            observers.append(
                center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: nil) { [weak self] note in
                    let gone = note.object as? GCController
                    self?.queue.async { self?.refreshControllers(excluding: gone) }
                })
            observers.append(
                center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
                    self?.feedback.appDidBecomeActive()
                })
            refreshControllers()

            let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            let interval = 1.0 / Self.tickHz
            t.schedule(deadline: .now() + interval, repeating: interval, leeway: .microseconds(500))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
        }
    }

    package func stop() {
        queue.sync { [self] in
            guard running else { return }
            running = false
            timer?.cancel()
            timer = nil
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers.removeAll()
            for pad in watchedControllers { pad.extendedGamepad?.valueChangedHandler = nil }
            watchedControllers.removeAll()
            controllerConfirmed = false
            detachController(clearFeedback: true, closeWait: 0.1)
            publishController(nil)
            feedback.forgetTriggers()
            snapshotBuilder.reset()
            send(ControllerSnapshot(), force: true)  // leave the PS5 with a neutral pad
            lastSent = nil
        }
    }

    // MARK: Controller selection

    private func kind(of controller: GCController) -> ControllerIdentity.Kind {
        guard let gamepad = controller.extendedGamepad else { return .other }
        return switch gamepad {
        case is GCDualSenseGamepad: .dualSense
        case is GCDualShockGamepad: .dualShock
        case is GCXboxGamepad: .xbox
        default: .other
        }
    }

    private func rank(_ c: GCController) -> Int {
        switch kind(of: c) {
        case .dualSense: 4
        case .dualShock: 3
        case .xbox: 2
        case .other: 1
        }
    }

    @MainActor
    package func didUnpairDualSense(_ device: PairedDualSense, remaining: [PairedDualSense]) {
        guard var status = controllerStatus, let last = status.lastConnected,
            last.kind == .dualSense, last.name.caseInsensitiveCompare(device.name) == .orderedSame,
            !remaining.contains(where: { $0.name.caseInsensitiveCompare(device.name) == .orderedSame })
        else { return }

        ControllerIdentity.clear()
        status.lastConnected = nil
        controllerStatus = status
    }

    private func publishController(_ connected: ControllerIdentity?) {
        let transport = connected == nil ? nil : controllerTransport?.rawValue
        let battery = connected == nil ? nil : battery
        let connection =
            connected == nil
            ? nil
            : controllerTransport.map { "Connected via \($0.rawValue)" } ?? (connected?.kind == .dualSense ? "Connected · transport unverified" : "Connected")
        DispatchQueue.main.async {
            let last = self.controllerStatus?.lastConnected ?? ControllerIdentity.stored()
            if let connected, connected != last { connected.save() }
            let status = ControllerStatus(connected: connected, lastConnected: connected ?? last, connectionDetail: connection,
                                          transport: transport, battery: battery)
            if self.controllerStatus != status { self.controllerStatus = status }
        }
    }

    private func refreshControllers(excluding disconnected: GCController? = nil) {
        guard running else { return }
        let connected = GCController.controllers().filter { $0 !== disconnected && $0.extendedGamepad != nil }
        if let controller, !connected.contains(where: { $0 === controller }) {
            controllerConfirmed = false
            detachController(clearFeedback: false)
            send(ControllerSnapshot(), force: true)
        }
        let watching = controllerConfirmed ? connected.filter { $0 === controller } : connected
        for pad in watchedControllers where !watching.contains(where: { $0 === pad }) {
            pad.extendedGamepad?.valueChangedHandler = nil
        }
        for pad in watching where !watchedControllers.contains(where: { $0 === pad }) {
            pad.handlerQueue = queue
            pad.extendedGamepad?.valueChangedHandler = { [weak self, weak pad] profile, element in
                guard let self, let pad else { return }
                self.controllerChanged(pad, profile: profile, element: element)
            }
        }
        watchedControllers = watching
        if connected.isEmpty {
            publishController(nil)
            return
        }
        guard !controllerConfirmed, let best = connected.max(by: { rank($0) < rank($1) }),
            best !== controller
        else { return }
        select(best)
    }

    private func controllerChanged(_ candidate: GCController, profile: GCExtendedGamepad, element: GCControllerElement) {
        guard running, watchedControllers.contains(where: { $0 === candidate }) else { return }
        if candidate.input.lastEventTimestamp > 0 { timing.event(latency: candidate.input.lastEventLatency) }
        let buttonPressed =
            (element as? GCControllerButtonInput)?.isPressed == true
            && element !== profile.leftTrigger && element !== profile.rightTrigger
        let dpadPressed =
            element === profile.dpad
            && (profile.dpad.xAxis.value != 0 || profile.dpad.yAxis.value != 0)
        let pressed = buttonPressed || dpadPressed
        if !controllerConfirmed, pressed {
            controllerConfirmed = true
            for pad in watchedControllers where pad !== candidate {
                pad.extendedGamepad?.valueChangedHandler = nil
            }
            watchedControllers = [candidate]
            if candidate !== controller {
                select(candidate)
                return
            }
        }
        if candidate === controller { sendIfChanged() }
    }

    private func select(_ candidate: GCController) {
        if controller != nil {
            detachController(clearFeedback: true)
            send(ControllerSnapshot(), force: false)
        }
        attach(candidate)
    }

    private func attach(_ c: GCController) {
        controller = c
        controllerTransport = nil
        c.playerIndex = .index1
        if let pad = c.extendedGamepad {
            // PS / Create / Share must reach the PS5 instead of triggering macOS gestures
            // (Launchpad / screenshot / game overlay).
            for button in [pad.buttonHome, pad.buttonOptions, pad.buttonMenu] {
                button?.preferredSystemGestureState = .disabled
            }
            if let xbox = pad as? GCXboxGamepad { xbox.buttonShare?.preferredSystemGestureState = .disabled }
        }
        if let motion = c.motion, motion.sensorsRequireManualActivation {
            motion.sensorsActive = true
        }
        snapshotBuilder.reset()
        sendIfChanged()
        attachedFeedbackMode = inputSettings.feedback
        controllerTransport = feedback.attach(c, mode: attachedFeedbackMode)
        battery = ControllerBattery(c.battery)
        ticksToBattery = Self.batteryTicks
        publishController(ControllerIdentity(name: c.vendorName ?? c.productCategory, kind: kind(of: c)))
    }

    private func detachController(clearFeedback: Bool, closeWait: TimeInterval = 0) {
        guard let c = controller else { return }
        feedback.detach(clearFeedback: clearFeedback, closeWait: closeWait)
        if let motion = c.motion, motion.sensorsRequireManualActivation { motion.sensorsActive = false }
        controller = nil
        controllerTransport = nil
        battery = nil
        mirror.clear()
        snapshotBuilder.reset()
    }

    private func refreshBattery() {
        ticksToBattery -= 1
        guard ticksToBattery <= 0, let controller else { return }
        ticksToBattery = Self.batteryTicks
        let reading = ControllerBattery(controller.battery)
        guard reading != battery else { return }
        battery = reading
        DispatchQueue.main.async {
            guard var status = self.controllerStatus, status.connected != nil else { return }
            status.battery = reading
            self.controllerStatus = status
        }
    }

    // MARK: Snapshot building

    private func currentSnapshot() -> ControllerSnapshot {
        guard let pad = controller?.extendedGamepad else { return ControllerSnapshot() }
        return snapshotBuilder.snapshot(from: PadReading(pad), now: HostClock.seconds(HostClock.now()))
    }

    private func addMotion(into s: inout ControllerSnapshot) {
        guard let m = controller?.motion else { return }
        let (gyro, accel) = ControllerSnapshotBuilder.sdlMotion(m)
        s.gyro = gyro
        s.accel = accel
        s.motionValid = true
        s.motionTimestampUs = UInt64(HostClock.seconds(HostClock.now()) * 1_000_000)
    }

    // MARK: Sending

    private func sendIfChanged() {
        guard running else { return }
        var s = currentSnapshot()
        // Motion is refreshed on ticks; reuse the last values so a button change carries valid motion.
        if let last = lastSent {
            s.motionValid = last.motionValid
            s.gyro = last.gyro
            s.accel = last.accel
            s.motionTimestampUs = last.motionTimestampUs
        }
        send(s, force: false)
    }

    private func send(_ raw: ControllerSnapshot, force: Bool) {
        let s = inputSettings.mapping.apply(raw)
        if !force, let last = lastSent, last == s { return }
        lastSent = s
        if let target = sink {
            let began = ProcessInfo.processInfo.systemUptime
            target.send(s)
            timing.sent(milliseconds: (ProcessInfo.processInfo.systemUptime - began) * 1000)
        }
    }

    private func tick() {
        guard running else { return }
        let began = ProcessInfo.processInfo.systemUptime
        timing.tick(at: began)
        defer { timing.body(milliseconds: (ProcessInfo.processInfo.systemUptime - began) * 1000) }
        var s = currentSnapshot()
        addMotion(into: &s)
        // Keepalive: always send on the tick, even when nothing changed.
        send(s, force: true)
        // After the send, so neither can delay the packet.
        if mirror.isObserved, let controller, let pad = controller.extendedGamepad {
            mirror.publish(PadReading(pad), gyro: s.gyro, accel: s.accel, hasMotion: s.motionValid && controller.motion?.hasRotationRate == true)
        }
        navigate(at: began)
        refreshBattery()
    }

    /// Only without a stream, so a press never does something in the game and in the app at once.
    private func navigate(at now: Double) {
        guard let onPadCommand, sink == nil, let pad = controller?.extendedGamepad else { return navigator.suspend() }
        navigator.commands(from: PadReading(pad), now: now).forEach(onPadCommand)
    }

    // MARK: Feedback

    /// Any thread; ControllerFeedback applies events in order on its own queue.
    package func apply(_ event: ControllerFeedbackEvent) { feedback.apply(event) }

    /// How feedback reaches the controller, for the session trace. Any thread.
    package var feedbackSummary: String { feedback.summary }

    /// A stream ended (the manager itself keeps running): forget the console's feedback and leave
    /// the pad neutral. Returns the HID write stats for the stream trace (nil without HID). Main thread.
    @discardableResult
    package func resetFeedback() -> String? { feedback.resetForNextStream() }

    package func takeTimingSummary() -> String {
        queue.sync {
            let summary = timing.summary
            timing = InputTiming()
            return summary
        }
    }

    // MARK: Settings

    /// The settings in use. Any thread but the input queue.
    package var settings: InputSettings { queue.sync { inputSettings } }

    /// Any thread. Applies changed input settings, and a changed Exact/Compatible setting to the
    /// connected DualSense.
    package func update(_ settings: InputSettings) {
        queue.async { [self] in
            let mappingChanged = settings.mapping != inputSettings.mapping
            // Release what the old mapping holds down before the new one applies.
            if mappingChanged { send(ControllerSnapshot(), force: true) }
            inputSettings = settings
            snapshotBuilder.touchpadMode = settings.touchpad
            feedback.setUserIntensity(haptic: settings.vibration, trigger: settings.triggers)
            if mappingChanged {
                snapshotBuilder.resetTriggerFilter()
                sendIfChanged()
            }
            guard running, let c = controller, c.extendedGamepad is GCDualSenseGamepad,
                settings.feedback != attachedFeedbackMode
            else { return }
            detachController(clearFeedback: true)
            attach(c)
        }
    }
}
