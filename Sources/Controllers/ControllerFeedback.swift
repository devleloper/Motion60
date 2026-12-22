// SPDX-License-Identifier: AGPL-3.0-only
// Routes the console's feedback (rumble, haptics PCM, adaptive triggers, intensities) to the attached
// controller: raw DualSense HID in Exact mode, GameController triggers + CoreHaptics otherwise.
import Foundation
import GameController
import RemotePlay

final class ControllerFeedback: @unchecked Sendable {
    static let hapticsHoldSeconds: Double = 0.06
    /// Exact mode: console rumble is held back while PCM haptics arrived this recently.
    static let pcmActiveSeconds: Double = 0.25
    /// GameController may rewrite the pad's state when the app becomes active; re-apply after it.
    static let activationReapplySeconds: Double = 0.3

    /// Its own queue, so CoreHaptics calls, trigger mapping and HID opens never delay input sampling.
    private let queue = DispatchQueue(label: "framelift.input.feedback", qos: .userInteractive)
    private let summaryLock = NSLock()
    private var _summary = "none"

    // Everything below is owned by `queue`.
    private var controller: GCController?
    /// Keeps the envelope decaying and polls for a late USB audio device while a controller is attached.
    private var timer: DispatchSourceTimer?
    private var haptics: ControllerHaptics?
    /// Exact-mode raw HID output for the attached DualSense; nil in Compatible mode or after fallback.
    private var dualSense: DualSenseOutput?
    /// Exact mode: a trigger write failed, so triggers use GameController (haptics stay on HID).
    private var hidTriggersFailed = false
    /// The console's settings, sent with the stream.
    private var consoleHapticIntensity: ControllerEffectIntensity = .strong
    private var consoleTriggerIntensity: ControllerEffectIntensity = .strong
    /// The user's settings on this Mac; `.strong` leaves the console's as they are.
    private var userHapticIntensity: ControllerEffectIntensity = .strong
    private var userTriggerIntensity: ControllerEffectIntensity = .strong
    private var hapticIntensity: ControllerEffectIntensity { consoleHapticIntensity.limited(by: userHapticIntensity) }
    private var triggerIntensity: ControllerEffectIntensity { consoleTriggerIntensity.limited(by: userTriggerIntensity) }
    private var rumble: (l: Float, r: Float) = (0, 0)
    private var hapticLevel: (l: Float, r: Float) = (0, 0)
    /// Last trigger effect from the console. GameController ignores trigger modes while the app is
    /// inactive, so it is re-applied whenever the app becomes active again.
    private var lastTriggers: (typeLeft: UInt8, left: [UInt8], typeRight: UInt8, right: [UInt8])?
    private var lastHapticsHostTime: UInt64 = 0

    deinit { timer?.cancel() }

    /// Whether a DualSense that should get the full effects gets the standard ones. Set once, before the first controller.
    var onFallback: (@Sendable (Bool) -> Void)?

    /// How feedback reaches the controller, for the session trace. Any thread.
    var summary: String { summaryLock.withLock { _summary } }

    // MARK: Controller

    /// Routes feedback to `controller` (Exact HID per `mode` for a DualSense) and re-applies the last
    /// trigger effect. Returns the DualSense transport when its HID device could be read. Blocks the
    /// caller while the HID device opens.
    func attach(_ controller: GCController, mode: DualSenseFeedbackMode) -> DualSenseTransport? {
        queue.sync { [self] in
            self.controller = controller
            rumble = (0, 0)
            hapticLevel = (0, 0)
            hidTriggersFailed = false
            var transport: DualSenseTransport?
            if controller.extendedGamepad is GCDualSenseGamepad {
                transport = openDualSense(mode: mode)
            } else {
                useCompatibleFeedback(reason: nil)
            }
            applyLastTriggers(force: true)  // controller reconnected mid-session
            startTimer()
            return transport
        }
    }

    /// Neutral triggers and motors first if `clearFeedback`; `closeWait` bounds the wait for those writes.
    func detach(clearFeedback: Bool, closeWait: TimeInterval = 0) {
        queue.sync { [self] in
            guard controller != nil else { return }
            timer?.cancel()
            timer = nil
            if clearFeedback, hidTriggers == nil { setGameControllerTriggersOff() }
            dualSense?.close(clearFeedback: clearFeedback, wait: closeWait)
            dualSense = nil
            setSummary("none")
            onFallback?(false)
            haptics?.set(left: 0, right: 0)
            haptics?.shutdown()
            haptics = nil
            controller = nil
        }
    }

    /// Input stopped: a later controller must not get the last session's trigger effect.
    func forgetTriggers() {
        queue.sync { [self] in lastTriggers = nil }
    }

    func appDidBecomeActive() {
        queue.async { [weak self] in self?.applyLastTriggers(force: true) }
        queue.asyncAfter(deadline: .now() + Self.activationReapplySeconds) { [weak self] in self?.applyLastTriggers(force: true) }
    }

    /// Any thread. The user's limits on vibration and trigger resistance.
    func setUserIntensity(haptic: ControllerEffectIntensity, trigger: ControllerEffectIntensity) {
        queue.async { [self] in
            guard haptic != userHapticIntensity || trigger != userTriggerIntensity else { return }
            userHapticIntensity = haptic
            userTriggerIntensity = trigger
            dualSense?.setIntensity(haptic: hapticIntensity, trigger: triggerIntensity)
            updateHaptics()
            applyLastTriggers(force: true)
        }
    }

    // MARK: Console feedback

    /// Any thread. Applied in order on the feedback queue, together with `resetForNextStream`.
    func apply(_ feedback: ControllerFeedbackEvent) {
        queue.async { [self] in
            switch feedback {
            case let .hapticIntensity(intensity):
                consoleHapticIntensity = intensity
                dualSense?.setIntensity(haptic: hapticIntensity, trigger: triggerIntensity)
                updateHaptics()
            case let .triggerIntensity(intensity):
                consoleTriggerIntensity = intensity
                dualSense?.setIntensity(haptic: hapticIntensity, trigger: triggerIntensity)
                applyLastTriggers(force: true)
            case let .rumble(l, r):
                rumble = (Float(l) / 255, Float(r) / 255)
                updateHaptics()
            case let .haptics(samples):
                applyHaptics(samples)
            case let .triggers(typeLeft, left, typeRight, right):
                lastTriggers = (typeLeft, left, typeRight, right)
                applyLastTriggers()
            case .motionReset:
                break
            }
        }
    }

    /// A stream ended: forget the console's feedback and leave the pad neutral, so the last effect
    /// neither stays on the triggers nor comes back on the next app activation. Returns the HID write
    /// stats for the stream trace (nil without HID).
    func resetForNextStream() -> String? {
        queue.sync { [self] in
            consoleHapticIntensity = .strong
            consoleTriggerIntensity = .strong
            dualSense?.setIntensity(haptic: hapticIntensity, trigger: triggerIntensity)
            lastTriggers = nil
            rumble = (0, 0)
            hapticLevel = (0, 0)
            updateHaptics()
            if hidTriggers == nil { setGameControllerTriggersOff() }
            return dualSense?.endStream()
        }
    }

    /// Stereo S16 @ 3 kHz → RMS per channel, ×2 so typical content reaches ~1. Nil without a whole frame.
    static func envelope(of samples: [Int16]) -> (l: Float, r: Float)? {
        let frames = samples.count / 2
        guard frames > 0 else { return nil }
        var sumL = 0.0, sumR = 0.0
        for i in 0..<frames {
            let l = Double(samples[2 * i]) / 32768, r = Double(samples[2 * i + 1]) / 32768
            sumL += l * l
            sumR += r * r
        }
        return (Float(min(1, 2 * (sumL / Double(frames)).squareRoot())), Float(min(1, 2 * (sumR / Double(frames)).squareRoot())))
    }

    // MARK: Routing (queue)

    /// The HID output while it also drives the triggers; nil means triggers go through GameController.
    private var hidTriggers: DualSenseOutput? { hidTriggersFailed ? nil : dualSense }

    private var dualSensePad: GCDualSenseGamepad? { controller?.extendedGamepad as? GCDualSenseGamepad }

    private func setGameControllerTriggersOff() {
        guard let pad = dualSensePad else { return }
        pad.leftTrigger.setModeOff()
        pad.rightTrigger.setModeOff()
    }

    private func applyHaptics(_ samples: [Int16]) {
        guard hapticIntensity != .off else { return }
        if let dualSense, dualSense.consumesPCM {
            dualSense.haptics(samples)
            if samples.contains(where: { $0 != 0 }) { lastHapticsHostTime = HostClock.now() }
        } else {
            guard let level = Self.envelope(of: samples) else { return }
            hapticLevel = level
            lastHapticsHostTime = HostClock.now()
        }
        updateHaptics()
    }

    /// `force` re-sends an unchanged HID effect (activation, reconnect).
    private func applyLastTriggers(force: Bool = false) {
        guard let effect = lastTriggers, let pad = dualSensePad else { return }
        if force { dualSense?.setIntensity(haptic: hapticIntensity, trigger: triggerIntensity) }
        if let hid = hidTriggers {
            if triggerIntensity == .off {
                hid.clearTriggers()
            } else {
                hid.setTriggers(typeLeft: effect.typeLeft, left: effect.left, typeRight: effect.typeRight, right: effect.right, force: force)
            }
            return
        }
        // Intensity off scales to 0, which the mapper turns into trigger mode off.
        TriggerEffectMapper.apply(type: effect.typeLeft, params: effect.left, to: pad.leftTrigger, intensity: triggerIntensity.scale)
        TriggerEffectMapper.apply(type: effect.typeRight, params: effect.right, to: pad.rightTrigger, intensity: triggerIntensity.scale)
    }

    private func updateHaptics() {
        if hapticLevel != (0, 0),
            HostClock.seconds(HostClock.now() &- lastHapticsHostTime) > Self.hapticsHoldSeconds
        {
            hapticLevel = (0, 0)
        }
        guard let dualSense else {
            haptics?.set(left: max(rumble.l, hapticLevel.l) * hapticIntensity.scale, right: max(rumble.r, hapticLevel.r) * hapticIntensity.scale)
            return
        }
        if hapticIntensity == .off { dualSense.setRumble(left: 0, right: 0); return }
        if dualSense.consumesPCM {
            // PCM goes to the pad as-is; report rumble would take the actuators out of audio mode.
            let streaming = HostClock.seconds(HostClock.now() &- lastHapticsHostTime) < Self.pcmActiveSeconds
            dualSense.setRumble(left: streaming ? 0 : rumble.l, right: streaming ? 0 : rumble.r)
        } else {
            dualSense.setRumble(left: max(rumble.l, hapticLevel.l), right: max(rumble.r, hapticLevel.r))
        }
    }

    private func startTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        let interval = 1.0 / InputManager.tickHz
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .microseconds(500))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            dualSense?.pollUSBAudio()
            updateHaptics()
        }
        t.resume()
        timer = t
    }

    private func setSummary(_ text: String) {
        summaryLock.withLock { _summary = text }
    }

    // MARK: DualSense Exact / Compatible (queue)

    /// Falls back to Compatible when the HID device can't be opened or `mode` doesn't want it.
    /// Returns the transport when the HID device could be read.
    private func openDualSense(mode: DualSenseFeedbackMode) -> DualSenseTransport? {
        var transport: DualSenseTransport?
        guard let output = DualSenseOutput.open(mode: mode, onTransport: { transport = $0 }, log: { Diagnostics.shared.event($0) }) else {
            useCompatibleFeedback(reason: mode.usesRawHID ? "HID unavailable" : "setting")
            onFallback?(mode.usesRawHID)
            return transport
        }
        output.onTriggerFailure = { [weak self, weak output] in
            self?.queue.async {
                guard let self, let output, self.dualSense === output else { return }
                Diagnostics.shared.event("dualsense: HID trigger write failed, triggers via GameController")
                self.hidTriggersFailed = true
                self.setSummary(output.summary + ", triggers: GameController")
                self.applyLastTriggers(force: true)
            }
        }
        output.onDeviceFailure = { [weak self, weak output] in
            self?.queue.async {
                guard let self, let output, self.dualSense === output else { return }
                output.close(clearFeedback: false, wait: 0)
                self.dualSense = nil
                self.useCompatibleFeedback(reason: "HID writes failing")
                self.onFallback?(true)
                self.applyLastTriggers(force: true)
            }
        }
        output.onRouteChanged = { [weak self, weak output] in
            guard let self, let output, self.dualSense === output else { return }
            self.setSummary(output.summary)
            Diagnostics.shared.event("dualsense feedback: \(output.summary)")
        }
        output.setIntensity(haptic: hapticIntensity, trigger: triggerIntensity)
        output.clearTriggers()  // whatever GameController or an earlier app left on the pad
        dualSense = output
        haptics = nil
        setSummary(output.summary)
        onFallback?(false)
        Diagnostics.shared.event("dualsense feedback: \(output.summary)")
        return transport
    }

    /// GameController triggers + CoreHaptics; `reason` is nil for pads other than a DualSense.
    private func useCompatibleFeedback(reason: String?) {
        guard let controller else { return }
        setGameControllerTriggersOff()
        haptics = ControllerHaptics(controller: controller)
        let text = reason.map { "compatible GameController (\($0))" } ?? "GameController"
        setSummary(text)
        if reason != nil { Diagnostics.shared.event("dualsense feedback: \(text)") }
    }
}
