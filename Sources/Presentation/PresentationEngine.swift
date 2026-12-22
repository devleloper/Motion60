// SPDX-License-Identifier: AGPL-3.0-only
// FrameSink: decoded frames -> frame interpolation + scene-cut test -> PresentScheduler -> MetalPresenterView.
// All mutable state lives on the view's render thread; submit() only hops onto it.
import CoreVideo
import Foundation
import Metal
import QuartzCore
import RemotePlay
import os

/// One frame that reached (or failed to reach) the glass. Host seconds; `presented` is 0 when dropped.
package struct PresentRecord: Sendable {
    package var sequence: UInt64
    package var generated: Bool
    package var target: Double
    package var committed: Double
    package var presented: Double
    package var arrival: Double
    package var decoded: Double
}

package final class PresentationEngine: FrameSink, PresenterClient, @unchecked Sendable {
    package var onVideoPresented: ((Double, Double) -> Void)? {
        get { observers.videoPresented }
        set { lock.withLock { _observers.videoPresented = newValue } }
    }
    package var onFramePresented: ((CVPixelBuffer, ColourTags, Double) -> Void)? {
        get { observers.framePresented }
        set { lock.withLock { _observers.framePresented = newValue } }
    }
    /// Every committed present once its glass time is known (any thread). For measurements.
    package var onPresentRecord: ((PresentRecord) -> Void)? {
        get { observers.presentRecord }
        set { lock.withLock { _observers.presentRecord = newValue } }
    }
    /// Wall time of every completed interpolation, ms (any thread). For measurements.
    package var onInterpolationTiming: ((Double) -> Void)? {
        get { observers.interpolationTiming }
        set { lock.withLock { _observers.interpolationTiming = newValue } }
    }

    /// In-frame FPS/latency HUD (drawn in the Metal pass).
    package var showFPSCounter: Bool {
        get { lock.withLock { _showFPS } }
        set {
            lock.withLock { _showFPS = newValue }
            perform { self.refreshHUD() }
        }
    }

    let telemetry: Telemetry
    let renderTelemetry: RenderTelemetry

    // MARK: State

    private struct Observers {
        var videoPresented: ((Double, Double) -> Void)?
        var framePresented: ((CVPixelBuffer, ColourTags, Double) -> Void)?
        var presentRecord: ((PresentRecord) -> Void)?
        var interpolationTiming: ((Double) -> Void)?
    }
    /// Guards `_observers` and `_showFPS`: set on main, read on the render thread and in Metal's
    /// presented handlers.
    private let lock = NSLock()
    private var _observers = Observers()
    private var observers: Observers { lock.withLock { _observers } }
    private var _showFPS = false

    // Everything below: render thread.
    private let view: MetalPresenterView
    private let thread: RenderThread
    private var settings: StreamSettings
    private let internet: Bool
    /// Apple ML keeps a second session ready; only benchmarks turn it off, for A/B runs.
    private let keepAppleMLWarm: Bool
    private let ctx: RenderContext?
    private var reticleProtection: ReticleProtection?
    private let subtitles = SubtitleDetector()
    private let hud = HUDDetector()
    /// Mid-frame generator chosen by settings.interpolator (nil: not generating). Until it is
    /// ready, real frames are shown on display cadence.
    private var generator: FrameInterpolating?
    /// Metal Motion standing in for Apple ML on pairs it cannot finish in time (busy, or the
    /// frame arrived late): replaying real sessions, ~37% fewer lost generated frames. It also
    /// takes the pixel formats Apple ML does not.
    private var rescue: MetalMotionInterpolator?
    private var rescuedPairs = 0
    private var mlUpscaler: AppleMLUpscaler?
    /// Presents in a row whose Apple ML upscale was ready in time.
    private var upscalesInTime = 0
    private var blender: FrameBlender?
    private var gate = GenerationGate.starting
    private let cutDetector: SceneCutDetector?
    private let scheduler: PresentScheduler
    private var pacer: FramePacer { scheduler.pacer }
    private var panelHz: Double = 60

    private var watchdog = PresentationWatchdog()

    private enum Source: UInt8 {
        // Raw values are the frames.csv backend column.
        case repeatReal = 4, appleML = 6, metalMotion = 7
        /// Metal Motion standing in for Apple ML.
        case rescue = 8
    }

    private struct Record {
        var frame: DecodedFrame
        var mid: CVPixelBuffer?
        var generatedBy = Source.appleML
        var upscaledReal: CVPixelBuffer?
        var upscaledMid: CVPixelBuffer?
        var cut = false
    }
    /// The pairs the pacer still holds, by pacer id.
    private var records: [UInt64: Record] = [:]
    private var previous: DecodedFrame?
    private var nextID: UInt64 = 1
    private var epoch = 0

    // Duplicate-frame detection (a 60 fps stream carrying a 30 fps game).
    private var repeatedFrameCadence = RepeatedFrameCadence()
    private var effectiveFPS: Double = 30
    /// Typical SAD between consecutive new frames (repeat detection threshold).
    private var newFrameSad: Double = 0.02
    private var lastThumbnail: LumaThumbnail?

    private let stats = PresentationStats()
    /// Display-link callback -> its target presentation time, ms (for the drops log line).
    private var linkLead = PercentileWindow(capacity: 120)
    private var interpSamples = 0
    private var lastTelemetryPush: Double = 0

    package init(
        view: MetalPresenterView, settings: StreamSettings, internet: Bool = false, keepAppleMLWarm: Bool = true,
        telemetry: Telemetry = .shared, renderTelemetry: RenderTelemetry = .shared
    ) {
        let thread = view.renderThread
        self.view = view
        self.thread = thread
        self.settings = settings
        mlUpscaler = settings.upscaler == .appleML ? AppleMLUpscaler() : nil
        self.internet = internet
        self.keepAppleMLWarm = keepAppleMLWarm
        self.telemetry = telemetry
        self.renderTelemetry = renderTelemetry
        ctx = try? RenderContext.shared()
        cutDetector = ctx.flatMap { try? SceneCutDetector(context: $0) }
        scheduler = PresentScheduler(clock: CACurrentMediaTime) { time, fire in
            let timer = thread.schedule(atHostTime: time, fire)
            return { if let timer { CFRunLoopTimerInvalidate(timer) } }
        }
        effectiveFPS = Double(settings.streamFPS)
        if let d = view.display { panelHz = d.refreshHz }
        scheduler.onPresent = { [weak self] decision, vsync in self?.show(decision, on: vsync) }
        scheduler.onMissedDeadline = { [weak self] id in self?.noteMissedDeadline(id) }
        view.client = self
        perform {
            self.pacer.setSourceInterval(1 / max(1, self.effectiveFPS))
            self.rebuildBackends()
            self.view.sharpness = Float(settings.sharpness)
            self.view.upscaler = settings.upscaler
        }
        Diagnostics.shared.event(
            !settings.generateFrames || (internet && settings.streamFPS >= 50)
                ? "render: direct frames"
                : "render: frame generation \(settings.interpolator.title)")
    }

    private func perform(_ block: @escaping () -> Void) { thread.perform(block) }

    /// Main thread. Only the settings that apply mid-stream change (`withLiveSettings`); size, frame rate
    /// and codec are fixed at connect.
    package func update(settings new: StreamSettings) {
        view.apply(new)
        perform {
            let old = self.settings
            self.settings = new
            self.view.sharpness = Float(new.sharpness)
            self.view.upscaler = new.upscaler
            if old.upscaler != new.upscaler {
                self.mlUpscaler = new.upscaler == .appleML ? AppleMLUpscaler() : nil
            }
            let generationChanged = old.generateFrames != new.generateFrames
            if generationChanged {
                self.epoch += 1
                self.scheduler.forgetVsync()
                self.records.removeAll()
                self.previous = nil
                self.subtitles.reset()
                self.hud.reset()
                self.resetFrameCadence()
                self.pacer.reset()
                self.stats.resetPresentation()
                self.interpSamples = 0
                self.setGate(new.generateFrames ? .starting : .direct)
            }
            if (generationChanged && new.generateFrames && self.generator == nil) || old.interpolator != new.interpolator {
                self.rebuildBackends()
            }
        }
    }

    /// Ends presentation for good: pending work is dropped, then the display link and the render
    /// thread stop. Main thread, once the video source has stopped delivering frames. `finished` runs on
    /// main once the render thread holds no reference to the engine: the engine owns an NSView, so its
    /// owner should release it then.
    package func stop(finished: (() -> Void)? = nil) {
        perform {
            self.epoch += 1
            self.scheduler.forgetVsync()
            self.records.removeAll()
            self.previous = nil
        }
        view.stopRendering(finished: finished)
    }

    // MARK: FrameSink

    package func submit(_ frame: DecodedFrame) {
        perform { self.receive(frame) }
    }

    package func reset() {
        subtitles.reset()
        hud.reset()
        perform {
            self.epoch += 1
            self.records.removeAll()
            self.previous = nil
            self.resetFrameCadence()
            self.scheduler.forgetVsync()
            self.pacer.reset()
            self.interpSamples = 0
            self.generator?.reset()
            self.rescue?.reset()
            self.stats.resetPresentation()
            // Decoder, generator and pool buffers of the old stream stay cached until flushed.
            if let ctx = self.ctx { CVMetalTextureCacheFlush(ctx.textureCache, 0) }
        }
    }

    // MARK: Backends

    private func rebuildBackends() {
        blender = nil
        reticleProtection = nil
        generator = nil
        rescue = nil
        rescuedPairs = 0
        interpSamples = 0
        pacer.reset()
        prune()
        guard settings.generateFrames else {
            setGate(.direct)
            return
        }
        if internet && settings.streamFPS >= 50 {
            setGate(.internetPlay60)
            return
        }
        guard let ctx else { setGate(.noMetal); return }
        blender = try? FrameBlender(context: ctx)
        reticleProtection = try? ReticleProtection(context: ctx)
        generator = Self.makeGenerator(settings, keepAppleMLWarm: keepAppleMLWarm, context: ctx)
        generator?.prepare(width: Int(settings.width), height: Int(settings.height))
        if generator?.kind == .appleML {
            rescue = try? MetalMotionInterpolator(context: ctx)
            rescue?.prepare(width: Int(settings.width), height: Int(settings.height))
        }
        Diagnostics.shared.event("render: backend \(generator?.kind.backendName ?? "none (no generator available)")")
    }

    /// The chosen generator, or the other one when it is unavailable on this Mac.
    static func makeGenerator(_ settings: StreamSettings, keepAppleMLWarm: Bool, context: RenderContext) -> FrameInterpolating? {
        let metal = { (try? MetalMotionInterpolator(context: context)) as FrameInterpolating? }
        let apple = { AppleLLFIInterpolator.isSupported ? AppleLLFIInterpolator(keepWarm: keepAppleMLWarm) as FrameInterpolating : nil }
        switch settings.interpolator {
        case .metalMotion: return metal() ?? apple()
        case .appleML: return apple() ?? metal()
        }
    }

    private func displayAllowsGeneration() -> Bool {
        if effectiveFPS >= 50 {
            setGate(.source60)
            return false
        }
        if 2 * panelHz < 3 * effectiveFPS - 0.5 {
            setGate(.displayTooSlow)
            return false
        }
        return true
    }

    private func setGate(_ new: GenerationGate) {
        guard new != gate else { return }
        Diagnostics.shared.event("render: generation \(new.text)")
        gate = new
    }

    /// Watchdog transitions: log them, and on a resume forget everything learned while the glass
    /// was not being reached (present lag, drains).
    private func respond(to transition: PresentationWatchdog.Transition?, target: Double? = nil) {
        guard let transition else { return }
        switch transition {
        case .paused:
            Diagnostics.shared.event("render: presentation paused (\(view.visibilitySummary))")
        case let .stalled(committed, duration):
            Diagnostics.shared.event(
                String(
                    format: "render: presentation stalled (%d presents committed, none on the glass for %.0f ms; %@)",
                    committed, duration * 1000, view.visibilitySummary))
            // Start the pacer over and put the newest real frame up at once (it goes through
            // the same layer, so it shows only if the window server takes presents again).
            epoch += 1
            scheduler.forgetVsync()
            pacer.reset(keepingBudget: true)
            records.removeAll()
            if let frame = previous, let target {
                present(frame.pixelBuffer, generated: false, first: false, frame: frame, target: target)
            }
        case let .resumed(reason):
            Diagnostics.shared.event("render: presentation resumed (\(reason))")
            pacer.resetPresentLag()
        }
    }

    // MARK: Frame intake

    private func receive(_ frame: DecodedFrame) {
        if frame.discontinuity { subtitles.reset(); hud.reset() }
        if settings.generateFrames && settings.streamFPS >= 50 && !internet {
            if frame.discontinuity { resetFrameCadence() }
            let thumb = LumaThumbnail(frame.pixelBuffer)
            defer { lastThumbnail = thumb }
            if let thumb, let last = lastThumbnail {
                // Repeats are not bit-identical after compression: compare with the scene's own
                // frame-to-frame change (EMA of the clearly new frames), not a fixed tiny threshold.
                let sad = thumb.sad(last)
                let threshold = max(0.002, min(0.012, 0.3 * newFrameSad))
                if sad > threshold { newFrameSad += (sad - newFrameSad) * 0.1 }
                let discard = repeatedFrameCadence.observe(nearRepeat: sad < threshold)
                let transportFPS = Double(settings.streamFPS)
                setEffectiveFPS(repeatedFrameCadence.isHalfRate ? transportFPS / 2 : transportFPS)
                if discard { return }
            } else if thumb == nil {
                resetFrameCadence()
            }
        }
        accept(frame)
    }

    private func resetFrameCadence() {
        lastThumbnail = nil
        repeatedFrameCadence = RepeatedFrameCadence()
        setEffectiveFPS(Double(settings.streamFPS))
    }

    private func setEffectiveFPS(_ fps: Double) {
        guard fps != effectiveFPS else { return }
        effectiveFPS = fps
        pacer.setSourceInterval(1 / max(1, fps))
        Diagnostics.shared.event(String(format: "render: effective source cadence %.0f fps", fps))
    }

    private func accept(_ frame: DecodedFrame) {
        watchdog.noteFrame(at: CACurrentMediaTime())
        let id = nextID
        nextID += 1
        let prev = previous
        previous = frame
        records[id] = Record(frame: frame)

        let frameGenerator = generator(for: frame.pixelBuffer)
        // With no generator, 8-bit 4:2:0 counts as supported: the gate then blames the
        // generator, not the format.
        let supportsInterpolation = frameGenerator?.accepts(frame.pixelBuffer) ?? PixelFormats.is8Bit420(frame.pixelBuffer)
        let eligible = settings.generateFrames && supportsInterpolation && displayAllowsGeneration()
        let generating = eligible && frameGenerator?.isReady(for: frame.pixelBuffer) == true
        if !supportsInterpolation {
            setGate(.unsupportedFormat)
        } else if eligible && !generating {
            let width = CVPixelBufferGetWidth(frame.pixelBuffer), height = CVPixelBufferGetHeight(frame.pixelBuffer)
            let failed = frameGenerator?.failed(width: width, height: height) ?? true
            setGate(failed ? .unavailable(frameGenerator?.kind) : .loading(frameGenerator?.kind))
            frameGenerator?.prepare(width: width, height: height)
        }
        pacer.generatesFrames = generating
        var pairInterpolator: FrameInterpolating?
        if generating, let prev, !frame.discontinuity, prev.colourTags == frame.colourTags,
            let frameGenerator, frameGenerator.isReady(for: prev.pixelBuffer)
        {
            setGate(.generating(frameGenerator.kind))
            pairInterpolator = frameGenerator
        }
        let generatedCount = pairInterpolator != nil ? 1 : 0
        let decoded = HostClock.seconds(frame.decodedHostTime > 0 ? frame.decodedHostTime : HostClock.now())
        let anchor = pacer.frameArrived(id: id, decodedTime: decoded, generated: generatedCount)
        if generating && pairInterpolator == nil && prev != nil {
            pacer.noteFallback()  // discontinuity / size change / no backend: B repeats
            Diagnostics.shared.setBackend(Source.repeatReal.rawValue, discontinuity: frame.discontinuity, sequence: frame.sequence)
        }
        if var pairInterpolator, let prev {
            if let rescue, pairInterpolator !== rescue, pairInterpolator.isBusy || decoded - anchor >= Self.rescueLateness, !rescue.isBusy {
                pairInterpolator = rescue
                noteRescue(seq: frame.sequence, why: decoded - anchor >= Self.rescueLateness ? "late" : "busy")
            }
            startPair(id: id, previous: prev.pixelBuffer, current: frame.pixelBuffer, interpolator: pairInterpolator)
        }
        requestUpscale(frame.pixelBuffer, id: id, generated: false)
        scheduler.frameQueued()
        prune()
    }

    /// The generator for this frame: one that does not take its pixel format hands the pair to
    /// the rescue generator (Metal Motion behind Apple ML), if there is one.
    private func generator(for buffer: CVPixelBuffer) -> FrameInterpolating? {
        guard let generator, !generator.accepts(buffer) else { return generator }
        return rescue
    }

    private func startPair(id: UInt64, previous: CVPixelBuffer, current: CVPixelBuffer, interpolator: FrameInterpolating) {
        let requestEpoch = epoch, anchor = pacer.anchor(of: id)
        guard let seq = records[id]?.frame.sequence else { return }

        // Run beside the interpolation; the pacer holds the generated frame until it reports.
        if settings.sceneCutFallback, let detector = cutDetector {
            pacer.awaitSceneCut(id: id)
            detector.detect(previous: previous, current: current) { [weak self] result in
                self?.perform {
                    guard let self, requestEpoch == self.epoch else { return }
                    let cut = result?.isCut ?? false
                    if cut {
                        self.records[id]?.cut = true
                        self.subtitles.reset()
                        self.hud.reset()
                        Diagnostics.shared.event(String(format: "render: scene cut seq %llu (sad %.3f hist %.3f)", seq, result?.sad ?? 0, result?.histogramDistance ?? 0))
                    }
                    if self.pacer.sceneCutChecked(id: id, isCut: cut) { self.scheduler.generatedFrameDecided(id) }
                }
            }
        }
        if settings.protectSubtitles && settings.reticleInputProtection, let protection = reticleProtection {
            protection.prepare(previous: previous, current: current) { [weak self] pair in
                self?.perform {
                    guard let self, requestEpoch == self.epoch, self.records[id] != nil, self.records[id]?.cut != true else { return }
                    self.interpolatePair(id: id, previous: previous, current: current, interpolator: interpolator, prepared: pair, anchor: anchor)
                }
            }
        } else {
            interpolatePair(id: id, previous: previous, current: current, interpolator: interpolator, prepared: nil, anchor: anchor)
        }
    }

    private func interpolatePair(
        id: UInt64, previous: CVPixelBuffer, current: CVPixelBuffer,
        interpolator: FrameInterpolating, prepared: ReticleProtection.Pair?, anchor: Double?
    ) {
        let requestEpoch = epoch
        guard let seq = records[id]?.frame.sequence else { return }
        records[id]?.generatedBy = source(of: interpolator)
        Diagnostics.shared.mark(.interpStart, sequence: seq)
        let signpost = Diagnostics.signposter.beginInterval("interpolate", id: Diagnostics.signposter.makeSignpostID())
        interpolator.interpolate(previous: prepared?.filledPrevious ?? previous, current: prepared?.filledCurrent ?? current) { [weak self] result in
            self?.perform {
                Diagnostics.signposter.endInterval("interpolate", signpost)
                guard let self, requestEpoch == self.epoch else { return }
                Diagnostics.shared.mark(.interpEnd, sequence: seq)
                if result.frame != nil {
                    self.stats.noteInterpolation(ms: result.wallMs)
                    self.observers.interpolationTiming?(result.wallMs)
                    // midArrived skips the first samples for the budget (pipeline compile, clocks).
                    self.interpSamples += 1
                } else if result.failure == .busy, let rescue = self.rescue, interpolator !== rescue, self.records[id] != nil {
                    self.noteRescue(seq: seq, why: "busy")
                    self.interpolatePair(id: id, previous: previous, current: current, interpolator: rescue, prepared: prepared, anchor: anchor)
                    return
                } else if let failure = result.failure {
                    Diagnostics.shared.event("render: \(interpolator.kind.backendName) failed seq \(seq): \(failure)")
                }
                guard let mid = result.frame else { self.midArrived(id: id, mid: nil, anchor: anchor); return }
                if let prepared, let protection = self.reticleProtection {
                    protection.restore(prepared, generated: mid) { [weak self] out in
                        self?.perform {
                            guard let self, requestEpoch == self.epoch else { return }
                            guard let out else { self.midArrived(id: id, mid: nil, anchor: anchor); return }
                            self.protectGenerated(id: id, previous: previous, current: current, mid: out, reticleRestored: true, anchor: anchor)
                        }
                    }
                } else {
                    self.protectGenerated(id: id, previous: previous, current: current, mid: mid, reticleRestored: false, anchor: anchor)
                }
            }
        }
    }

    /// Apple ML needs ~11 ms per 1080p pair (M4 Pro); a frame decoded this far behind its anchor would miss its slot.
    static let rescueLateness = 0.006

    private func source(of interpolator: FrameInterpolating) -> Source {
        if interpolator === rescue { return .rescue }
        switch interpolator.kind {
        case .appleML: return .appleML
        case .metalMotion: return .metalMotion
        }
    }

    private func noteRescue(seq: UInt64, why: String) {
        rescuedPairs += 1
        if rescuedPairs <= 3 || rescuedPairs % 100 == 0 {
            Diagnostics.shared.event("render: rescue seq \(seq) via Metal Motion (\(why)), \(rescuedPairs) so far")
        }
    }

    private func protectGenerated(id: UInt64, previous: CVPixelBuffer, current: CVPixelBuffer, mid: CVPixelBuffer, reticleRestored: Bool, anchor: Double?) {
        let automatic = settings.protectSubtitles
        let manual = settings.hudRegions.compactMap(\.box)
        guard automatic || !manual.isEmpty, let blender else { midArrived(id: id, mid: mid, anchor: anchor); return }
        let requestEpoch = epoch, time = CACurrentMediaTime()
        blender.keepSubtitles(
            previous: previous, current: current, generated: mid,
            regions: automatic ? subtitles.regions(for: current, at: time) : [],
            hudRegions: manual + (automatic ? hud.regions(previous: previous, current: current, at: time) : []),
            protectCrosshair: automatic && !reticleRestored
        ) { [weak self] out in
            self?.perform {
                guard let self, requestEpoch == self.epoch else { return }
                self.midArrived(id: id, mid: out ?? mid, anchor: anchor)
            }
        }
    }

    private func midArrived(id: UInt64, mid: CVPixelBuffer?, anchor: Double?) {
        guard records[id]?.cut != true else { return }
        // Late completions still teach the budget after their presentation slot has expired.
        if mid != nil, interpSamples > 10, let anchor {
            pacer.noteReadyOffset(CACurrentMediaTime() - anchor)
        }
        guard var record = records[id], record.mid == nil else { return }
        record.mid = mid
        records[id] = record
        if let mid { requestUpscale(mid, id: id, generated: true) }
        if pacer.midFinished(id: id, ok: mid != nil) { scheduler.generatedFrameDecided(id) }
    }

    private func requestUpscale(_ frame: CVPixelBuffer, id: UInt64, generated: Bool) {
        guard let mlUpscaler, view.benefitsFrom720pUpscale else { return }
        mlUpscaler.submit(frame) { [weak self, weak mlUpscaler] buffer in
            guard let buffer else { return }
            self?.perform {
                guard let self, let mlUpscaler, self.mlUpscaler === mlUpscaler else { return }
                if generated { self.records[id]?.upscaledMid = buffer } else { self.records[id]?.upscaledReal = buffer }
            }
        }
    }

    /// Records of pairs the pacer no longer holds will never be shown.
    private func prune() {
        let live = Set(pacer.entries.map(\.id))
        for id in records.keys where !live.contains(id) { records[id] = nil }
    }

    // MARK: Display link

    func presenter(_ view: MetalPresenterView, tick: DisplayTick) {
        let now = CACurrentMediaTime()
        linkLead.add((tick.targetTime - now) * 1000)
        respond(to: watchdog.noteTick(at: now))
        if let stall = watchdog.check(now: now) {
            respond(to: stall, target: tick.targetTime)
            return pushTelemetry(now: now, refresh: tick.refresh)
        }
        scheduler.displayTick(target: tick.targetTime, refresh: tick.refresh)
        pushTelemetry(now: CACurrentMediaTime(), refresh: tick.refresh)
    }

    func presenterScreenChanged(_ view: MetalPresenterView, display: DisplayInfo?) {
        let hz = display?.refreshHz ?? 60
        Diagnostics.shared.event(
            String(
                format: "render: display %@ (%u) %.2f Hz builtIn=%d link=%@",
                display?.name ?? "none", display?.id ?? 0, hz, display?.isBuiltIn == true ? 1 : 0, view.linkKind))
        perform {
            self.panelHz = hz
            self.scheduler.forgetVsync()
            self.pacer.resetPresentLag()
            self.stats.resetPresentation()
        }
    }

    func presenterVisibilityChanged(_ view: MetalPresenterView, visible: Bool) {
        perform {
            self.stats.resetPresentation()
            self.respond(to: self.watchdog.noteVisible(visible, at: CACurrentMediaTime()))
        }
    }

    // MARK: Presentation

    /// The scheduler's choice for `vsync`: the pair's real frame or one of its generated frames.
    private func show(_ decision: PacerDecision, on vsync: PresentScheduler.Vsync) {
        defer { prune() }
        switch decision {
        case let .real(id, early):
            guard let record = records[id] else { return }
            if early {
                Diagnostics.shared.setBackend(Source.repeatReal.rawValue, discontinuity: record.frame.discontinuity, sequence: record.frame.sequence)
            }
            present(
                record.frame.pixelBuffer, upscaled: upscaledIfSteady(record.upscaledReal), generated: false, first: false, frame: record.frame,
                target: vsync.target)
        case let .generated(id, index):
            guard let record = records[id], let mid = record.mid else { return }
            if index == 0 {
                Diagnostics.shared.setBackend(record.generatedBy.rawValue, sequence: record.frame.sequence)
            }
            present(
                mid, upscaled: upscaledIfSteady(record.upscaledMid), generated: true, first: index == 0, frame: record.frame,
                target: vsync.target)
        case .hold, .waitForMid:
            return
        }
    }

    private func noteMissedDeadline(_ id: UInt64) {
        guard let record = records[id], record.mid == nil, !record.cut else { return }
        Diagnostics.shared.event("render: missed deadline seq \(record.frame.sequence): nothing generated, real frame shown early")
    }

    /// Upscaled output only after a run of presents that all had theirs in time: a borderline
    /// upscaler otherwise flips image to image between ML and plain scaling (sharpness pumping).
    private func upscaledIfSteady(_ upscaled: CVPixelBuffer?) -> CVPixelBuffer? {
        guard mlUpscaler != nil else { upscalesInTime = 0; return nil }
        upscalesInTime = upscaled == nil ? 0 : upscalesInTime + 1
        return upscalesInTime >= Self.steadyUpscales ? upscaled : nil
    }

    /// About half a second of output at 120 fps, a second at 60.
    static let steadyUpscales = 60

    /// `first`: the pair's first generated frame (its glass time is the frames.csv mid column).
    private func present(
        _ buffer: CVPixelBuffer, upscaled: CVPixelBuffer? = nil, generated: Bool, first: Bool, frame: DecodedFrame,
        target: Double
    ) {
        let stats = self.stats
        let observers = self.observers
        let arrival = HostClock.seconds(frame.arrivalHostTime)
        let seq = frame.sequence
        let signpost = Diagnostics.signposter.beginInterval("present", id: Diagnostics.signposter.makeSignpostID())
        let decodedAt = HostClock.seconds(frame.decodedHostTime)
        let hold = pacer.presentHold(panelRefresh: 1 / max(1, panelHz))
        let presentAt = target + hold
        let committed = view.render(buffer, upscaled: upscaled, tags: frame.colourTags, targetTime: presentAt) {
            [weak self] committed, presented in
            Diagnostics.signposter.endInterval("present", signpost)
            observers.presentRecord?(
                PresentRecord(sequence: seq, generated: generated, target: target, committed: committed, presented: presented, arrival: arrival, decoded: decodedAt))
            if presented > 0, !generated || first {
                Diagnostics.shared.mark(generated ? .midPresented : .realPresented, sequence: seq, at: HostClock.ticks(seconds: presented))
            }
            stats.notePresented(at: presented, generated: generated, arrival: arrival)
            // Glass time vs target lets the pacer see a backed-up present queue.
            if presented > 0 {
                observers.framePresented?(buffer, frame.colourTags, presented)
                if !generated { observers.videoPresented?(arrival, presented) }
                self?.perform {
                    guard let self else { return }
                    self.pacer.notePresented(target: target, presented: presented, hold: hold)
                    self.respond(to: self.watchdog.noteGlass(at: CACurrentMediaTime()))
                }
            }
        }
        guard let committed else {
            Diagnostics.signposter.endInterval("present", signpost)
            stats.noteRenderFailed()
            return
        }
        stats.noteSubmitted(at: committed)
        watchdog.noteCommitted(at: committed)
        // Handoff lag: frame arrival to handing it to the display.
        if !generated, arrival > 0 { stats.noteHandoff(ms: (committed - arrival) * 1000) }
    }

    // MARK: Telemetry

    private func pushTelemetry(now: Double, refresh: Double) {
        guard now - lastTelemetryPush >= 0.25 else { return }
        lastTelemetryPush = now
        let snapshot = stats.snapshot(now: now)
        let counters = pacer.counters
        logPhaseSteps(counters, snapshot: snapshot, now: now)
        if now - lastLagLog >= 5, snapshot.handoffMean > 0 {
            lastLagLog = now
            Diagnostics.shared.event(
                String(
                    format: "lag: arrival->handoff real mean %.1f p95 %.1f ms | arrival->glass real mean %.1f p95 %.1f, generated p50 %.1f ms",
                    snapshot.handoffMean, snapshot.handoffP95, snapshot.latencyMean, snapshot.latencyP95, snapshot.generatedLatencyP50))
        }
        let label = gate.text
        telemetry.update { t in
            t.measuredAt = now
            (t.inputWidth, t.inputHeight, t.outputWidth, t.outputHeight) = view.lastDimensions
            t.visible = view.visibleForStats
            t.submittedFPS = snapshot.submitted
            t.panelHz = panelHz
            t.encodedScale = view.lastUpscaleMethod
            t.gapP95Ms = snapshot.presentation.p95Ms
            t.displayedFPS = snapshot.displayed
            t.generatedFPS = snapshot.generated
            t.linkHz = refresh > 0 ? 1 / refresh : 0
            t.interpolateMsP50 = snapshot.interpP50
            t.interpolateMsP99 = snapshot.interpP99
            t.arrivalToPresentMsP50 = snapshot.latencyP50
            t.droppedFrames = counters.droppedReal + snapshot.unpresented
            t.repeatedFrames = counters.repeatedSlots
            t.fallbackFrames = counters.skippedMid
            t.interpolationBackend = label
        }
        updateHUD(snapshot, refresh: refresh)
        renderTelemetry.update { $0.realArrivalToPhotonMsP50 = snapshot.latencyP50 }
    }

    private var loggedCounters = PacerCounters()
    private var lastLagLog: Double = 0

    private var loggedDrops: (real: UInt64, unpresented: UInt64, failed: UInt64) = (0, 0, 0)
    private var lastDropLog: Double = 0

    /// Event-log lines for pacer phase steps, queue drains and drops (render thread, <= 4x/s).
    /// Drops are split (pacer evictions vs drawables the compositor dropped vs renders that got
    /// no drawable) with the link's tick period and lead, at most every 5 s.
    private func logPhaseSteps(_ counters: PacerCounters, snapshot: PresentationStats.Snapshot, now: Double) {
        let old = loggedCounters
        loggedCounters = counters
        let drops = (counters.droppedReal, snapshot.unpresented, snapshot.renderFailed)
        if drops != loggedDrops, now - lastDropLog >= 5 {
            Diagnostics.shared.event(
                String(
                    format:
                        "render: drops real %llu (+%llu) unpresented %llu (+%llu) noDrawable %llu (+%llu) | tick %.2f ms, link lead p50 %.1f ms, image hold %d, present hold %.1f ms",
                    drops.0, drops.0 - loggedDrops.real, drops.1, drops.1 - loggedDrops.unpresented,
                    drops.2, drops.2 - loggedDrops.failed, pacer.refresh * 1000, linkLead.percentile(0.5),
                    pacer.holdSteps, pacer.presentHold(panelRefresh: 1 / max(1, panelHz)) * 1000))
            loggedDrops = (drops.0, drops.1, drops.2)
            lastDropLog = now
        }
        let ms = pacer.budget * 1000
        if counters.phaseEarlier > old.phaseEarlier { Diagnostics.shared.event(String(format: "render: pacer phase one refresh earlier (slack; budget %.1f ms)", ms)) }
        if counters.phaseLater > old.phaseLater { Diagnostics.shared.event(String(format: "render: pacer phase later (missed deadlines; budget %.1f ms)", ms)) }
        if counters.queueDrains > old.queueDrains {
            Diagnostics.shared.event(
                String(
                    format: "render: present queue backed up (glass - target %.1f ms, usual %.1f ms): one generated frame left out to drain it",
                    pacer.drainLag.lag * 1000, pacer.drainLag.usual * 1000))
        }
    }

    // MARK: HUD (render thread; refreshed with telemetry, <= 4x/s)

    private var statsOverlay = StatsOverlay()
    private var lastHUD: PresentationStats.Snapshot?
    private var lastHUDRefresh: Double = 1.0 / 60

    private var notice: (text: String, until: Double)?

    /// A short message drawn in the HUD corner even when the overlay is off. Any thread.
    package func showNotice(_ text: String, seconds: Double) {
        perform {
            self.notice = (text, CACurrentMediaTime() + seconds)
            self.refreshHUD()
        }
    }

    private var activeNotice: HUDLine? {
        guard let notice, CACurrentMediaTime() < notice.until else { return nil }
        return HUDLine(text: notice.text)
    }

    private func refreshHUD() {
        if let s = lastHUD { updateHUD(s, refresh: lastHUDRefresh) } else if !showFPSCounter { view.setHUD(activeNotice.map { [$0] }) }
    }

    private func updateHUD(_ s: PresentationStats.Snapshot, refresh: Double) {
        lastHUD = s
        lastHUDRefresh = refresh
        guard showFPSCounter else { view.setHUD(activeNotice.map { [$0] }); return }
        var lines = statsOverlay.lines(
            stats: s, refresh: refresh, now: CACurrentMediaTime(), gate: gate, generateFrames: settings.generateFrames,
            effectiveFPS: effectiveFPS, network: telemetry.snapshot, upscale: view.lastUpscaleMethod, dimensions: view.lastDimensions)
        if let probe = LatencyProbe.status.text { lines.append(HUDLine(text: probe)) }
        if let notice = activeNotice { lines.append(notice) }
        view.setHUD(lines)
    }
}
