import SwiftUI
import UIKit

// The startup drawn in Core Animation layers. Every property is BootFrame sampled over the startup and committed at
// once with absolute times. While held, the settled logo stands still: the debugger stops the whole process to
// authorise Pinguin's code memory, and StikDebug answers that more reliably while the phone is idle.
struct BootLayers: UIViewRepresentable {
    let calm: Bool
    let held: Bool
    // The animation's start in media time, once its layers have gone to the render server.
    let committed: (CFTimeInterval) -> Void

    func makeUIView(context: Context) -> BootLayerView {
        BootLayerView(calm: calm, committed: committed)
    }

    func updateUIView(_ view: BootLayerView, context: Context) {
        if !held { view.play() }
    }
}

final class BootLayerView: UIView {
    private let calm: Bool
    private let committed: (CFTimeInterval) -> Void
    // In media time, once playing.
    private var start: CFTimeInterval?
    private var built = CGSize.zero

    init(calm: Bool, committed: @escaping (CFTimeInterval) -> Void) {
        self.calm = calm
        self.committed = committed
        super.init(frame: .zero)
        backgroundColor = .black
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { nil }

    // Built again for a new size, from the same start.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, bounds.size != built else { return }
        let first = built == .zero
        built = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let scene = addScene(start: start)
        CATransaction.commit()
        guard first, calm else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = 0.4
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        scene.add(fade, forKey: "fade")
    }

    // The still logo fades out over BootScreen.handover, the animation starting under it as it goes.
    func play() {
        guard !calm, start == nil else { return }
        let start = CACurrentMediaTime() + BootScreen.handover
        self.start = start
        if built != .zero {
            let still = layer.sublayers ?? []
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            addScene(start: start)
            for old in still {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1
                fade.duration = BootScreen.handover
                fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
                old.opacity = 0
                old.add(fade, forKey: "fade")
            }
            CATransaction.commit()
            DispatchQueue.main.asyncAfter(deadline: .now() + BootScreen.handover + 0.1) {
                still.forEach { $0.removeFromSuperlayer() }
            }
        }
        // Once this commit has gone out.
        DispatchQueue.main.async { [committed] in committed(start) }
    }

    @discardableResult
    private func addScene(start: CFTimeInterval?) -> CALayer {
        let scene = CALayer()
        scene.frame = bounds
        layer.insertSublayer(scene, at: 0)
        BootLayerBuilder(size: bounds.size, start: start.map { scene.convertTime($0, from: nil) }).build(in: scene)
        return scene
    }
}

struct BootLayout {
    let size: CGSize
    let width: CGFloat
    let height: CGFloat
    let unit: CGFloat
    // The ball's radius.
    let ball: CGFloat
    let fontSize: CGFloat
    // Half the screen's diagonal.
    let reach: CGFloat
    // The ball's.
    let center: CGPoint
    let nameCenter: CGPoint

    init(size: CGSize, lift: Double) {
        self.size = size
        width = min(size.height * 0.32, 170)
        unit = width / MarkGeometry.size.width
        height = MarkGeometry.size.height * unit
        ball = MarkGeometry.ball * unit
        fontSize = max(18, width * 0.19)
        reach = hypot(size.width, size.height) / 2
        let spacing = width * 0.14, nameHeight = fontSize * 1.2
        let settled = (size.height - height - spacing - nameHeight) / 2 + height / 2
        center = CGPoint(x: size.width / 2, y: size.height / 2 + (settled - size.height / 2) * CGFloat(lift))
        nameCenter = CGPoint(x: center.x, y: center.y + height / 2 + spacing + nameHeight / 2)
    }
}

private struct BootLayerBuilder {
    let size: CGSize
    // The startup's beginning in the scene's time; nil shows its rest, unanimated.
    let start: CFTimeInterval?
    private let layout: BootLayout
    private let times: [Double]
    private let frames: [BootFrame]

    private static let rate = 120.0
    // Core Animation's compositing filter for SwiftUI's plusLighter.
    private static let plusLighter = "plusL"

    init(size: CGSize, start: CFTimeInterval?) {
        self.size = size
        self.start = start
        layout = BootLayout(size: size, lift: 0)
        let grid = (0...Int((BootFrame.rest * Self.rate).rounded())).map { Double($0) / Self.rate }
        times = (grid + BootFrame.jumps.flatMap { [$0 - 1e-4, $0] }).sorted().reduce(into: []) { kept, time in
            if let last = kept.last, time - last < 1e-6 { return }
            kept.append(time)
        }
        frames = times.map(BootFrame.init(t:))
    }

    func build(in scene: CALayer) {
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        animate(scene, "position") { frame in
            let shake = frame.shake
            return NSValue(cgPoint: CGPoint(x: middle.x + shake.x, y: middle.y + shake.y))
        }
        let rig = CALayer()
        rig.position.x = middle.x
        animate(rig, "position.y") { BootLayout(size: size, lift: $0.lift).center.y }
        for layer in [behind(), mark(), ball(), above(), name()] { rig.addSublayer(layer) }
        scene.addSublayer(rig)
    }

    // Under the M, each adding its light: the ball's halo, the power line, the sparks drawn in, the shockwave's echo.
    private func behind() -> CALayer {
        let behind = CALayer()
        let ball = layout.ball, reach = layout.reach
        let halo = radial([brand(), brand(alpha: 0.3), brand(alpha: 0)], [0, 0.5, 1], radius: ball)
        halo.compositingFilter = Self.plusLighter
        animate(halo, "transform.scale") { $0.haloRadius }
        animate(halo, "opacity") { $0.haloAlpha }
        behind.addSublayer(halo)
        let copies: [(Double, (Double, Double, Double))] = [(-1, (1, 0.2, 0.3)), (1, (0.2, 0.9, 1)), (0, (1, 1, 1))]
        for (side, (red, green, blue)) in copies {
            let line = CAGradientLayer()
            line.compositingFilter = Self.plusLighter
            line.colors = [rgb(red, green, blue, 0), rgb(red, green, blue), rgb(red, green, blue, 0)]
            line.startPoint = CGPoint(x: 0, y: 0.5)
            line.endPoint = CGPoint(x: 1, y: 0.5)
            animate(line, "bounds.size.width") { Double(size.width) * 0.92 * $0.lineLength }
            animate(line, "bounds.size.height") { $0.lineThickness }
            animate(line, "position.y") { side * $0.lineSplit }
            animate(line, "opacity") { $0.lineAlpha }
            behind.addSublayer(line)
        }
        for spark in BootFrame.inward {
            behind.addSublayer(streak(spark, over: BootFrame.span(inward: spark), tinted: false) { time in
                let p = min(max((time - spark.start) / spark.life, 0), 1)
                return (BootFrame.inward(spark, at: p, reach: reach, ball: ball),
                        BootFrame(t: time).inward(spark, reach: reach, ball: ball) != nil)
            })
        }
        let echo = CAShapeLayer()
        echo.compositingFilter = Self.plusLighter
        echo.fillColor = nil
        echo.strokeColor = brand()
        let span = BootFrame.ignition...(BootFrame.ignition + 1)
        animate(echo, "path", over: span) { time in
            let echo = BootFrame(t: time).echo ?? 0
            return Self.circle(ball + reach * 0.75 * (1 - pow(1 - echo, 3)))
        }
        animate(echo, "lineWidth", over: span) { 16 * (1 - (BootFrame(t: $0).echo ?? 0)) + 1 }
        animate(echo, "opacity", over: span) { BootFrame(t: $0).echo.map { 0.25 * pow(1 - $0, 2) } ?? 0 }
        behind.addSublayer(echo)
        return behind
    }

    // The M's halves: the metal masked to their shape, red and cyan edges after the ignition, and while they come into
    // focus a blurred copy, drawn as their shadow.
    private func mark() -> CALayer {
        let width = layout.width
        let box = CGRect(x: 0, y: 0, width: layout.width, height: layout.height)
        let mark = CALayer()
        mark.bounds = box
        mark.allowsGroupOpacity = true
        animate(mark, "position.x") { $0.halvesShudder * width }
        animate(mark, "transform.scale") { $0.halvesScale }
        animate(mark, "opacity") { $0.halvesAlpha }
        let halves = MarkHalves().path(in: box).cgPath
        for (side, color) in [(CGFloat(-1), rgb(1, 0.2, 0.35, 0.8)), (CGFloat(1), rgb(0.2, 0.85, 1, 0.8))] {
            let fringe = CAShapeLayer()
            fringe.frame = box
            fringe.path = halves
            fringe.fillColor = color
            animate(fringe, "position.x") { width / 2 + side * $0.fringe * width }
            animate(fringe, "opacity") { $0.fringe * width > 0.05 ? 1 : 0 }
            mark.addSublayer(fringe)
        }
        let blurriest = BootFrame(t: 0).halvesBlur
        let blurred = CALayer()
        blurred.frame = box
        animate(blurred, "opacity") { $0.halvesBlur / blurriest }
        let shape = CALayer()
        shape.frame = box
        for left in [true, false] {
            let path = MarkHalf(left: left).path(in: box).cgPath
            let side: CGFloat = left ? -1 : 1
            let cut = CAShapeLayer()
            cut.path = path
            let blur = CALayer()
            blur.shadowPath = path
            blur.shadowColor = rgb(0.14, 0.19, 0.28)
            blur.shadowOpacity = 1
            blur.shadowOffset = .zero
            animate(blur, "shadowRadius") { $0.halvesBlur * width / $0.halvesScale }
            for half in [cut, blur] {
                half.frame = box
                animate(half, "position.x") { width / 2 + side * $0.halvesSpread * width }
            }
            shape.addSublayer(cut)
            blurred.addSublayer(blur)
        }
        mark.addSublayer(blurred)
        mark.addSublayer(metal(box, shape: shape, blurriest: blurriest))
        return mark
    }

    private func metal(_ box: CGRect, shape: CALayer, blurriest: Double) -> CALayer {
        let metal = CALayer()
        metal.frame = box
        metal.mask = shape
        animate(metal, "opacity") { 1 - $0.halvesBlur / blurriest }
        let gradient = CAGradientLayer()
        gradient.frame = box
        animate(gradient, "colors") { frame in
            [Self.metal(dark: (0.20, 0.27, 0.38), lit: (0.97, 0.97, 0.98), frame.metal),
             Self.metal(dark: (0.08, 0.10, 0.15), lit: (0.78, 0.80, 0.84), frame.metal)]
        }
        let core = radial([brand(), brand(), brand(alpha: 0)], [0, 1.1 / 3.4, 1], radius: layout.ball * 3.4)
        core.position = CGPoint(x: box.midX, y: box.midY)
        animate(core, "opacity") { $0.coreLight }
        let flash = CALayer()
        flash.frame = box
        flash.backgroundColor = rgb(0.86, 0.94, 1)
        animate(flash, "opacity") { $0.flash }
        let sweep = CAGradientLayer()
        sweep.frame = box
        sweep.colors = [rgb(1, 1, 1, 0), rgb(1, 1, 1, 0.95), rgb(1, 1, 1, 0)]
        animate(sweep, "startPoint") { NSValue(cgPoint: CGPoint(x: $0.sweepAt - 0.2, y: 0.3)) }
        animate(sweep, "endPoint") { NSValue(cgPoint: CGPoint(x: $0.sweepAt + 0.2, y: 0.7)) }
        animate(sweep, "opacity") { $0.sweep == nil ? 0 : 1 }
        for layer in [gradient, core, flash, sweep] { metal.addSublayer(layer) }
        return metal
    }

    private func ball() -> CALayer {
        let radius = layout.ball
        let ball = radial([brand(), brand()], [0, 1], radius: radius)
        ball.cornerRadius = radius
        ball.masksToBounds = true
        animate(ball, "colors") { [brand(heat: $0.heat), brand()] }
        animate(ball, "transform.scale") { max($0.ballScale, 0.5 / radius) }
        animate(ball, "opacity") { $0.ballAlpha }
        return ball
    }

    // Over everything, adding light as one: the bloom, the burning core, the shockwave, the burst, the glint.
    private func above() -> CALayer {
        let ball = layout.ball, reach = layout.reach
        let above = CALayer()
        above.compositingFilter = Self.plusLighter
        above.bounds = CGRect(x: -reach * 1.2, y: -reach * 1.2, width: reach * 2.4, height: reach * 2.4)
        let bloom = radial([rgb(1, 1, 1), brand(alpha: 0.45), brand(alpha: 0)], [0, 0.22, 1], radius: reach * 0.9)
        animate(bloom, "opacity") { $0.bloom }
        let core = radial([rgb(1, 1, 1, 0.6), rgb(1, 1, 1, 0)], [0, 1], radius: ball * 1.5)
        animate(core, "transform.scale") { max($0.ballScale, 0.0001) }
        animate(core, "opacity") { $0.heat > 0.01 ? $0.heat : 0 }
        let shock = CAShapeLayer()
        shock.fillColor = nil
        let span = BootFrame.ignition...(BootFrame.ignition + 1)
        animate(shock, "path", over: span) { time in
            Self.circle(ball * 1.1 + reach * (1 - pow(1 - (BootFrame(t: time).shock ?? 0), 3)))
        }
        animate(shock, "lineWidth", over: span) { 5 * (1 - (BootFrame(t: $0).shock ?? 0)) + 0.75 }
        animate(shock, "strokeColor", over: span) { brand(heat: 1 - (BootFrame(t: $0).shock ?? 0)) }
        animate(shock, "opacity", over: span) { BootFrame(t: $0).shock.map { pow(1 - $0, 1.5) } ?? 0 }
        for layer in [bloom, core, shock] { above.addSublayer(layer) }
        for spark in BootFrame.burst {
            above.addSublayer(streak(spark, over: BootFrame.span(burst: spark), tinted: true) { time in
                let age = min(max(time - BootFrame.ignition - spark.start, 0), spark.life)
                return (BootFrame.burst(spark, at: age, reach: reach, ball: ball),
                        BootFrame(t: time).burst(spark, reach: reach, ball: ball) != nil)
            })
        }
        let spot = CALayer()
        spot.position = CGPoint(x: -layout.width / 2 + 306 * layout.unit, y: -layout.height / 2 + 8 * layout.unit)
        let longest = layout.width * 0.16
        let glow = radial([rgb(1, 1, 1, 0.7), rgb(1, 1, 1, 0)], [0, 1], radius: longest * 0.45)
        let star = CAShapeLayer()
        star.path = Self.star(longest)
        star.fillColor = rgb(1, 1, 1)
        for layer in [glow, star] {
            animate(layer, "transform.scale") { max($0.glint, 0.0001) }
            animate(layer, "opacity") { $0.glint }
            spot.addSublayer(layer)
        }
        above.addSublayer(spot)
        return above
    }

    // Each glyph its own layer, as the tracking narrows, under a mask that reveals the name from the left.
    private func name() -> CALayer {
        let fontSize = layout.fontSize
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "MetalDeck", attributes: [.font: font]))
        let natural = CTLineGetTypographicBounds(line, nil, nil, nil)
        var glyphs: [(path: CGPath?, x: CGFloat)] = []
        var flip = CGAffineTransform(scaleX: 1, y: -1)
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            var ids = [CGGlyph](repeating: 0, count: count)
            var origins = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &ids)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &origins)
            let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            for index in 0..<count {
                glyphs.append((CTFontCreatePathForGlyph(runFont, ids[index], &flip), origins[index].x))
            }
        }
        // SwiftUI's tracking adds its space after every glyph, the last one too.
        let tracking = { (frame: BootFrame) -> Double in Double(fontSize) * frame.nameTracking }
        let width = { (frame: BootFrame) -> Double in natural + Double(glyphs.count) * tracking(frame) }
        let name = CALayer()
        let widest = width(BootFrame(t: 0))
        name.bounds = CGRect(x: -widest / 2, y: -font.lineHeight / 2, width: widest, height: font.lineHeight)
        name.position = CGPoint(x: 0, y: layout.nameCenter.y - layout.center.y)
        animate(name, "opacity") { $0.nameAlpha }
        for (index, glyph) in glyphs.enumerated() {
            let layer = CAShapeLayer()
            layer.path = glyph.path
            layer.fillColor = rgb(1, 1, 1)
            layer.position.y = font.ascender - font.lineHeight / 2
            animate(layer, "position.x") { -width($0) / 2 + Double(glyph.x) + Double(index) * tracking($0) }
            name.addSublayer(layer)
        }
        let reveal = CAGradientLayer()
        reveal.colors = [rgb(0, 0, 0), rgb(0, 0, 0, 0)]
        reveal.startPoint = CGPoint(x: 0, y: 0.5)
        reveal.endPoint = CGPoint(x: 1, y: 0.5)
        reveal.bounds.size.height = font.lineHeight
        animate(reveal, "bounds.size.width") { width($0) }
        animate(reveal, "locations") { [min(max($0.nameReveal - 0.2, 0), 1), min(max($0.nameReveal, 0), 1)] }
        name.mask = reveal
        return name
    }

    // A spark's round-capped line from `near` to `far` along its angle.
    private func streak(_ spark: BootFrame.Spark, over span: ClosedRange<Double>, tinted: Bool,
                        _ at: (Double) -> (streak: BootFrame.Streak, shown: Bool)) -> CALayer {
        let turn = CALayer()
        turn.transform = CATransform3DMakeRotation(spark.angle, 0, 0, 1)
        let line = CALayer()
        line.bounds.size.height = spark.width
        line.cornerRadius = spark.width / 2
        if !tinted { line.compositingFilter = Self.plusLighter }
        animate(line, "position.x", over: span) { (at($0).streak.near + at($0).streak.far) / 2 }
        animate(line, "bounds.size.width", over: span) { at($0).streak.far - at($0).streak.near + spark.width }
        animate(line, "opacity", over: span) { at($0).shown ? at($0).streak.alpha : 0 }
        if tinted {
            animate(line, "backgroundColor", over: span) { brand(heat: at($0).streak.white) }
        } else {
            line.backgroundColor = brand(heat: at(span.lowerBound).streak.white)
        }
        turn.addSublayer(line)
        return turn
    }

    // Each property ends at its resting value, all a calm startup shows.
    private func animate(_ layer: CALayer, _ keyPath: String, _ value: (BootFrame) -> Any) {
        set(layer, keyPath, times, frames.map(value))
    }

    // Only over a span, with a step either side of it.
    private func animate(_ layer: CALayer, _ keyPath: String, over span: ClosedRange<Double>,
                         _ value: (Double) -> Any) {
        let step = 1 / Self.rate
        let count = max(Int(((span.upperBound - span.lowerBound) * Self.rate).rounded(.up)), 1)
        let times = [span.lowerBound - step]
            + (0...count).map { span.lowerBound + (span.upperBound - span.lowerBound) * Double($0) / Double(count) }
            + [span.upperBound + step]
        set(layer, keyPath, times, times.map(value))
    }

    private func set(_ layer: CALayer, _ keyPath: String, _ times: [Double], _ values: [Any]) {
        layer.setValue(values.last, forKeyPath: keyPath)
        guard let start, let first = times.first, let last = times.last, last > first else { return }
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.keyTimes = times.map { NSNumber(value: ($0 - first) / (last - first)) }
        animation.beginTime = start + first
        animation.duration = last - first
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: keyPath)
    }

    private func radial(_ colors: [CGColor], _ locations: [Double], radius: CGFloat) -> CAGradientLayer {
        let layer = CAGradientLayer()
        layer.type = .radial
        layer.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        layer.startPoint = CGPoint(x: 0.5, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 1)
        layer.colors = colors
        layer.locations = locations.map { NSNumber(value: $0) }
        return layer
    }

    private func brand(heat: Double = 0, alpha: Double = 1) -> CGColor {
        UIColor(Brand.ball(heat: heat)).withAlphaComponent(alpha).cgColor
    }

    private func rgb(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    private static func metal(dark: (Double, Double, Double), lit: (Double, Double, Double), _ x: Double) -> CGColor {
        CGColor(srgbRed: dark.0 + (lit.0 - dark.0) * x, green: dark.1 + (lit.1 - dark.1) * x,
                blue: dark.2 + (lit.2 - dark.2) * x, alpha: 1)
    }

    private static func circle(_ radius: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2), transform: nil)
    }

    // A four-pointed sparkle, its upright arms shorter.
    private static func star(_ length: CGFloat) -> CGPath {
        let thin = length * 0.07, upright = length * 0.7
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: -length, y: 0), CGPoint(x: 0, y: -thin), CGPoint(x: length, y: 0),
                                CGPoint(x: 0, y: thin)])
        path.closeSubpath()
        path.addLines(between: [CGPoint(x: 0, y: -upright), CGPoint(x: thin, y: 0), CGPoint(x: 0, y: upright),
                                CGPoint(x: -thin, y: 0)])
        path.closeSubpath()
        return path
    }
}
