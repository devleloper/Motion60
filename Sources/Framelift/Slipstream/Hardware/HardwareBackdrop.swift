// SPDX-License-Identifier: AGPL-3.0-only
// The light behind and under the models, drawn in code. Points are fractions of the picture, traced from the design.
import QuartzCore
import SwiftUI

/// The sapphire glow, light trails and floor reflections behind the models. Every edge ends in the page's colour.
struct HardwareBackdrop: View {
    enum Kind { case trails, glow }
    var kind = Kind.trails
    /// 0…1; dimmer when the console or the controller is away.
    var strength = 1.0
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            var canvas = BackdropCanvas(context: context, size: size)
            switch (kind, scheme) {
            case (.trails, .light): canvas.drawDaylightTrails()
            case (.glow, .light): canvas.drawDaylightGlow()
            case (.trails, _): canvas.drawTrails()
            case (.glow, _): canvas.drawGlow()
            }
        }
        .opacity(strength * (contrast == .increased ? 0.5 : 1))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// One light trail: a curve that is brightest at `peak` (a fraction of its width) and gone at both ends.
private struct LightTrail {
    let start: CGPoint, control1: CGPoint, control2: CGPoint, end: CGPoint
    /// The core in points at the design's 592 pt width; the glow around it follows.
    let width: Double
    let alpha: Double
    let peak: Double
    /// How much light is left at the right end, which for the left bundle is hidden by the console.
    var tail = 0.0

    init(_ points: [(Double, Double)], width: Double, alpha: Double, peak: Double, tail: Double = 0) {
        let p = points.map { CGPoint(x: $0.0, y: $0.1) }
        (start, control1, control2, end) = (p[0], p[1], p[2], p[3])
        (self.width, self.alpha, self.peak, self.tail) = (width, alpha, peak, tail)
    }

    static let all = [
        LightTrail([(0.01, 0.425), (0.13, 0.437), (0.20, 0.545), (0.34, 0.592)], width: 1.9, alpha: 0.95, peak: 0.92, tail: 0.9),
        LightTrail([(0.04, 0.585), (0.13, 0.545), (0.22, 0.545), (0.34, 0.592)], width: 2.4, alpha: 0.95, peak: 0.90, tail: 0.9),
        LightTrail([(0.06, 0.380), (0.15, 0.400), (0.22, 0.510), (0.34, 0.585)], width: 0.8, alpha: 0.30, peak: 0.50, tail: 0.3),
        LightTrail([(0.05, 0.480), (0.16, 0.500), (0.24, 0.555), (0.34, 0.590)], width: 0.8, alpha: 0.28, peak: 0.80, tail: 0.3),
        LightTrail([(0.16, 0.600), (0.22, 0.600), (0.28, 0.612), (0.34, 0.628)], width: 0.9, alpha: 0.30, peak: 0.85, tail: 0.3),
        LightTrail([(0.50, 0.562), (0.68, 0.530), (0.80, 0.390), (0.99, 0.320)], width: 1.4, alpha: 0.95, peak: 0.62),
        LightTrail([(0.52, 0.522), (0.66, 0.495), (0.76, 0.385), (0.94, 0.330)], width: 0.9, alpha: 0.34, peak: 0.70),
        LightTrail([(0.66, 0.500), (0.78, 0.430), (0.88, 0.370), (0.985, 0.280)], width: 0.8, alpha: 0.38, peak: 0.68),
        LightTrail([(0.50, 0.598), (0.68, 0.580), (0.78, 0.460), (0.98, 0.476)], width: 2.2, alpha: 0.50, peak: 0.66),
        LightTrail([(0.54, 0.575), (0.70, 0.545), (0.80, 0.475), (0.97, 0.497)], width: 0.9, alpha: 0.32, peak: 0.60),
    ]

    /// The faint companions are only haze.
    var hasCore: Bool { alpha > 0.5 }

    func path(in size: CGSize) -> Path {
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
        return Path { path in
            path.move(to: at(start))
            path.addCurve(to: at(end), control1: at(control1), control2: at(control2))
        }
    }

    func shading(_ color: Color, _ scale: Double, in size: CGSize) -> GraphicsContext.Shading {
        .linearGradient(Gradient(stops: [.init(color: color.opacity(0), location: 0), .init(color: color.opacity(alpha * scale * 0.5), location: peak * 0.4),
                                         .init(color: color.opacity(alpha * scale), location: peak), .init(color: color.opacity(alpha * scale * tail), location: 1)]),
                        startPoint: CGPoint(x: start.x * size.width, y: 0), endPoint: CGPoint(x: end.x * size.width, y: 0))
    }
}

private struct BackdropCanvas {
    var context: GraphicsContext
    let size: CGSize
    /// Strokes and blurs grow with the picture.
    private var unit: Double { size.width / 592 }

    /// A soft ellipse. It has to end inside the picture, or the picture's edge would show.
    private func ellipse(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ color: Color, _ alpha: Double) {
        let w = size.width, h = size.height
        var layer = context
        layer.translateBy(x: x * w, y: y * h)
        layer.scaleBy(x: 1, y: ry * h / (rx * w))
        // Close to a bell curve, so that neither the middle nor the edge shows.
        let stops = (0...10).map { step in
            let t = Double(step) / 10
            return Gradient.Stop(color: color.opacity(alpha * (exp(-4.5 * t * t) - exp(-4.5)) / (1 - exp(-4.5))), location: t)
        }
        layer.fill(Path(ellipseIn: CGRect(x: -rx * w, y: -rx * w, width: 2 * rx * w, height: 2 * rx * w)),
                   with: .radialGradient(Gradient(stops: stops), center: .zero, startRadius: 0, endRadius: rx * w))
    }

    /// On a light page the light becomes a pale sky, the trails deeper blue, and the models stand on soft shadows.
    mutating func drawDaylightTrails() {
        ellipse(0.45, 0.45, 0.45, 0.45, Color(hex: 0x5CACFF), 0.62)
        ellipse(0.54, 0.56, 0.20, 0.36, Color(hex: 0x57A6FF), 0.20)
        ellipse(0.45, 0.85, 0.36, 0.06, Color(hex: 0x3A7BEE), 0.26)
        for trail in LightTrail.all {
            let path = trail.path(in: size)
            context.drawLayer { glow in
                glow.addFilter(.blur(radius: 7 * unit))
                glow.stroke(path, with: trail.shading(Color(hex: 0x5C9BFF), 0.55, in: size), lineWidth: trail.width * 7 * unit)
            }
            context.drawLayer { glow in
                glow.addFilter(.blur(radius: 1.6 * unit))
                glow.stroke(path, with: trail.shading(Color(hex: 0x3985FF), 0.75, in: size), lineWidth: trail.width * 2.2 * unit)
            }
            if trail.hasCore { context.stroke(path, with: trail.shading(Color(hex: 0x246BFD), 0.9, in: size), lineWidth: trail.width * unit) }
        }
        ellipse(0.42, 0.852, 0.17, 0.030, Color(hex: 0x0E2A5C), 0.55)
        ellipse(0.67, 0.858, 0.16, 0.020, Color(hex: 0x0E2A5C), 0.40)
    }

    mutating func drawDaylightGlow() {
        ellipse(0.5, 0.46, 0.50, 0.46, Color(hex: 0x5CACFF), 0.62)
        ellipse(0.5, 0.80, 0.42, 0.06, Color(hex: 0x3A7BEE), 0.30)
    }

    mutating func drawTrails() {
        ellipse(0.45, 0.45, 0.45, 0.45, Color(hex: 0x0050C4), 0.84)
        ellipse(0.54, 0.56, 0.20, 0.36, Color(hex: 0x0058D0), 0.30)
        ellipse(0.31, 0.15, 0.24, 0.15, Color(hex: 0x2C5290), 0.13)
        // Light lying on the floor behind the pair.
        ellipse(0.29, 0.825, 0.26, 0.075, Color(hex: 0x1F66CC), 0.50)
        ellipse(0.67, 0.835, 0.28, 0.085, Color(hex: 0x1468D0), 0.46)

        for trail in LightTrail.all {
            let path = trail.path(in: size)
            context.drawLayer { glow in
                glow.addFilter(.blur(radius: 7 * unit))
                glow.stroke(path, with: trail.shading(Color(hex: 0x0A5CFF), 0.8, in: size), lineWidth: trail.width * 7 * unit)
            }
            context.drawLayer { glow in
                glow.addFilter(.blur(radius: 1.6 * unit))
                glow.stroke(path, with: trail.shading(Color(hex: 0x1B74FF), 1, in: size), lineWidth: trail.width * 2.4 * unit)
            }
            if trail.hasCore { context.stroke(path, with: trail.shading(Color(hex: 0x86CBFF), 1, in: size), lineWidth: trail.width * unit) }
        }

        // Contact shadows. The reflections are the models' own.
        ellipse(0.42, 0.850, 0.16, 0.030, .black, 0.95)
        ellipse(0.565, 0.857, 0.05, 0.016, .black, 0.9)
        ellipse(0.775, 0.857, 0.05, 0.016, .black, 0.9)
    }

    mutating func drawGlow() {
        ellipse(0.5, 0.50, 0.50, 0.50, Color(hex: 0x0048B8), 0.98)
        // The halo around the upper half, past both shoulders.
        ellipse(0.5, 0.26, 0.50, 0.26, Color(hex: 0x0A5CD0), 0.98)
        ellipse(0.5, 0.74, 0.32, 0.24, Color(hex: 0x1880EC), 0.62)
        ellipse(0.5, 0.80, 0.44, 0.045, Color(hex: 0x1A74E0), 0.40)
    }
}

/// The console and the controller of the Home page with their light. 592 × 392 in the design; it scales with its frame.
/// The design's picture fades as a whole when the console rests or is away, and `lamp` shows the console's real state.
struct ConsolePicture: View {
    static let size = CGSize(width: 592, height: 392)
    /// The picture's opacity for a console that isn't on.
    static let dimmed = 0.52

    var lamp = HardwareLamp.blue
    var isDimmed = false
    var allowsRotation = true
    /// False while the game has the screen.
    var isActive = true
    /// The slow motion of the Home page.
    var drifts = false
    var control: HardwareViewControl?
    @Environment(\.slipReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            HardwareBackdrop()
            if drifts, !reduceMotion { TrailGlints().allowsHitTesting(false).transition(.opacity) }
            HardwareView(layout: .hero, lamp: lamp, allowsRotation: allowsRotation, drifts: drifts, isActive: isActive, control: control)
        }
        .aspectRatio(Self.size.width / Self.size.height, contentMode: .fit)
        .compositingGroup()
        .opacity(isDimmed ? Self.dimmed : 1)
        .slipAnimation(Slip.Motion.entrance, value: isDimmed)
        .accessibilityHidden(true)
    }
}

/// Light running along the trails. Core Animation moves it, so the app itself does nothing for it.
private struct TrailGlints: NSViewRepresentable {
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> GlintView { GlintView() }
    func updateNSView(_ view: GlintView, context: Context) {
        view.color = scheme == .light ? NSColor(srgbRed: 0.10, green: 0.42, blue: 1, alpha: 1) : NSColor(srgbRed: 0.80, green: 0.93, blue: 1, alpha: 1)
    }

    final class GlintView: NSView {
        private let trails = LightTrail.all.filter(\.hasCore)
        private var glints: [CAShapeLayer] = []
        var color = NSColor.white { didSet { glints.forEach { $0.strokeColor = color.cgColor } } }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            for _ in trails {
                let glint = CAShapeLayer()
                glint.fillColor = nil
                glint.lineCap = .round
                glint.opacity = 0
                layer?.addSublayer(glint)
                glints.append(glint)
            }
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

        override func layout() {
            super.layout()
            for (trail, glint) in zip(trails, glints) {
                glint.frame = bounds
                glint.path = trail.path(in: bounds.size).cgPath
                glint.lineWidth = trail.width * bounds.width / 592
            }
        }

        /// AppKit drops a layer's animations when its view leaves the window.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            for (index, glint) in glints.enumerated() {
                func animation(_ key: String, _ values: [Double], _ times: [Double]) -> CAKeyframeAnimation {
                    let animation = CAKeyframeAnimation(keyPath: key)
                    animation.values = values
                    animation.keyTimes = times.map(NSNumber.init(value:))
                    return animation
                }
                let run = CAAnimationGroup()
                // A run takes the first part of the period; then the trail rests.
                run.animations = [animation("strokeStart", [0, 0.86, 0.86], [0, 0.55, 1]), animation("strokeEnd", [0.05, 1, 1], [0, 0.55, 1]),
                                  animation("opacity", [0, 0.85, 0, 0], [0, 0.28, 0.55, 1])]
                run.duration = 7 + Double(index) * 0.9
                run.beginTime = CACurrentMediaTime() + Double(index) * 1.3
                run.repeatCount = .infinity
                glint.add(run, forKey: "run")
            }
        }
    }
}
