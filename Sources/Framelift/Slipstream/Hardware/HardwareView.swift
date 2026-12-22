// SPDX-License-Identifier: AGPL-3.0-only
// Shows a hardware scene. A still scene draws nothing: SceneKit renders only when the pose, the lights or the size
// change, and never while the window is hidden, minimized or covered.
import AppKit
import Controllers
import SceneKit
import SwiftUI

/// Recentres the model from a button outside the 3D view.
@MainActor
final class HardwareViewControl: ObservableObject {
    @Published fileprivate(set) var isTurned = false
    fileprivate weak var view: HardwareSceneView?

    func reset() { view?.resetPose() }
}

struct HardwareView: View {
    let layout: HardwareStage.Layout
    var lamp = HardwareLamp.blue
    /// Follows the connected controller; nil shows a still model.
    var mirror: ControllerMirror?
    /// Marked parts of the controller.
    var callouts: Set<GamepadCallout> = []
    var allowsRotation = true
    /// Moves the model slowly by itself; never under Reduce Motion.
    var drifts = false
    /// False suspends the scene, for example while the game is on screen.
    var isActive = true
    var control: HardwareViewControl?
    @Environment(\.slipReduceMotion) private var reduceMotion
    @State private var stage: HardwareStage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let stage {
                HardwareSceneHost(stage: stage, lamp: lamp, mirror: mirror, callouts: callouts, allowsRotation: allowsRotation, drifts: drifts, isActive: isActive,
                                  reduceMotion: reduceMotion, control: control)
                    .transition(.opacity)
            } else if failed {
                SlipArtwork(path: layout == .gamepad ? "Images/pad.jpg" : "Models/Console.jpg")
            }
        }
        .task {
            guard stage == nil else { return }
            do {
                let loaded = try await HardwareStage.make(layout, from: AppResourceFolder.url)
                loaded.light(lamp)
                withAnimation(Slip.Motion.resolved(Slip.Motion.entrance, reduce: reduceMotion)) { stage = loaded }
            } catch {
                NSLog("[Slipstream] 3D model unavailable: \(error)")
                failed = true
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityHidden(true)
    }
}

private struct HardwareSceneHost: NSViewRepresentable {
    let stage: HardwareStage
    let lamp: HardwareLamp
    let mirror: ControllerMirror?
    let callouts: Set<GamepadCallout>
    let allowsRotation: Bool
    let drifts: Bool
    let isActive: Bool
    let reduceMotion: Bool
    let control: HardwareViewControl?

    func makeNSView(context: Context) -> HardwareSceneView {
        let view = HardwareSceneView(stage: stage)
        view.control = control
        control?.view = view
        return view
    }

    func updateNSView(_ view: HardwareSceneView, context: Context) {
        view.allowsRotation = allowsRotation
        view.reduceMotion = reduceMotion
        view.drifts = drifts && !reduceMotion
        view.setLamp(lamp)
        view.setDaylight(context.environment.colorScheme == .light)
        view.setCallouts(callouts)
        view.setMirror(isActive ? mirror : nil)
        view.isActive = isActive
    }

    static func dismantleNSView(_ view: HardwareSceneView, coordinator: ()) { view.tearDown() }
}

final class HardwareSceneView: SCNView {
    private let stage: HardwareStage
    fileprivate weak var control: HardwareViewControl?
    var allowsRotation = true
    var reduceMotion = false
    var drifts = false { didSet { if drifts != oldValue { driftChanged() } } }
    /// Time spent drifting (s). It stands still with the picture, so nothing jumps after a pause.
    private var driftTime = 0.0
    private var lastStep: CFTimeInterval?
    var isActive = true { didSet { if isActive != oldValue { updateLink() } } }

    private var mirror: ControllerMirror?
    private var attitude = ControllerAttitude()
    private var link: CADisplayLink?
    private var occlusion: NSObjectProtocol?
    private var turn = SIMD2<Float>.zero
    private var settle: (from: SIMD2<Float>, start: CFTimeInterval)?
    private var pose = ControllerAttitude.identity
    /// Readings come many times a second, so an old one means that input stopped: nothing may stay pressed.
    private static let staleAfter = 0.35
    /// Frames asked for since the view was made, for the tests.
    private(set) var requestedFrames = 0

    init(stage: HardwareStage) {
        self.stage = stage
        super.init(frame: .zero, options: nil)
        scene = stage.scene
        pointOfView = stage.camera
        backgroundColor = .clear
        antialiasingMode = .multisampling4X
        rendersContinuously = false
        isPlaying = false
        preferredFramesPerSecond = 60
        allowsCameraControl = false
        autoenablesDefaultLighting = false
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    func setLamp(_ lamp: HardwareLamp) {
        stage.light(lamp)
        redraw()
    }

    func setDaylight(_ on: Bool) {
        if stage.daylight.set(on) { redraw() }
    }

    func setCallouts(_ next: Set<GamepadCallout>) {
        if stage.gamepad?.mark(next) == true { redraw() }
    }

    func setMirror(_ next: ControllerMirror?) {
        guard next !== mirror else { return }
        mirror?.endObserving()
        mirror = next
        next?.beginObserving()
        attitude.reset()
        if next == nil {
            // No more frames will come to release the buttons.
            _ = stage.gamepad?.drive(GamepadDrive())
            pose = ControllerAttitude.identity
            applyPose()
        }
        updateLink()
    }

    func tearDown() {
        setMirror(nil)
        link?.invalidate()
        link = nil
        occlusion.map(NotificationCenter.default.removeObserver)
        occlusion = nil
        scene = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        occlusion.map(NotificationCenter.default.removeObserver)
        occlusion = nil
        link?.invalidate()
        link = nil
        guard let window else { return }
        occlusion = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.updateLink() } }
        updateLink()
        redraw()
    }

    // MARK: Pose

    /// Back to the design's view, and the pad's present attitude becomes neutral.
    func resetPose() {
        attitude.recenter()
        settle = reduceMotion ? nil : (turn, CACurrentMediaTime())
        if reduceMotion { turn = .zero }
        control?.isTurned = false
        applyPose()
        updateLink()
    }

    private func applyPose() {
        let user = slipRotation(V3(1, 0, 0), turn.y) * slipRotation(V3(0, 1, 0), turn.x)
        stage.turn(to: (user * driftPose * stage.restPose * pose).normalized)
        redraw()
    }

    /// A slow look around the pair, eased in over the first seconds.
    private var driftPose: simd_quatf {
        guard drifts else { return ControllerAttitude.identity }
        return slipRotation(V3(0, 1, 0), 0.11 * Float(sin(driftTime * 2 * .pi / 17)))
    }

    private func driftChanged() {
        driftTime = 0
        stage.hover(0)
        applyPose()
        updateLink()
    }

    private func redraw() {
        requestedFrames += 1
        needsDisplay = true
    }

    /// The rate next to `target` that divides the screen's refresh. SceneKit answers any other with every refresh: 144 frames for 60.
    static func frameRate(near target: Int, refresh: Int) -> Int {
        let refresh = max(refresh, target)
        return refresh / max(1, Int((Double(refresh) / Double(target)).rounded()))
    }

    /// Runs only while something can move: an observed controller or the return to the rest pose.
    private func updateLink() {
        let visible = window?.occlusionState.contains(.visible) == true && isActive
        let needed = visible && (mirror != nil || settle != nil || drifts)
        if needed, link == nil {
            let next = displayLink(target: self, selector: #selector(step))
            next.add(to: .main, forMode: .common)
            link = next
        }
        // Half the frames are enough for the slow drift.
        let rate = Self.frameRate(near: mirror == nil && settle == nil ? 30 : 60, refresh: window?.screen?.maximumFramesPerSecond ?? 60)
        if preferredFramesPerSecond != rate { preferredFramesPerSecond = rate }
        if let link, link.preferredFrameRateRange.preferred != Float(rate) {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: Float(rate), preferred: Float(rate))
        }
        link?.isPaused = !needed
        if !needed { lastStep = nil }
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        var changed = false
        if drifts {
            driftTime += min(0.1, now - (lastStep ?? now))
            stage.hover(0.0035 * Float(1 - cos(driftTime * 2 * .pi / 6.5)))
            changed = true
        }
        lastStep = now
        if let settle {
            let t = min(1, Float((now - settle.start) / 0.36)), eased = 1 - pow(1 - max(0, t), 3)
            turn = settle.from * (1 - eased)
            if t >= 1 { self.settle = nil }
            changed = true
        }
        if let mirror {
            var next = ControllerAttitude.identity
            if let reading = mirror.current, now - reading.time < Self.staleAfter {
                if stage.gamepad?.drive(GamepadDrive(reading)) == true { redraw() }
                if reduceMotion { attitude.reset() } else { next = attitude.update(gyro: reading.gyro, accel: reading.accel, now: now) }
            } else {
                attitude.reset()
                if stage.gamepad?.drive(GamepadDrive()) == true { redraw() }
            }
            if (next * pose.inverse).angle > 0.0015 {
                pose = next
                changed = true
            }
        }
        if changed { applyPose() }
        updateLink()
    }

    // MARK: Drag

    /// The pair stands on a floor, so its underside stays out of sight.
    private var tilt: ClosedRange<Float> { stage.layout == .hero ? 0...0.35 : -0.6...0.6 }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { allowsRotation ? super.hitTest(point) : nil }

    override func mouseDragged(with event: NSEvent) {
        guard allowsRotation else { return super.mouseDragged(with: event) }
        settle = nil
        turn.x += Float(event.deltaX) * 0.008
        turn.y = min(tilt.upperBound, max(tilt.lowerBound, turn.y + Float(event.deltaY) * 0.006))
        if control?.isTurned == false { control?.isTurned = true }
        applyPose()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, allowsRotation { resetPose() }
    }

    override func mouseUp(with event: NSEvent) {}

    /// Scrolling belongs to the page.
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { nextResponder?.magnify(with: event) }
    override func rotate(with event: NSEvent) { nextResponder?.rotate(with: event) }
}
