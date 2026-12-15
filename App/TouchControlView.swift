import UIKit

// The controls' colours: the dark glass of the menu button over the game, lit blue under a finger.
enum TouchLook {
    static let plate = UIColor(red: 0x0b / 255, green: 0x0f / 255, blue: 0x18 / 255, alpha: 0.55)
    static let stroke = UIColor(red: 0xb4 / 255, green: 0xd6 / 255, blue: 1, alpha: 0.26)
    static let lit = UIColor(red: 0x2f / 255, green: 0x8c / 255, blue: 0xf0 / 255, alpha: 0.6)
    static let litStroke = UIColor(red: 0x79 / 255, green: 0xc1 / 255, blue: 1, alpha: 0.8)
    static let glyph = UIColor(red: 0xd9 / 255, green: 0xe0 / 255, blue: 0xe9 / 255, alpha: 1)
    static let knob = UIColor(red: 0xd9 / 255, green: 0xe0 / 255, blue: 0xe9 / 255, alpha: 0.3)
    static let area = UIColor(red: 0xb4 / 255, green: 0xd6 / 255, blue: 1, alpha: 0.5)

    // The face buttons' letters in the colours an Xbox controller gives them, lightened for the dark glass.
    static func letter(_ input: GamepadInput) -> UIColor {
        switch input {
        case .a: return UIColor(red: 0x6b / 255, green: 0xd6 / 255, blue: 0x78 / 255, alpha: 1)
        case .b: return UIColor(red: 1, green: 0x6f / 255, blue: 0x6f / 255, alpha: 1)
        case .x: return UIColor(red: 0x5f / 255, green: 0xab / 255, blue: 1, alpha: 1)
        case .y: return UIColor(red: 1, green: 0xd2 / 255, blue: 0x55 / 255, alpha: 1)
        default: return glyph
        }
    }
}

// One control as it is drawn, in play and in the editor. It never takes touches itself: the view over the game finds
// the control under each finger and tells it what to show.
final class TouchControlView: UIView {
    private(set) var control: TouchControl
    private let plate = CAShapeLayer()
    private let fill = CAShapeLayer()
    private let fillMask = CAShapeLayer()
    private let base = CAShapeLayer()
    private let knob = CAShapeLayer()
    private let arrows = CAShapeLayer()
    private let area = CAShapeLayer()
    private var armLayers: [CAShapeLayer] = []
    private let label = UILabel()
    private let symbol = UIImageView()
    private var pressed = false
    private var pull = 0.0
    private var lit = Arms()
    // A stick: its middle for the finger on it, nil while none is; the knob's offset from there.
    private var stickOrigin: CGPoint?
    private var knobOffset = CGPoint.zero
    // Where a floating stick rests over the game, clear of the other controls; its area's middle when nil.
    var restingOrigin: CGPoint? {
        didSet { if restingOrigin != oldValue { setNeedsLayout() } }
    }
    // In the editor a floating stick's area is drawn.
    // The screen's scale, for a floating stick's size; the rest follows the view's own size.
    var scale = 1.0 {
        didSet { if scale != oldValue { setNeedsLayout() } }
    }
    var editing = false {
        didSet { setNeedsLayout() }
    }

    init(control: TouchControl) {
        self.control = control
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isOpaque = false
        for shape in [area, plate, fill, base, knob, arrows] { layer.addSublayer(shape) }
        fill.mask = fillMask
        area.fillColor = UIColor.clear.cgColor
        area.strokeColor = TouchLook.area.cgColor
        area.lineWidth = 1.5
        area.lineDashPattern = [6, 5]
        arrows.fillColor = TouchLook.glyph.withAlphaComponent(0.85).cgColor
        for _ in 0..<4 {
            let arm = CAShapeLayer()
            arm.fillColor = TouchLook.lit.cgColor
            arm.opacity = 0
            layer.insertSublayer(arm, below: arrows)
            armLayers.append(arm)
        }
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.45
        label.baselineAdjustment = .alignCenters
        symbol.contentMode = .center
        addSubview(label)
        addSubview(symbol)
        apply(control)
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ control: TouchControl) {
        self.control = control
        alpha = CGFloat(control.opacity)
        let glyph = glyphFor(control)
        // A symbol this iOS doesn't have leaves the control its words.
        let image = glyph.symbol.flatMap { UIImage(systemName: $0) }
        symbol.image = image
        symbol.tintColor = TouchLook.glyph
        symbol.isHidden = image == nil
        label.text = image == nil ? glyph.text : nil
        label.textColor = glyph.color
        label.isHidden = label.text == nil
        setNeedsLayout()
    }

    // What the control shows on itself: a stick's label goes on its knob.
    private func glyphFor(_ control: TouchControl) -> (text: String?, color: UIColor, symbol: String?) {
        switch control.kind {
        case .dpad:
            return (nil, TouchLook.glyph, nil)
        case .stick:
            return (control.label, TouchLook.glyph.withAlphaComponent(0.7), nil)
        case .button, .trigger:
            if control.outputs == [.pad(.guide)] { return (GamepadInput.guide.label, TouchLook.glyph, "xbox.logo") }
            if control.outputs == [.keyboard] { return (TouchOutput.keyboard.label, TouchLook.glyph, "keyboard") }
            if control.outputs.count == 1, case .pad(let input) = control.outputs[0] {
                return (input.label, TouchLook.letter(input), nil)
            }
            return (outputsLabel(control.outputs), TouchLook.glyph, nil)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bounds = self.bounds
        let short = min(bounds.width, bounds.height)
        let floating = control.hasArea
        area.path = floating && editing ? UIBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerRadius: 18).cgPath : nil
        switch control.kind {
        case .button:
            plate.path = UIBezierPath(roundedRect: bounds, cornerRadius: short / 2).cgPath
        case .trigger:
            plate.path = UIBezierPath(roundedRect: bounds, cornerRadius: short * 0.3).cgPath
            fillMask.path = plate.path
            fill.frame = bounds
            fillMask.frame = bounds
        case .dpad:
            plate.path = crossPath(in: bounds)
            arrows.path = arrowsPath(in: bounds)
            for (index, arm) in armLayers.enumerated() { arm.path = armPath(index, in: bounds) }
        case .stick:
            plate.path = floating ? nil : UIBezierPath(ovalIn: bounds).cgPath
        }
        let stick = control.kind == .stick
        label.font = .systemFont(ofSize: CGFloat(controlLabelSize(shortSide: Double(short), stick: stick)), weight: .bold)
        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
            pointSize: CGFloat(controlLabelSize(shortSide: Double(short), stick: false)), weight: .semibold)
        if control.kind == .stick {
            layoutStick()
        } else {
            label.frame = bounds.insetBy(dx: max(short * 0.12, 4), dy: 2)
            symbol.frame = bounds
        }
        paint()
        CATransaction.commit()
    }

    private var stickRadius: CGFloat {
        control.hasArea ? CGFloat(control.stickSize * scale) / 2 : min(bounds.width, bounds.height) / 2
    }

    // The stick's base where the finger landed, or for a floating stick at rest, in its area's middle; the knob at the
    // finger, no further than the base's edge. A swipe stick has no base: its knob is under the finger.
    private func layoutStick() {
        let radius = stickRadius
        let middle = stickOrigin ?? restingOrigin ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let based = control.hasArea && !control.swipes
        base.path = based ? UIBezierPath(ovalIn: CGRect(x: middle.x - radius, y: middle.y - radius,
                                                        width: radius * 2, height: radius * 2)).cgPath : nil
        var offset = knobOffset
        let distance = (offset.x * offset.x + offset.y * offset.y).squareRoot()
        if distance > radius {
            offset = CGPoint(x: offset.x / distance * radius, y: offset.y / distance * radius)
        }
        let knobRadius = radius * 0.44
        let center = CGPoint(x: middle.x + offset.x, y: middle.y + offset.y)
        knob.path = UIBezierPath(ovalIn: CGRect(x: center.x - knobRadius, y: center.y - knobRadius,
                                                width: knobRadius * 2, height: knobRadius * 2)).cgPath
        label.frame = CGRect(x: center.x - knobRadius, y: center.y - knobRadius, width: knobRadius * 2,
                             height: knobRadius * 2).insetBy(dx: 3, dy: 3)
        symbol.frame = .zero
    }

    // Colours for the state shown.
    private func paint() {
        let floating = control.hasArea
        let held = control.kind == .stick ? stickOrigin != nil : pressed
        let plateLit = control.kind == .button || (control.kind == .stick && pressed)
        for shape in [plate, base] {
            shape.fillColor = (plateLit && held ? TouchLook.lit : TouchLook.plate).cgColor
            shape.strokeColor = (held ? TouchLook.litStroke : TouchLook.stroke).cgColor
            shape.lineWidth = 1
        }
        // At rest over the game a floating stick shows faintly, and a swipe stick not at all.
        let resting = floating && !held && !editing
        base.opacity = resting ? 0.55 : 1
        knob.fillColor = (held ? TouchLook.lit.withAlphaComponent(0.85) : TouchLook.knob).cgColor
        knob.strokeColor = (held ? TouchLook.litStroke : TouchLook.stroke).cgColor
        knob.lineWidth = 1
        knob.opacity = resting ? (control.swipes ? 0 : 0.55) : 1
        if control.kind == .stick { label.alpha = resting && control.swipes ? 0 : 1 }
        fill.backgroundColor = TouchLook.lit.cgColor
        let depth = bounds.height * CGFloat(pull)
        fill.frame = CGRect(x: 0, y: 0, width: bounds.width, height: control.kind == .trigger ? depth : 0)
        for (arm, on) in zip(armLayers, lit.list) { arm.opacity = on ? 1 : 0 }
    }

    // A button sinks a little as it is pressed; with Reduce Motion it only lights.
    func show(pressed: Bool) {
        guard pressed != self.pressed else { return }
        self.pressed = pressed
        let calm = UIAccessibility.isReduceMotionEnabled
        CATransaction.begin()
        CATransaction.setAnimationDuration(pressed ? 0.05 : 0.14)
        paint()
        CATransaction.commit()
        guard control.kind == .button || control.kind == .trigger, !calm else { return }
        UIView.animate(withDuration: pressed ? 0.06 : 0.16, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
            self.transform = pressed ? CGAffineTransform(scaleX: 0.92, y: 0.92) : .identity
        }
    }

    func show(pull: Double) {
        guard pull != self.pull else { return }
        self.pull = pull
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        paint()
        CATransaction.commit()
    }

    func show(arms: Arms) {
        guard arms != lit else { return }
        lit = arms
        CATransaction.begin()
        CATransaction.setAnimationDuration(arms.isEmpty ? 0.14 : 0.04)
        paint()
        CATransaction.commit()
    }

    // A stick: its middle for the finger and the knob's offset from it, or nil once the finger is gone; `clicked` while
    // a double tap holds its click.
    func showStick(origin: CGPoint?, offset: CGPoint, clicked: Bool) {
        guard origin != stickOrigin || offset != knobOffset || clicked != pressed else { return }
        stickOrigin = origin
        knobOffset = offset
        pressed = clicked
        CATransaction.begin()
        CATransaction.setDisableActions(origin != nil || UIAccessibility.isReduceMotionEnabled)
        CATransaction.setAnimationDuration(0.16)
        layoutStick()
        paint()
        CATransaction.commit()
    }

    func reset() {
        show(pressed: false)
        show(pull: 0)
        show(arms: Arms())
        showStick(origin: nil, offset: .zero, clicked: false)
    }

    // A plus with rounded ends: each arm a third of the d-pad's width.
    private func crossPath(in rect: CGRect) -> CGPath {
        let half = min(rect.width, rect.height) / 2, arm = half * 0.36
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let points = [(-arm, -half), (arm, -half), (arm, -arm), (half, -arm), (half, arm), (arm, arm), (arm, half),
                      (-arm, half), (-arm, arm), (-half, arm), (-half, -arm), (-arm, -arm)]
            .map { CGPoint(x: c.x + $0.0, y: c.y + $0.1) }
        let path = CGMutablePath()
        let radius = arm * 0.45
        let last = points[points.count - 1], first = points[0]
        path.move(to: CGPoint(x: (last.x + first.x) / 2, y: (last.y + first.y) / 2))
        for index in points.indices {
            let corner = points[index], next = points[(index + 1) % points.count]
            // The inner corners stay sharp.
            let inner = abs(corner.x - c.x) < half * 0.99 && abs(corner.y - c.y) < half * 0.99
            path.addArc(tangent1End: corner, tangent2End: next, radius: inner ? 0.01 : radius)
        }
        path.closeSubpath()
        return path
    }

    // Up, down, left, right: the part of the cross past its middle square.
    private func armPath(_ index: Int, in rect: CGRect) -> CGPath {
        let half = min(rect.width, rect.height) / 2, arm = half * 0.36
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let box: CGRect
        switch index {
        case 0: box = CGRect(x: c.x - arm, y: c.y - half, width: arm * 2, height: half - arm)
        case 1: box = CGRect(x: c.x - arm, y: c.y + arm, width: arm * 2, height: half - arm)
        case 2: box = CGRect(x: c.x - half, y: c.y - arm, width: half - arm, height: arm * 2)
        default: box = CGRect(x: c.x + arm, y: c.y - arm, width: half - arm, height: arm * 2)
        }
        return UIBezierPath(roundedRect: box.insetBy(dx: 2, dy: 2), cornerRadius: arm * 0.4).cgPath
    }

    private func arrowsPath(in rect: CGRect) -> CGPath {
        let half = min(rect.width, rect.height) / 2, size = half * 0.16
        let c = CGPoint(x: rect.midX, y: rect.midY), reach = half * 0.68
        let path = CGMutablePath()
        for (dx, dy) in [(0.0, -1.0), (0.0, 1.0), (-1.0, 0.0), (1.0, 0.0)] {
            let tip = CGPoint(x: c.x + CGFloat(dx) * (reach + size), y: c.y + CGFloat(dy) * (reach + size))
            let back = CGPoint(x: c.x + CGFloat(dx) * (reach - size * 0.6), y: c.y + CGFloat(dy) * (reach - size * 0.6))
            let side = CGPoint(x: CGFloat(-dy) * size, y: CGFloat(dx) * size)
            path.move(to: tip)
            path.addLine(to: CGPoint(x: back.x + side.x, y: back.y + side.y))
            path.addLine(to: CGPoint(x: back.x - side.x, y: back.y - side.y))
            path.closeSubpath()
        }
        return path
    }
}
