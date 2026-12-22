// SPDX-License-Identifier: AGPL-3.0-only
// CAMetalLayer view presenting 4:2:0 frames, driven by a per-screen NSView.displayLink on a render thread.
// No CPU waits on the GPU: frame textures stay alive through command-buffer handlers.
import AppKit
import CoreVideo
import Metal
import QuartzCore
import RemotePlay
import os

/// A run loop thread that owns the display link, the pacer and all presentation state.
final class RenderThread: Thread, @unchecked Sendable {
    private var runLoop: CFRunLoop?
    private let started = DispatchSemaphore(value: 0)
    /// Guards `stopRequested`, `stopped` and `whenStopped`.
    private let stopLock = NSLock()
    private var stopRequested = false
    private var stopped = false
    private var whenStopped: [() -> Void] = []

    override init() {
        super.init()
        name = "framelift.render"
        qualityOfService = .userInteractive
        start()
        started.wait()
    }

    override func main() {
        runLoop = CFRunLoopGetCurrent()
        // Keep the run loop alive with no other sources.
        var ctx = CFRunLoopSourceContext()
        let source = CFRunLoopSourceCreate(nil, 0, &ctx)
        CFRunLoopAddSource(runLoop, source, .defaultMode)
        started.signal()
        // This pool drains only when a 1 s run times out, so every block, timer and display-link
        // callback drains its own: a drawable must not outlive the callback that used it.
        while !isCancelled {
            autoreleasepool { _ = CFRunLoopRunInMode(.defaultMode, 1.0, false) }
        }
    }

    /// Any thread. Dropped once a stop has been requested.
    func perform(_ block: @escaping () -> Void) {
        guard let runLoop else { return }
        // Queued under the lock, so no block can land behind the stop block.
        stopLock.withLock {
            guard !stopRequested else { return }
            enqueue(block, on: runLoop)
        }
    }

    private func enqueue(_ block: @escaping () -> Void, on runLoop: CFRunLoop) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { autoreleasepool(invoking: block) }
        CFRunLoopWakeUp(runLoop)
    }

    /// One-shot timer at host time `hostSeconds` (CACurrentMediaTime base) on this thread.
    func schedule(atHostTime hostSeconds: Double, _ block: @escaping () -> Void) -> CFRunLoopTimer? {
        guard let runLoop else { return nil }
        let fire = CFAbsoluteTimeGetCurrent() + (hostSeconds - CACurrentMediaTime())
        let timer = CFRunLoopTimerCreateWithHandler(nil, fire, 0, 0, 0) { _ in autoreleasepool(invoking: block) }
        CFRunLoopTimerSetTolerance(timer, 0)
        CFRunLoopAddTimer(runLoop, timer, .defaultMode)
        return timer
    }

    /// Any thread. Blocks already queued still run; later ones are dropped, then the thread ends.
    /// `finished` runs on main after the last block has run and released what it captured, so an owner
    /// that waits for it drops the last reference to its objects on main, not here.
    func stop(finished: (() -> Void)? = nil) {
        let (alreadyRequested, alreadyStopped) = stopLock.withLock {
            let state = (stopRequested, stopped)
            stopRequested = true
            if let finished, !stopped { whenStopped.append(finished) }
            return state
        }
        if alreadyStopped, let finished { DispatchQueue.main.async(execute: finished) }
        guard !alreadyRequested, let runLoop else { return }
        enqueue({ [self] in
            cancel()
            CFRunLoopStop(CFRunLoopGetCurrent())
            let callbacks = stopLock.withLock {
                stopped = true
                let callbacks = whenStopped
                whenStopped = []
                return callbacks
            }
            for callback in callbacks { DispatchQueue.main.async(execute: callback) }
        }, on: runLoop)
    }
}

/// One display-link callback, on the render thread.
struct DisplayTick {
    /// Host time (s) at which a frame committed now will be on screen.
    var targetTime: Double
    /// Refresh period of the screen the view is on (s).
    var refresh: Double
}

protocol PresenterClient: AnyObject {
    /// Render thread.
    func presenter(_ view: MetalPresenterView, tick: DisplayTick)
    /// Main thread: the window moved to another screen (or the link was rebuilt).
    func presenterScreenChanged(_ view: MetalPresenterView, display: DisplayInfo?)
    /// Main thread: the window became visible or not (occlusion, hidden, minimised).
    func presenterVisibilityChanged(_ view: MetalPresenterView, visible: Bool)
}

package final class MetalPresenterView: NSView {
    // Set up once on the main thread, then read-only.
    /// The stream's fixed output size (nil: the view's own pixels).
    let fixedPixels: CGSize?
    weak var client: PresenterClient?
    let renderThread = RenderThread()
    package private(set) var metalLayer: CAMetalLayer!
    private var context: RenderContext?
    /// Final-present encoder (YUV->RGB, upscale, HUD).
    private var presentEncoder: PresentEncoder?
    private var hud: HUDText?

    // Main thread.
    /// Pin the link at 60 Hz on 120 Hz screens.
    private let preferSixtyHz: Bool
    private var drawableCount: Int
    private var viewLink: CADisplayLink?
    /// stopRendering() was called: no display link is made again.
    private var renderingStopped = false
    private var screenObserver: NSObjectProtocol?
    private var screenParamsObserver: NSObjectProtocol?
    private var visibilityObservers: [NSObjectProtocol] = []
    private var lastVisible: Bool?

    // Render thread.
    var sharpness: Float = Float(StreamSettingsLimits.defaultSharpness)
    var upscaler: Upscaler = .sharp
    /// Input and drawable size of the last present.
    private(set) var lastDimensions = (inputWidth: 0, inputHeight: 0, outputWidth: 0, outputHeight: 0)
    /// What the last present ran: differs from `upscaler` when the frame was not enlarged or
    /// MetalFX was unavailable.
    private(set) var lastUpscaleMethod: UpscaleMethod = .bilinear
    private var lastUpscaleLog: Double = 0
    private var lastSlowDrawableLog: Double = 0
    private var colourSource: (tags: ColourTags, mode: ColourMode)?
    private var requestedLayerSpace = LayerColourSpace.sRGB
    private var requestedLayerRevision = 0
    private var hudVisible = false
    /// Refresh measured from consecutive targets of `measuredLink`.
    private var measuredLink: ObjectIdentifier?
    private var lastTarget: Double = 0
    private var measuredRefresh: Double = 0

    /// Render thread: lines of the in-frame HUD, nil hides it. Drawn in the same render pass
    /// as the video (no overlay layer), so direct-to-display stays possible.
    func setHUD(_ lines: [HUDLine]?) {
        guard let lines else { hudVisible = false; return }
        hud?.update(lines)
        hudVisible = true
    }

    /// The link the render thread may still add to its run loop (main sets it, the render thread adds).
    private let linkToAdd = OSAllocatedUnfairLock<ObjectIdentifier?>(initialState: nil)
    /// Guards the underscored fields: written on main, read on the render thread and others.
    private let stateLock = NSLock()
    private var _colourMode: ColourMode
    private var _appliedLayerRevision = 0
    private var _visibleForStats: Bool?
    private var _visibility = "visible=? active=? space=? key=?"
    private var _display: DisplayInfo?
    private var _drawableSize = CGSize.zero
    private var _requestedHalfRate = false
    private var _screenRefresh: Double = 1.0 / 60
    /// The panel's own scan-out period, independent of the callback rate.
    private var _panelRefresh: Double = 1.0 / 60
    /// The screen's refresh as last read; a change (e.g. Variable <-> fixed) rebuilds the display link.
    private var _refreshCapability: RefreshCapability?

    var visibleForStats: Bool? { stateLock.withLock { _visibleForStats } }
    var display: DisplayInfo? { stateLock.withLock { _display } }
    var benefitsFrom720pUpscale: Bool { stateLock.withLock { Self.fitsAbove720p(_drawableSize) } }

    nonisolated private static func fitsAbove720p(_ size: CGSize) -> Bool {
        size.width > CGFloat(AppleMLUpscaler.inputWidth) && size.height > CGFloat(AppleMLUpscaler.inputHeight)
    }
    /// Window visibility for the event log (any thread): occlusion, app active, Space, key.
    var visibilitySummary: String { stateLock.withLock { _visibility } }
    /// Main thread.
    var linkKind: String { viewLink != nil ? "NSView.displayLink" : "none" }

    /// Output size, display-link rate, buffering and colour come from `settings`; buffering and colour
    /// can change later through `apply(_:)`.
    init(frame: NSRect, settings: StreamSettings) {
        fixedPixels = settings.outputResolution.pixels
        preferSixtyHz = settings.lockSixtyHz
        drawableCount = settings.displayBuffering.drawableCount
        _colourMode = settings.colourMode
        super.init(frame: frame)
        commonInit()
    }

    /// Never loaded from a nib: the settings come from the stream.
    required init?(coder: NSCoder) { nil }

    deinit {
        viewLink?.invalidate()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        for observer in visibilityObservers { NotificationCenter.default.removeObserver(observer); NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        if let screenParamsObserver { NotificationCenter.default.removeObserver(screenParamsObserver) }
        renderThread.stop()
    }

    private func commonInit() {
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        do {
            let ctx = try RenderContext.shared()
            context = ctx
            presentEncoder = try PresentEncoder(context: ctx)
            hud = HUDText(device: ctx.device)
        } catch {
            NSLog("[render] presenter setup failed: %@", "\(error)")
        }
        // Switching the display to Variable (or back) mid-stream changes no window screen: re-read it.
        screenParamsObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.screenParametersChanged() }
        }
    }

    /// Main thread. The presentation settings that apply mid-stream: colour (on the next present) and buffering.
    func apply(_ settings: StreamSettings) {
        dispatchPrecondition(condition: .onQueue(.main))
        stateLock.withLock { _colourMode = settings.colourMode }
        let count = settings.displayBuffering.drawableCount
        guard count != drawableCount else { return }
        drawableCount = count
        guard let metalLayer, metalLayer.maximumDrawableCount != count else { return }
        metalLayer.maximumDrawableCount = count
        Diagnostics.shared.event("render: display buffering \(count) drawables")
    }

    private func screenParametersChanged() {
        guard let screen = window?.screen else { return }
        let now = RefreshCapability.of(screen)
        if stateLock.withLock({ _refreshCapability }) != now { rebuildDisplayLink() }
    }

    package override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = context?.device ?? MTLCreateSystemDefaultDevice()
        layer.pixelFormat = PresentEncoder.outputFormat
        layer.framebufferOnly = true
        layer.maximumDrawableCount = drawableCount
        layer.presentsWithTransaction = false
        layer.displaySyncEnabled = true
        layer.wantsExtendedDynamicRangeContent = false
        layer.preferredDynamicRange = .standard
        layer.toneMapMode = .never
        // Default mapping's space (sRGB) until the first frame's tags arrive; see ColourPipeline.swift.
        layer.colorspace = LayerColourSpace.sRGB.makeColorSpace()
        layer.backgroundColor = NSColor.black.cgColor
        layer.isOpaque = true
        layer.allowsNextDrawableTimeout = true
        metalLayer = layer
        return layer
    }

    // MARK: Geometry

    private func updateDrawableSize() {
        guard let metalLayer else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        let backing = CGSize(width: max(1, (bounds.width * scale).rounded()), height: max(1, (bounds.height * scale).rounded()))
        let size = Self.drawablePixels(fixed: fixedPixels, backing: backing)
        stateLock.withLock { _drawableSize = size }
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
    }

    /// The drawable size: the view's own pixels on the glass, so the picture is shown pixel for
    /// pixel and the compositor never resamples it (its bilinear stretch of a 2560x1440 drawable
    /// to a 3024x1701 picture measured 25% less detail). A fixed output resolution smaller than
    /// the view stays: it is a performance cap. One that does not fit becomes the view's pixels
    /// (not a scaled copy of the fixed size, whose rounding left 3022x1700 for a 3024x1700 view).
    nonisolated static func drawablePixels(fixed: CGSize?, backing: CGSize) -> CGSize {
        guard let fixed, fixed.width < backing.width, fixed.height < backing.height else { return backing }
        return fixed
    }

    package override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateDrawableSize()
    }

    package override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver); self.screenObserver = nil }
        for observer in visibilityObservers { NotificationCenter.default.removeObserver(observer); NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        visibilityObservers.removeAll()
        if let window {
            screenObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) {
                [weak self] _ in
                guard let self else { return }
                Diagnostics.shared.event("render: window screen changed to \(self.window?.screen?.localizedName ?? "none") (\(self.visibilitySummary))")
                self.updateDrawableSize()
                self.rebuildDisplayLink()
            }
            let nc = NotificationCenter.default
            let update: (Notification) -> Void = { [weak self] _ in self?.updateVisibility() }
            visibilityObservers = [
                nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main, using: update),
                nc.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main, using: update),
                nc.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main, using: update),
                nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: update),
                nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: update),
                NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                    queue: .main, using: update),
            ]
        }
        updateDrawableSize()
        rebuildDisplayLink()
        updateVisibility()
    }

    /// Main thread. Caches the window's visibility for the event log and tells the client when
    /// it becomes visible or not (an occluded window's presents are dropped by the window server).
    private func updateVisibility() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let window else { return }
        let visible = window.occlusionState.contains(.visible) && window.isVisible && !window.isMiniaturized
        let summary = "visible=\(visible ? 1 : 0) active=\(NSApp.isActive ? 1 : 0) space=\(window.isOnActiveSpace ? 1 : 0) key=\(window.isKeyWindow ? 1 : 0)"
        let changed = stateLock.withLock { () -> Bool in
            let changed = summary != _visibility
            _visibleForStats = visible
            _visibility = summary
            return changed
        }
        if changed { Diagnostics.shared.event("render: window \(summary)") }
        if visible != lastVisible {
            lastVisible = visible
            client?.presenterVisibilityChanged(self, visible: visible)
        }
    }

    // MARK: Display link

    /// Main thread. Recreates the display link for the screen the window is on now.
    func rebuildDisplayLink() {
        dispatchPrecondition(condition: .onQueue(.main))
        invalidateDisplayLink()
        guard !renderingStopped, let window, let screen = window.screen else {
            stateLock.withLock { _display = nil }
            client?.presenterScreenChanged(self, display: nil)
            return
        }
        let info = DisplayCatalog.info(for: screen)
        let hz = info?.refreshHz ?? 60
        let capability = RefreshCapability.of(screen)
        stateLock.withLock {
            _display = info
            _refreshCapability = capability
        }
        Diagnostics.shared.event("render: refresh \(screen.localizedName) \(capability.summary) -> fixed vsync pacing")
        var maxRate = Float(screen.maximumFramesPerSecond > 0 ? screen.maximumFramesPerSecond : Int(hz.rounded()))
        var effectiveHz = hz
        let multipleOf60 = (hz / 60).rounded()
        if preferSixtyHz && maxRate >= 119 && abs(multipleOf60 - hz / 60) < 0.02 {
            maxRate = 60
            effectiveHz = hz / multipleOf60
        }
        let rateRange = CAFrameRateRange(minimum: maxRate, maximum: maxRate, preferred: maxRate)
        let link = displayLink(target: self, selector: #selector(viewLinkFired(_:)))
        link.preferredFrameRateRange = rateRange
        viewLink = link
        stateLock.withLock {
            _screenRefresh = 1 / effectiveHz
            _panelRefresh = 1 / max(1, hz)
            _requestedHalfRate = effectiveHz != hz
        }
        linkToAdd.withLock { $0 = ObjectIdentifier(link) }
        renderThread.perform { [linkToAdd] in
            // A rebuild on main may have invalidated this link before this block ran; adding
            // it after that would leave a link of the old rate running.
            linkToAdd.withLock { id in
                if id == ObjectIdentifier(link) { link.add(to: .current, forMode: .default) }
            }
        }
        client?.presenterScreenChanged(self, display: info)
    }

    /// Main thread, so the link releases its target (this view) on main.
    private func invalidateDisplayLink() {
        linkToAdd.withLock { $0 = nil }
        viewLink?.invalidate()
        viewLink = nil
    }

    /// Main thread. Ends rendering for good: the display link is invalidated, then the render
    /// thread runs the blocks already queued and exits, and `finished` runs on main. Call on stream
    /// teardown; the view's lifetime then no longer decides when they stop.
    func stopRendering(finished: (() -> Void)? = nil) {
        dispatchPrecondition(condition: .onQueue(.main))
        renderingStopped = true
        invalidateDisplayLink()
        renderThread.stop(finished: finished)
    }

    /// Refresh period: measured from consecutive targets of one link when stable, else the screen's mode.
    private func refresh(for target: Double, link: CADisplayLink) -> Double {
        let nominal = stateLock.withLock { _screenRefresh }
        if ObjectIdentifier(link) != measuredLink {
            measuredLink = ObjectIdentifier(link)
            lastTarget = 0
            measuredRefresh = 0
        }
        if lastTarget > 0 {
            let interval = target - lastTarget
            if interval > nominal * 0.5 && interval < nominal * 1.5 {
                measuredRefresh = measuredRefresh == 0 ? interval : measuredRefresh + (interval - measuredRefresh) * 0.05
            }
        }
        lastTarget = target
        if measuredRefresh > 0 && abs(measuredRefresh - nominal) < nominal * 0.05 { return measuredRefresh }
        return nominal
    }

    @objc private func viewLinkFired(_ link: CADisplayLink) {
        autoreleasepool {
            let target = link.targetTimestamp
            var period = refresh(for: target, link: link)
            // Base display duration may still be 1/120 when callbacks were requested at 60.
            if stateLock.withLock({ _requestedHalfRate }) {
                let callbackInterval = target - link.timestamp
                if callbackInterval > 0.002 && callbackInterval < 0.05 && callbackInterval <= 1.1 * period {
                    period = callbackInterval
                }
            } else if link.duration > 0.002 && link.duration < 0.05 {
                period = link.duration
            }
            client?.presenter(self, tick: DisplayTick(targetTime: target, refresh: period))
        }
    }

    /// The time handed to `present(_:atTime:)` for a frame meant for the vsync at `target`.
    /// The window server shows a drawable at the first vsync at or after this time, so it must
    /// fall inside the vsync interval just before `target` with margin on both sides. A fixed
    /// fraction of the *panel* period does that whatever the callback rate is: half a 60 Hz
    /// callback period on a 120 Hz panel lands exactly on the previous vsync, which showed ~15%
    /// of frames one refresh early (interval p95 25 ms on a 30->60 stream).
    nonisolated static func presentTime(target: Double, panelRefresh: Double) -> Double {
        target - min(0.002, max(0.0005, panelRefresh * 0.2))
    }

    // MARK: Rendering (render thread)

    private func updateColour(_ tags: ColourTags, mode: ColourMode) {
        if let source = colourSource, source.tags == tags, source.mode == mode { return }
        colourSource = (tags, mode)
        let mapping = ColourMapping.decide(tags, mode: mode)
        presentEncoder?.colour = mapping
        Diagnostics.shared.event("colour: \(tags.summary) mode=\(mode.rawValue) -> \(mapping.summary)")
        let wanted = mapping.layer
        guard wanted != requestedLayerSpace else { return }
        requestedLayerSpace = wanted
        requestedLayerRevision += 1
        let revision = requestedLayerRevision
        DispatchQueue.main.async { [weak self] in
            guard let self, let layer = self.metalLayer else { return }
            layer.colorspace = wanted.makeColorSpace()
            self.stateLock.withLock { self._appliedLayerRevision = revision }
        }
    }

    /// Render thread. Draws `frame` aspect-fit into the layer's next drawable and presents it, in
    /// one command buffer. Returns the host time it was committed, nil when nothing was.
    /// `onPresented` gets that commit time and the actual on-glass time (0 when the drawable was dropped).
    @discardableResult
    func render(
        _ frame: CVPixelBuffer, upscaled: CVPixelBuffer? = nil, tags: ColourTags, targetTime: Double,
        onPresented: ((_ committed: Double, _ presented: Double) -> Void)? = nil
    ) -> Double? {
        guard let ctx = context, let presentEncoder, let metalLayer else { return nil }
        let (mode, appliedRevision) = stateLock.withLock { (_colourMode, _appliedLayerRevision) }
        updateColour(tags, mode: mode)
        // No present until the main thread has given the layer the new colour space.
        guard appliedRevision == requestedLayerRevision else { return nil }
        let format = PresentEncoder.outputFormat
        let asked = CACurrentMediaTime()
        let next = metalLayer.nextDrawable()
        let waited = CACurrentMediaTime() - asked
        if waited > 0.1, asked - lastSlowDrawableLog >= 1 {
            // The window server is not giving drawables back.
            lastSlowDrawableLog = asked
            Diagnostics.shared.event(
                String(
                    format: "render: nextDrawable blocked %.0f ms (%@)%@", waited * 1000, visibilitySummary,
                    next == nil ? ", none" : ""))
        }
        guard let drawable = next, drawable.texture.pixelFormat == format, let cb = ctx.queue.makeCommandBuffer() else { return nil }
        let size = CGSize(width: drawable.texture.width, height: drawable.texture.height)
        let enhanced = upscaler == .appleML && Self.fitsAbove720p(size) ? upscaled : nil
        let input = enhanced ?? frame
        cb.label = "framelift.present"
        presentEncoder.sharpness = sharpness
        presentEncoder.upscaler = upscaler
        guard
            let (encodedMethod, keep) = presentEncoder.encode(
                input, into: drawable.texture, commandBuffer: cb,
                hud: hudVisible ? hud?.texture : nil)
        else { return nil }
        lastDimensions = (CVPixelBufferGetWidth(frame), CVPixelBufferGetHeight(frame), drawable.texture.width, drawable.texture.height)
        let method = enhanced == nil ? encodedMethod : UpscaleMethod.appleML
        if method != lastUpscaleMethod {
            lastUpscaleMethod = method
            if upscaler != .appleML || asked - lastUpscaleLog >= 1 {
                lastUpscaleLog = asked
                Diagnostics.shared.event(
                    "render: present \(CVPixelBufferGetWidth(frame))x\(CVPixelBufferGetHeight(frame)) -> \(drawable.texture.width)x\(drawable.texture.height) via \(method.rawValue)"
                )
            }
        }
        let committed = CACurrentMediaTime()
        if let onPresented {
            drawable.addPresentedHandler { d in onPresented(committed, d.presentedTime) }
        }
        cb.present(drawable, atTime: Self.presentTime(target: targetTime, panelRefresh: stateLock.withLock { _panelRefresh }))
        cb.addCompletedHandler { cb in
            GPUTiming.shared.addPresent(gpuMs: (cb.gpuEndTime - cb.gpuStartTime) * 1000)
            withExtendedLifetime((keep, input)) {}
        }
        cb.commit()
        return committed
    }
}
