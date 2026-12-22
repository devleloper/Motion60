// SPDX-License-Identifier: AGPL-3.0-only
// Wires one stream: session -> decoder -> presentation, audio, controller I/O, window, sleep prevention. StreamLifecycle
// decides the phase, retries and the stop handshake.
import AppKit
import AVFoundation
import Combine
import Controllers
import Presentation
import RemotePlay

@MainActor
final class StreamCoordinator: ObservableObject {
    @Published private(set) var phase: StreamLifecycle.Phase = .idle
    private var lifecycle = StreamLifecycle() {
        didSet { if phase != lifecycle.phase { phase = lifecycle.phase } }
    }

    /// Called when the stream fully ends (after teardown). The alert is nil for a user-initiated stop.
    var onEnded: ((UserAlert?) -> Void)?
    /// The stream ends with an error; its window is still open.
    var onFailing: (() -> Void)?
    /// Cmd+Shift+O in the stream window, so the app can persist the choice.
    var onOverlayToggled: ((Bool) -> Void)?

    let input: InputManager

    private var target: (console: PairedConsole, credentials: ConsoleCredentials)?
    private var settings = StreamSettings()
    private var internetProvider: (() async throws -> InternetConnection)?
    private var recorder: StreamRecorder?
    private let recordingOutput = RecordingOutput()
    private let recordingFinishes = DispatchGroup()
    @Published private(set) var isRecording = false
    @Published private(set) var recordingMessage: String?
    private var traceActive = false
    /// "Debug logs", sampled when the stream starts: trace files, core INFO lines, latency probes.
    private(set) var debugLogs = false
    private var statsTimer: Timer?
    private let videoBytes = ByteCounter()
    private var lastStatsTime: UInt64 = 0
    private var timingTicks = 0
    @Published private(set) var motionHistory = MotionHistory()
    private var sampleAfter: Double = 0
    /// Settings saved while the before/after comparison shows "before" (Cmd+Shift+B).
    private var compareSaved: StreamSettings?
    /// The game shows "before". Every switch also restarts the motion history, so its observers see the change.
    var isComparing: Bool { compareSaved != nil }
    /// Recent seconds with more than 3% packet loss (weak-connection notice, as in chiaki-ng).
    private var lossySeconds: [Bool] = []
    private var lastWeakNotice: UInt64 = 0
    private var window: StreamWindowController?
    private var engine: PresentationEngine?
    /// Identifies the engine stop in flight, so a late render-thread answer can't finish a later stream's stop.
    private var pendingEngineStop: UUID?
    private var latencyProbe: LatencyProbe?
    private var source: RemotePlaySession?
    private var feedbackGate: FeedbackGate?
    private var audio: AudioOutput?
    @Published private(set) var microphoneRequested = false
    /// This stream's sound is silenced on the Mac; every stream starts with sound.
    @Published private(set) var isMuted = false
    @Published private(set) var isFullscreen = false
    /// What the in-stream controls have open.
    let overlay = StreamOverlayModel()
    /// Makes the in-stream controls; AppModel sets it, so this class needs no view of the app.
    var makeControls: (() -> NSView)?
    private var microphone: SessionMicrophone?
    private var microphoneTask: Task<Void, Never>?
    private var microphoneRequestID: Int32 = 0
    private var activity: NSObjectProtocol?
    private var retryResetWork: DispatchWorkItem?
    private var connectionTimeout: Task<Void, Never>?
    private var firstFrameTimeout: Task<Void, Never>?
    private var recordingGeneration = 0

    init(input: InputManager) {
        self.input = input
    }

    var isActive: Bool { lifecycle.isActive }
    /// What the running stream uses: the settings it connected with, and the live ones as they are now.
    var runningSettings: StreamSettings? { isActive ? settings : nil }
    var hasPendingRecordings: Bool { isRecording || recordingFinishes.wait(timeout: .now()) == .timedOut }

    // MARK: Start / stop

    func start(_ console: PairedConsole, credentials: ConsoleCredentials, settings: StreamSettings,
               internetProvider: (() async throws -> InternetConnection)? = nil) {
        guard lifecycle.begin(title: console.nickname) else { return }
        target = (console, credentials)
        motionHistory = MotionHistory()
        self.settings = settings
        compareSaved = nil
        self.internetProvider = internetProvider
        debugLogs = DebugLogs.stored()
        let startedAt = Date()
        beginTrace(startedAt: startedAt)
        if VideoRecording.stored() {
            let name = LogFolders.sessionName(label: "ps5", date: startedAt)
            recorder = StreamRecorder(directory: VideoRecording.root.appendingPathComponent(name, isDirectory: true))
        }

        let window = StreamWindowController(
            settings: settings, title: console.nickname, debugTools: debugLogs,
            loginParent: NSApp.keyWindow ?? NSApp.mainWindow)
        window.delegate = self
        self.window = window
        isMuted = false
        isFullscreen = false
        overlay.reset()
        overlay.onHoldChanged = { [weak window] held in window?.controlsHeld = held }
        overlay.onGraphicsClosed = { [weak window] in window?.releaseFocus() }
        if let controls = makeControls?() { window.installControls(controls) }
        let engine = PresentationEngine(view: window.presenterView, settings: settings, internet: internetProvider != nil)
        self.engine = engine
        let recording = recordingOutput
        engine.onFramePresented = { buffer, tags, time in recording.video(buffer, tags: tags, at: time) }
        recording.onError = { [weak self] message in
            Self.onMain {
                self?.reportFailure(message)
                self?.stopRecording()
            }
        }
        engine.showFPSCounter = settings.showOverlay

        let audio = AudioOutput()
        audio.setOffset(milliseconds: settings.audioOffsetMs)
        engine.onVideoPresented = { [weak audio] arrival, presented in audio?.noteVideoPresentation(arrival: arrival, presented: presented) }
        audio.start()
        self.audio = audio

        logEnvironment()
        startStatsTimer()
        startSource()
    }

    private func endTrace() {
        guard traceActive else { return }
        traceActive = false
        Diagnostics.shared.endSession()
        Diagnostics.shared.enabled = false
    }

    /// Folder of the current (or last) trace.
    var traceDirectory: URL? { Diagnostics.shared.directory }

    /// User-initiated leave (Esc, Cmd+Shift+Q, menu, window close). No alert, no retry.
    func stop(completion: (() -> Void)? = nil) {
        teardown(alert: nil, completion: completion)
    }

    /// Applies the stored settings that can change mid-stream. While the comparison shows "before",
    /// a change that leaves the compared picture alone (overlay, audio offset) keeps showing "before".
    func applyLive(_ stored: StreamSettings) {
        guard isActive else {
            compareSaved = nil
            return
        }
        var next = settings.withLiveSettings(from: stored)
        if let saved = compareSaved {
            if stored.hasSameComparedPicture(as: saved) {
                next = next.comparisonBefore
            } else {
                compareSaved = nil
            }
        }
        if settings.generateFrames != next.generateFrames {
            let text = next.generateFrames ? "Frame generation on" : "Frame generation off"
            notify(text, L(text), seconds: 2)
        } else if settings.upscaler != next.upscaler {
            notify("Upscaling: " + next.upscaler.rawValue, L("%@ enhancement", PictureLabels.upscaler(next.upscaler)), seconds: 2)
        }
        if settings.generateFrames != next.generateFrames || settings.upscaler != next.upscaler {
            restartMotionSampling()
        }
        settings = next
        audio?.setOffset(milliseconds: settings.audioOffsetMs)
        engine?.update(settings: settings)
        window?.overlayVisible = settings.showOverlay
        engine?.showFPSCounter = settings.showOverlay
        Diagnostics.shared.event(
            "live settings frameGeneration=\(settings.generateFrames) subtitles=\(settings.protectSubtitles) sceneCutFallback=\(settings.sceneCutFallback) sharpness=\(settings.sharpness) upscaler=\(settings.upscaler.rawValue) compare=\(compareSaved == nil ? "after" : "before")"
        )
    }

    // MARK: Pipeline

    private func startSource() {
        audio?.resetSync()
        guard let target, let engine else { return }
        let generation = lifecycle.beginAttempt()
        videoBytes.reset()

        connectionTimeout?.cancel()
        let timeout = StreamLifecycle.connectTimeout(internet: internetProvider != nil)
        connectionTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
            guard let self, self.lifecycle.isConnecting(generation) else { return }
            self.teardown(alert: UserAlert(title: "Connection timed out", message: "The PS5 did not finish connecting. Check that it is online and Remote Play is enabled."), completion: nil)
        }
        Task { [weak self] in
            do {
                let internet = try await self?.internetProvider?()
                guard let self, self.lifecycle.isCurrent(generation) else { return }
                self.startResolvedSource(target.console, credentials: target.credentials, engine: engine, internet: internet, generation: generation)
            } catch {
                guard let self, self.lifecycle.isCurrent(generation) else { return }
                self.teardown(alert: UserAlert(title: "Couldn't connect", message: error.localizedDescription), completion: nil)
            }
        }
    }

    private func startResolvedSource(_ console: PairedConsole, credentials: ConsoleCredentials, engine: PresentationEngine,
                                     internet: InternetConnection?, generation: Int) {
        let session = RemotePlaySession(host: console.host, credentials: credentials, settings: settings, internet: internet)
        session.onEvent = { [weak self] event in
            Self.onMain { self?.handle(event, generation: generation) }
        }
        // InputManager.apply hands off to ControllerFeedback's queue, so it is safe on the core thread.
        let gate = FeedbackGate()
        feedbackGate = gate
        session.onFeedback = { [weak input] feedback in gate.pass { input?.apply(feedback) } }
        let frameSink: FrameSink
        if debugLogs {
            let probe = LatencyProbe(controller: session, frames: engine)
            latencyProbe = probe
            input.sink = probe
            frameSink = probe
        } else {
            latencyProbe = nil
            input.sink = session
            frameSink = engine
        }

        let decoder = VideoDecoder(
            sink: frameSink,
            onNeedKeyframe: { [weak session] in
                Diagnostics.shared.event("keyframe requested by decoder")
                session?.requestKeyframe()
            },
            onFirstFrame: { [weak self] in
                Self.onMain {
                    guard let self, self.lifecycle.firstFrame(generation: generation) == .showStream else { return }
                    self.showStream()
                }
            },
            onStall: { [weak self] in
                Self.onMain {
                    Diagnostics.shared.event("decoder stalled: no picture after \(Int(VideoDecoder.stallTimeout)) s of keyframe requests")
                    self?.sessionEnded(.decoderStalled, alert: UserAlert(title: "Video stopped", message: "This Mac couldn't decode the video from the PS5."),
                                       generation: generation)
                }
            })
        let bytes = videoBytes
        let recorder = recorder
        session.onVideo = { unit in
            bytes.add(unit.data.count)
            let started = HostClock.now()
            recorder?.append(unit)
            let recorded = HostClock.now()
            decoder.decode(unit)
            let finished = HostClock.now()
            if HostClock.milliseconds(from: started, to: finished) > 20 {
                Diagnostics.shared.event(String(format: "video callback slow: source-recording=%.2fms decoder-call=%.2fms bytes=%d",
                                                HostClock.milliseconds(from: started, to: recorded),
                                                HostClock.milliseconds(from: recorded, to: finished), unit.data.count))
            }
        }
        let audio = audio
        let recording = recordingOutput
        session.onAudio = { chunk in
            audio?.enqueue(chunk)
            recording.audio(chunk, delayMs: audio?.presentationDelayMs ?? 40)
        }
        source = session

        // A LAN start resolves the host and can block for seconds, so it runs off the main thread.
        Task { [weak self] in
            let result = await BridgeInterop.run { Result { try session.start() } }
            guard let self, self.lifecycle.isCurrent(generation) else {
                // A stop or retry during the start may have run before the core session existed.
                Self.offMain({ session.stop() }) {}
                return
            }
            if case .failure(let error) = result {
                self.sessionEnded(.lost, alert: UserAlert(title: "Couldn't start the stream", message: error.localizedDescription),
                                  generation: generation)
            }
        }
    }

    private func handle(_ event: SessionEvent, generation: Int) {
        guard lifecycle.isCurrent(generation) else { return }
        Diagnostics.shared.event("session event \(Self.describe(event))")
        switch event {
        case .connectionProgress(let stage):
            let message = switch stage {
            case 1: StatusText.connectingToPlayStation
            case 2: "Contacting your PS5…"
            default: "Connecting through your router…"
            }
            lifecycle.progress(message, generation: generation)
        case .connected:
            switch lifecycle.connected(generation: generation) {
            case .showStream: showStream()
            case .waitForVideo: startFirstFrameTimeout(generation: generation)
            case .none: break
            }
        case .loginPinRequired:
            var text = LoginPromptText()
            text.title = L("PS5 Login Passcode")
            text.message = L("Enter your PS5 user’s four-digit passcode.")
            text.signIn = L("Sign In")
            text.cancel = L("Cancel")
            window?.promptForLoginPin(text) { [weak self] pin in
                guard let self, self.lifecycle.isCurrent(generation), let session = self.source else { return }
                if let pin, !pin.isEmpty { session.submitLoginPin(pin) } else { self.stop() }
            }
        case .microphoneResult(let enabled, let requestID, let code):
            guard requestID == microphoneRequestID, microphoneRequested, enabled else { return }
            if code == 0 {
                notify("PS5 microphone on", L("Microphone on"), seconds: 3)
            } else {
                stopMicrophone()
                notify("Couldn’t turn on the PS5 microphone", seconds: 5)
            }
        case .quit(let reason, let message):
            let alert = UserAlert(title: window?.hasShown == true ? "Stream ended" : "Connection failed", message: message)
            sessionEnded(.quit(reason: reason), alert: alert, generation: generation)
        case .failed(let code, _):
            let alert = UserAlert(title: "Connection failed", message: SessionMessages.errorMessageWithCode(code))
            sessionEnded(.failed(code: code), alert: alert, generation: generation)
        }
    }

    private func startFirstFrameTimeout(generation: Int) {
        firstFrameTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(StreamLifecycle.firstFrameTimeout)) } catch { return }
            guard let self, self.lifecycle.isConnecting(generation) else { return }
            self.teardown(
                alert: UserAlert(title: "No video from the PS5", message: "The PS5 connected, but no playable video arrived."),
                completion: nil
            )
        }
    }

    private func showStream() {
        cancelTimeouts()
        restartMotionSampling()
        beginDisplayActivity()
        window?.show()
        scheduleRetryReset()
    }

    private func restartMotionSampling() {
        motionHistory.suspendLive()
        sampleAfter = HostClock.seconds(HostClock.now()) + 1.4
    }

    private func cancelTimeouts() {
        firstFrameTimeout?.cancel()
        firstFrameTimeout = nil
        connectionTimeout?.cancel()
        connectionTimeout = nil
    }

    /// `alert` is shown if the lifecycle decides not to retry.
    private func sessionEnded(_ ending: StreamLifecycle.Ending, alert: UserAlert, generation: Int) {
        switch lifecycle.sessionEnded(ending, generation: generation, now: HostClock.now()) {
        case .ignore: return
        case .stop: teardown(alert: alert, completion: nil)
        case .retry(let retry): restart(retry, reason: alert.message)
        }
    }

    /// Stops the dying session and starts a new one after the retry's delay, unless a stop comes first.
    private func restart(_ retry: StreamLifecycle.Retry, reason: String) {
        retryResetWork?.cancel()
        cancelTimeouts()
        Diagnostics.shared.event("transient failure, reconnecting in \(Int(retry.delay)) s (\(retry.wait), \(retry.countText)): \(reason)")
        notify(retry.status, seconds: max(retry.delay + 3, 6))
        window?.dismissLoginPrompt()
        stopMicrophone()
        let old = source
        source = nil
        detachController()
        Self.offMain({ old?.stop() }) { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + retry.delay) { [weak self] in
                guard let self, self.lifecycle.isConnecting(retry.generation) else { return }
                self.engine?.reset()
                self.startSource()
            }
        }
    }

    private func scheduleRetryReset() {
        retryResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.lifecycle.restoreRetries() }
        retryResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + StreamLifecycle.stableAfter, execute: work)
    }

    private func teardown(alert: UserAlert?, completion: (() -> Void)?) {
        stopRecording()
        guard lifecycle.isActive else {
            completion?()
            return
        }
        guard lifecycle.beginStopping(now: HostClock.now(), completion: completion) else { return }
        stopMicrophone()
        retryResetWork?.cancel()
        cancelTimeouts()
        detachController()
        statsTimer?.invalidate()
        statsTimer = nil
        Diagnostics.shared.event(alert.map { "stream ended: \($0.title): \($0.message)" } ?? "stream stopped by user")

        let source = source
        let audio = audio
        let recorder = recorder
        let recordingFinishes = recordingFinishes
        self.source = nil
        self.audio = nil
        self.recorder = nil
        if alert != nil { onFailing?() }
        window?.close()
        window = nil
        overlay.reset()
        endDisplayActivity()

        Self.offMain({
            source?.stop()
            recorder?.finish()
            audio?.stop()
            // Matches the quit grace for recordings, so a lost finish callback can't keep the app in .stopping.
            _ = recordingFinishes.wait(timeout: .now() + 10)
        }) { [weak self] in
            self?.stopEngine(alert: alert)
        }
    }

    /// The engine outlives the source so in-flight decoder output still has a sink. It owns the stream's
    /// NSView, so it is released here on main, after the render thread's last block.
    private func stopEngine(alert: UserAlert?) {
        guard let engine else { return finishStopping(alert: alert) }
        let stop = UUID()
        pendingEngineStop = stop
        engine.reset()
        engine.stop { [weak self] in
            MainActor.assumeIsolated { self?.engineStopped(stop, alert: alert) }
        }
        // A render thread that never reaches its stop block must not hold the app in .stopping: Cmd+Q waits on it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated { self?.engineStopped(stop, alert: alert) }
        }
    }

    /// Whichever comes first, the render thread's answer or the timeout, finishes this stop; the other is ignored.
    private func engineStopped(_ stop: UUID, alert: UserAlert?) {
        guard pendingEngineStop == stop else { return }
        pendingEngineStop = nil
        finishStopping(alert: alert)
    }

    private func finishStopping(alert: UserAlert?) {
        endTrace()
        engine = nil
        target = nil
        internetProvider = nil
        let completions = lifecycle.finishStopping()
        onEnded?(alert)
        completions.forEach { $0() }
    }

    /// Controller input and feedback leave the session before it stops.
    private func detachController() {
        input.sink = nil
        latencyProbe?.stop()
        resetControllerFeedback()
        latencyProbe = nil
        LatencyProbe.status.set(nil)
    }

    /// Late feedback from the stopping session is dropped first, so the reset is the pad's last word.
    private func resetControllerFeedback() {
        feedbackGate?.close()
        feedbackGate = nil
        if let hidStats = input.resetFeedback() { Diagnostics.shared.event("dualsense hid: \(hidStats)") }
    }

    // MARK: Diagnostics

    private func beginTrace(startedAt: Date) {
        endTrace()
        Diagnostics.shared.enabled = debugLogs
        guard debugLogs else { return }
        Diagnostics.shared.beginSession(
            label: "ps5", date: startedAt,
            header: SystemReport.make(
                settings: settings, input: input.settings, controller: input.controllerName, controllerFeedback: input.feedbackSummary))
        traceActive = true
        Diagnostics.shared.event("presentation timestamps are actual drawable times; blank CSV presentation fields mean not presented")
        Diagnostics.shared.event("CSV decode_ms measures arrival to decoded output, including queueing and source recording; it is not decoder-call duration")
    }

    /// What the trace header doesn't hold: the console, how it is reached, the stream window's screen and
    /// the audio output. Never logs credentials or the account id.
    private func logEnvironment() {
        let log = Diagnostics.shared
        if let console = target?.console {
            log.event("target ps5 \(console.nickname) host=\(console.host)")
            log.event("console link: \(SystemReport.consoleLink(host: console.host))")
        }
        if let screen = window?.screen {
            log.event("display \(screen.localizedName) \(DisplayInfo.hzText(Double(screen.maximumFramesPerSecond))) Hz frame=\(screen.frame)")
        }
        // The kind only: AirPods carry their owner's name.
        log.event("audio output \(SystemReport.defaultAudioOutputKind())")
    }

    /// Once a second: measured video bitrate and transport stats into Telemetry and the trace.
    private func startStatsTimer() {
        statsTimer?.invalidate()
        lastStatsTime = HostClock.now()
        _ = videoBytes.take()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.statsTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        statsTimer = timer
    }

    private func statsTick() {
        let now = HostClock.now()
        let elapsed = max(HostClock.seconds(now - lastStatsTime), 0.001)
        lastStatsTime = now
        let kbps = Double(videoBytes.take()) * 8 / 1000 / elapsed
        Telemetry.shared.update { $0.bitrateKbps = kbps }
        guard let session = source else { return }
        if lifecycle.attemptIsPlaying, StreamHealth.videoTimedOut(lastArrival: videoBytes.lastArrival, now: now) {
            sessionEnded(.lost, alert: UserAlert(title: "Connection lost", message: "No video has arrived from the PS5 for five seconds. Reconnect after checking the console and network."), generation: lifecycle.generation)
            return
        }
        if debugLogs { Diagnostics.shared.event(audio?.diagnostics ?? "audio output unavailable") }
        timingTicks += 1
        if debugLogs, timingTicks % 5 == 0 { Diagnostics.shared.event(input.takeTimingSummary()) }
        let stats = session.stats
        Telemetry.shared.update { $0.packetsLost = stats.packets_lost }
        if phase == .streaming, HostClock.seconds(now) >= sampleAfter {
            let telemetry = Telemetry.shared.snapshot
            let packets = Double(stats.packets_received) + Double(stats.packets_lost)
            let sample = MotionHistory.Point(
                displayed: telemetry.displayedFPS, generated: telemetry.generatedFPS, videoMs: telemetry.arrivalToPresentMsP50,
                gapMs: telemetry.gapP95Ms, linkHz: telemetry.linkHz,
                lostFraction: packets > 0 ? Double(stats.packets_lost) / packets : nil,
                generationEnabled: settings.generateFrames, source30: settings.streamFPS == 30,
                requestedScale: settings.upscaler, encodedScale: telemetry.encodedScale, sourceHeight: settings.height,
                inputWidth: telemetry.inputWidth, inputHeight: telemetry.inputHeight,
                outputWidth: telemetry.outputWidth, outputHeight: telemetry.outputHeight,
                visible: telemetry.visible, submittedFPS: telemetry.submittedFPS, panelHz: telemetry.panelHz)
            // Assigned only on change: every publish re-renders the windows that observe the coordinator.
            var history = motionHistory
            history.append(sample, measuredAt: telemetry.measuredAt, now: HostClock.seconds(now))
            if history != motionHistory { motionHistory = history }
        }
        noteLoss(received: stats.packets_received, lost: stats.packets_lost, now: now)
        Diagnostics.shared.event(
            String(
                format: "session stats connected=%d kbps=%.0f target_kbps=%lld received=%llu lost=%llu idr=%llu warnings=%llu errors=%llu",
                stats.connected ? 1 : 0, kbps, stats.server_target_bitrate, stats.packets_received, stats.packets_lost,
                stats.idr_requests, stats.warnings, stats.errors
            ))
    }

    /// Three lossy seconds out of the last five shows a short notice, at most once a minute.
    private func noteLoss(received: UInt64, lost: UInt64, now: UInt64) {
        let total = received + lost
        lossySeconds.append(total > 50 && Double(lost) / Double(total) > 0.03)
        if lossySeconds.count > 5 { lossySeconds.removeFirst() }
        guard lossySeconds.filter({ $0 }).count >= 3,
            lastWeakNotice == 0 || HostClock.seconds(now - lastWeakNotice) > 60
        else { return }
        lastWeakNotice = now
        lossySeconds.removeAll()
        Diagnostics.shared.event("weak connection notice")
        notify("Unstable connection. Lower the bitrate in Settings or use a wired connection.", seconds: 6)
    }

    private static func describe(_ event: SessionEvent) -> String {
        switch event {
        case .connectionProgress(let stage): "connection progress \(stage)"
        case .connected: "connected"
        case .loginPinRequired: "login PIN required"
        case .microphoneResult(_, _, let code): "microphone command result \(code)"
        case .quit(let reason, let message): "quit reason=\(reason) \(message)"
        case .failed(let code, let message): "failed code=\(code) \(message)"
        }
    }

    // MARK: Display sleep

    /// Controller input doesn't reset the idle timer, so without this the TV/panel would sleep mid-game.
    private func beginDisplayActivity() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleDisplaySleepDisabled, .userInitiated, .latencyCritical],
            reason: "Streaming from PlayStation"
        )
    }

    private func endDisplayActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    // MARK: Helpers

    /// Runs blocking work (session/source joins) on a background queue, then `then` on main.
    /// The pipeline objects are handed across threads deliberately: their stop()s are documented as
    /// callable off main, which is the only thing done with them there.
    nonisolated private static func offMain(_ work: @escaping () -> Void, then: @escaping @MainActor () -> Void) {
        let box = UncheckedSendable((work, then))
        DispatchQueue.global(qos: .userInitiated).async {
            box.value.0()
            DispatchQueue.main.async { MainActor.assumeIsolated(box.value.1) }
        }
    }

    /// Session events are documented as main-queue, but don't crash if a backend delivers elsewhere.
    nonisolated private static func onMain(_ body: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(body)
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated(body) }
        }
    }
}

extension StreamCoordinator: StreamWindowDelegate {
    func streamWindowRequestedLeave() { stop() }

    func streamWindowPressedEscape() {
        guard let window else { return }
        if window.controlsVisible, overlay.stepBack() { return }
        window.setControlsVisible(!window.controlsVisible)
    }

    func streamWindowControlsChanged(visible: Bool) {
        guard !visible else {
            overlay.visible = true
            return
        }
        // What is left of a notice moves to the picture, so a long one can still be read.
        guard let notice = overlay.controlsHidden(), let text = notice.pictureText else { return }
        let left = notice.until.timeIntervalSinceNow
        if left > 1 { engine?.showNotice(text, seconds: left) }
    }

    func streamWindowFullscreenChanged(_ fullscreen: Bool) {
        isFullscreen = fullscreen
        if overlay.visible { overlay.show(fullscreen ? L("Full screen") : L("Windowed mode")) }
    }

    /// One place for a notice: above the controls in the app's language while they are up, otherwise in the picture,
    /// whose bitmap font has Latin letters only.
    private func notify(_ pictureText: String, _ text: String? = nil, detail: String? = nil, seconds: Double) {
        if overlay.visible {
            overlay.show(text ?? SlipMessages.localized(pictureText), detail: detail, pictureText: pictureText, seconds: seconds)
        } else {
            engine?.showNotice(pictureText, seconds: seconds)
        }
    }

    func hideControls() { window?.setControlsVisible(false) }

    /// Brings the running stream to the front ("Continue" on Home).
    func showStreamWindow() { window?.focus() }

    func toggleFullscreen() { window?.toggleFullscreen() }

    func toggleMute() {
        guard isActive else { return }
        isMuted.toggle()
        audio?.setMuted(isMuted)
        let text = isMuted ? "Audio muted" : "Audio on"
        notify(text, L(text), seconds: 2)
    }

    func toggleMicrophone() {
        if microphoneRequested {
            stopMicrophone()
            notify("PS5 microphone off", L("Microphone off"), seconds: 3)
            return
        }
        guard phase == .streaming, let source else { return }
        microphoneRequested = true
        microphoneRequestID &+= 1
        let requestID = microphoneRequestID
        microphoneTask = Task { [weak self, weak source] in
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard let self, let source, !Task.isCancelled, self.source === source,
                  self.microphoneRequestID == requestID else { return }
            self.microphoneTask = nil
            guard allowed else {
                self.stopMicrophone()
                self.notify("Allow microphone access in System Settings, Privacy and Security",
                            L("Allow microphone access in System Settings › Privacy & Security"), seconds: 7)
                return
            }
            let capture = SessionMicrophone()
            do {
                try capture.start(send: { [weak source] in source?.sendMicrophone($0) }) { [weak self] in
                    Task { @MainActor in
                        guard let self, self.microphoneRequestID == requestID else { return }
                        self.stopMicrophone()
                        self.notify("Microphone changed. Turn it on again to resume voice chat.", seconds: 6)
                    }
                }
                self.microphone = capture
                source.setMicrophone(enabled: true, requestID: requestID)
            } catch {
                self.stopMicrophone()
                self.notify("Couldn’t open the Mac’s microphone", seconds: 5)
            }
        }
    }

    private func stopMicrophone() {
        guard microphoneRequested else { return }
        microphoneRequested = false
        microphoneRequestID &+= 1
        microphoneTask?.cancel()
        microphoneTask = nil
        if let microphone {
            source?.setMicrophone(enabled: false, requestID: microphoneRequestID)
            microphone.stop()
            self.microphone = nil
        }
    }

    func streamWindowToggledOverlay(_ visible: Bool) {
        settings.showOverlay = visible
        engine?.showFPSCounter = visible
        onOverlayToggled?(visible)
    }

    /// "Before": no generated frames and plain scaling, until pressed again or settings change.
    /// Not saved: the stored settings are restored on "after".
    func streamWindowToggledCompare() {
        guard isActive, let engine else { return }
        if let saved = compareSaved {
            compareSaved = nil
            settings = settings.withComparedPicture(from: saved)
            notify("After: " + AppIdentity.displayName, L("After · processed picture"), seconds: 2)
        } else {
            compareSaved = settings
            settings = settings.comparisonBefore
            notify("Before: source stream (Cmd+Shift+B to return)", L("Before · source stream"), detail: L("⇧⌘B to return"), seconds: 2)
        }
        restartMotionSampling()
        engine.update(settings: settings)
        Diagnostics.shared.event("compare \(compareSaved == nil ? "after" : "before")")
    }

    func streamWindowToggledLatencyProbe() {
        latencyProbe?.toggle()  // nil unless debug logs are on
    }

    func dismissRecordingMessage() { recordingMessage = nil }

    func toggleRecording() {
        if isRecording { stopRecording(); return }
        guard phase == .streaming else { return }
        recordingGeneration += 1
        let name = Self.mediaName() + ".mp4"
        recordingOutput.start(url: VideoRecording.root.appendingPathComponent(name))
        isRecording = true
        recordingMessage = nil
        notify("Recording started", L("Recording"), seconds: 2)
    }

    private func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        let generation = recordingGeneration
        let finishes = recordingFinishes
        finishes.enter()
        recordingOutput.stop { [weak self] result in
            defer { finishes.leave() }
            Self.onMain {
                guard let self, generation == self.recordingGeneration else { return }
                switch result {
                case .success(let url): self.reportSaved(url, notice: "Recording saved")
                case .failure(let error): self.reportFailure(error.localizedDescription)
                }
            }
        }
    }

    func saveScreenshot() {
        guard phase == .streaming else { return }
        let url = VideoRecording.root.appendingPathComponent(Self.mediaName() + ".png")
        let output = recordingOutput
        Task {
            let result = await BridgeInterop.run { Result { try output.screenshot(to: url) } }
            switch result {
            case .success: reportSaved(url, notice: "Screenshot saved")
            case .failure(let error): reportFailure(error.localizedDescription)
            }
        }
    }

    private func reportFailure(_ message: String) {
        recordingMessage = message
        notify(message, seconds: 5)
    }

    private func reportSaved(_ url: URL, notice: String) {
        recordingMessage = "Saved \(url.lastPathComponent)"
        notify("Saved in " + AppIdentity.recordingsFolderName, L(notice), detail: AppIdentity.recordingsFolderName, seconds: 5)
    }

    private static func mediaName() -> String {
        let date = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        return date + "-" + UUID().uuidString.prefix(6)
    }
}

private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Drops controller feedback from a session that is stopping. InputManager applies feedback and resetFeedback
/// in order on one serial queue (ControllerFeedback's), so feedback that passed before close() is queued ahead
/// of the reset that follows.
final class FeedbackGate: @unchecked Sendable {
    private let lock = NSLock()
    private var open = true

    /// Core thread. Holds the lock only while `deliver` queues the event.
    func pass(_ deliver: () -> Void) {
        lock.withLock { if open { deliver() } }
    }

    func close() { lock.withLock { open = false } }
}

/// Video bytes received since the last stats tick (written on the source thread, read on main).
private final class ByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = 0
    private var arrival: UInt64 = 0

    var lastArrival: UInt64 { lock.withLock { arrival } }

    func reset() { lock.withLock { bytes = 0; arrival = HostClock.now() } }

    func add(_ count: Int) { lock.withLock { bytes += count; arrival = HostClock.now() } }

    func take() -> Int {
        lock.withLock {
            let value = bytes
            bytes = 0
            return value
        }
    }
}
