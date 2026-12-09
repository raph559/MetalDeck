import Foundation

// A number the layout editor sets, typed or dragged to any value in its range. Points are whole points; shares are
// shown and typed as whole percents.
enum TouchValue: CaseIterable {
    case width, height, size, stickSize, opacity, deadZone, travel, speed

    var title: String {
        switch self {
        case .width: return "Width"
        case .height: return "Height"
        case .size: return "Size"
        case .stickSize: return "Stick size"
        case .opacity: return "Opacity"
        case .deadZone: return "Dead zone"
        case .travel: return "Trigger travel"
        case .speed: return "Mouse speed"
        }
    }

    var percent: Bool {
        switch self {
        case .opacity, .deadZone, .speed: return true
        case .width, .height, .size, .stickSize, .travel: return false
        }
    }

    var unit: String { percent ? "%" : "pt" }

    var range: ClosedRange<Double> {
        switch self {
        case .width, .height: return 24...400
        case .size, .stickSize: return 48...400
        case .opacity: return 0.05...1
        case .deadZone: return 0...0.9
        case .travel: return 0...400
        case .speed: return 0.05...5
        }
    }

    func clamped(_ value: Double) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    // The number shown for a value: points as they are, shares in percent, whole.
    func number(_ value: Double) -> Int {
        Int((clamped(value) * (percent ? 100 : 1)).rounded())
    }

    func text(_ value: Double) -> String {
        percent ? "\(number(value))%" : "\(number(value)) pt"
    }

    // What the field keeps of what is typed: up to four digits.
    func fieldText(_ typed: String) -> String {
        String(typed.filter { ("0"..."9").contains($0) }.prefix(4))
    }

    // The value a typed number sets, held to the range; nothing typed sets nothing.
    func parse(_ typed: String) -> Double? {
        guard let number = Int(fieldText(typed)) else { return nil }
        return clamped(Double(number) / (percent ? 100 : 1))
    }

    // A finger dragged sideways along the field: a point a point, or a percent every two points.
    func dragged(from value: Double, by points: Double) -> Double {
        let next = value + points * (percent ? 0.005 : 1)
        return clamped(percent ? (next * 100).rounded() / 100 : next.rounded())
    }

    func value(of control: TouchControl) -> Double {
        switch self {
        case .width: return control.width
        case .height: return control.height
        case .size: return control.width
        case .stickSize: return control.stickSize
        case .opacity: return control.opacity
        case .deadZone: return control.deadZone
        case .travel: return control.travel
        case .speed: return control.speed
        }
    }

    // The control with the value set; a round control's size sets both its sides.
    func setting(_ value: Double, on control: TouchControl) -> TouchControl {
        var changed = control
        let value = clamped(value)
        switch self {
        case .width: changed.width = value
        case .height: changed.height = value
        case .size:
            changed.width = value
            changed.height = value
        case .stickSize: changed.stickSize = value
        case .opacity: changed.opacity = value
        case .deadZone: changed.deadZone = value
        case .travel: changed.travel = value
        case .speed: changed.speed = value
        }
        return changed
    }
}

// The values a control's editor shows, in order.
func touchValues(for control: TouchControl) -> [TouchValue] {
    switch control.kind {
    case .button: return [.width, .height, .opacity]
    case .trigger: return [.width, .height, .travel, .opacity]
    case .dpad: return [.size, .opacity]
    case .stick:
        let size: [TouchValue] = control.floating ? [.width, .height, .stickSize] : [.size]
        return size + [.deadZone] + (control.target == .mouse ? [.speed] : []) + [.opacity]
    }
}

// Whether the control is drawn round: a fixed stick and a d-pad are, at their width.
func isRound(_ control: TouchControl) -> Bool {
    control.kind == .dpad || (control.kind == .stick && !control.floating)
}

// A centre that keeps a control of `size` wholly on the screen.
func keptOnScreen(_ center: CGPoint, size: CGSize, bounds: CGRect) -> CGPoint {
    let halfWidth = min(Double(size.width), Double(bounds.width)) / 2
    let halfHeight = min(Double(size.height), Double(bounds.height)) / 2
    return CGPoint(x: min(max(Double(center.x), Double(bounds.minX) + halfWidth), Double(bounds.maxX) - halfWidth),
                   y: min(max(Double(center.y), Double(bounds.minY) + halfHeight), Double(bounds.maxY) - halfHeight))
}

// A control being moved lines up with the middle of the screen and with the other controls' centres when it comes
// within a few points of them; the lines it took are drawn while it moves. Nothing else holds it back but the
// screen's edges.
struct SnapResult: Equatable {
    var center: CGPoint
    var vertical: Double?
    var horizontal: Double?
}

func snappedCenter(_ center: CGPoint, size: CGSize, bounds: CGRect, others: [CGRect],
                   threshold: Double = 6) -> SnapResult {
    func nearest(_ value: Double, _ lines: [Double]) -> Double? {
        lines.filter { abs($0 - value) <= threshold }.min { abs($0 - value) < abs($1 - value) }
    }
    let kept = keptOnScreen(center, size: size, bounds: bounds)
    let x = nearest(Double(kept.x), [Double(bounds.midX)] + others.map { Double($0.midX) })
    let y = nearest(Double(kept.y), [Double(bounds.midY)] + others.map { Double($0.midY) })
    let point = keptOnScreen(CGPoint(x: x ?? Double(kept.x), y: y ?? Double(kept.y)), size: size, bounds: bounds)
    return SnapResult(center: point, vertical: x.flatMap { abs($0 - Double(point.x)) < 0.5 ? $0 : nil },
                      horizontal: y.flatMap { abs($0 - Double(point.y)) < 0.5 ? $0 : nil })
}

// A control moved to a new centre, kept on the screen and placed from the screen's edge it is now nearest.
func movingControl(_ control: TouchControl, to center: CGPoint, bounds: CGRect) -> TouchControl {
    var moved = control
    moved.place = TouchPlacement(center: keptOnScreen(center, size: control.size, bounds: bounds), in: bounds)
    return moved
}

// A control resized from its corner: a round one keeps its shape, the others take each side as dragged.
func resizingControl(_ control: TouchControl, to size: CGSize) -> TouchControl {
    if isRound(control) {
        return TouchValue.size.setting(max(Double(size.width), Double(size.height)), on: control)
    }
    let sized = TouchValue.width.setting(Double(size.width), on: control)
    return TouchValue.height.setting(Double(size.height), on: sized)
}

// A stick turned floating keeps its place and gets an area around it for a finger to start it in; turned fixed, it is
// its stick's size again, where the area's middle was.
func settingFloating(_ floating: Bool, on control: TouchControl, bounds: CGRect) -> TouchControl {
    guard control.kind == .stick, control.floating != floating else { return control }
    let center = control.place.center(in: bounds)
    var changed = control
    changed.floating = floating
    if floating {
        changed.stickSize = control.width
        changed.width = TouchValue.width.clamped(min(max(control.width * 2.4, 220), Double(bounds.width) / 2))
        changed.height = TouchValue.height.clamped(min(max(control.height * 2, 200), Double(bounds.height)))
    } else {
        changed.width = TouchValue.size.clamped(control.stickSize)
        changed.height = changed.width
    }
    return movingControl(changed, to: center, bounds: bounds)
}

// What a stick's target needs: keys move it with W, A, S and D until others are chosen.
func settingTarget(_ target: StickTarget, on control: TouchControl) -> TouchControl {
    var changed = control
    changed.target = target
    if target == .keys && changed.keys.count != 4 { changed.keys = [0x77, 0x73, 0x61, 0x64] }
    return changed
}

// A control added in the editor, at `center`, doing what that family of games most likely wants.
func newControl(_ kind: TouchControlKind, id: Int, family: TouchFamily, center: CGPoint, bounds: CGRect) -> TouchControl {
    let keys = family == .keyboard
    var control = TouchControl(id: id, kind: kind, place: TouchPlacement(h: .center, x: 0, v: .center, y: 0),
                               width: 56, height: 56)
    switch kind {
    case .button:
        control.outputs = keys ? [.key(0x20)] : [.pad(.a)]
    case .trigger:
        control.width = 84
        control.height = 46
        control.outputs = keys ? [.mouse(.left)] : [.pad(.rt)]
    case .stick:
        control.width = 110
        control.height = 110
        control = settingTarget(keys ? .keys : .leftStick, on: control)
        control.outputs = keys ? [.key(0xffe3)] : [.pad(.ls)]
    case .dpad:
        control.width = 104
        control.height = 104
        control.arms = keys ? [[.key(0xff52)], [.key(0xff54)], [.key(0xff51)], [.key(0xff53)]]
            : [[.pad(.up)], [.pad(.down)], [.pad(.left)], [.pad(.right)]]
    }
    return movingControl(control, to: center, bounds: bounds)
}

// Where the editor's bar stands, by its middle: across the safe area's middle, at the top, the bottom, the middle or
// the thirds between, the first place no control is under; else where the least of them is.
func barCenter(size: CGSize, area: CGRect, controls: [CGRect]) -> CGPoint {
    let half = Double(size.height) / 2, x = Double(area.midX)
    let top = Double(area.minY), height = Double(area.height)
    let places = [top + 10 + half, top + height - 10 - half, top + height / 2, top + height / 3, top + height * 2 / 3]
    var best: (y: Double, covered: Double)?
    for y in places {
        let bar = CGRect(x: x - Double(size.width) / 2, y: y - half, width: Double(size.width),
                         height: Double(size.height)).insetBy(dx: -6, dy: -6)
        let covered = controls.reduce(0.0) { sum, frame in
            let common = bar.intersection(frame)
            return common.isNull ? sum : sum + Double(common.width * common.height)
        }
        if covered == 0 { return CGPoint(x: x, y: y) }
        if best.map({ covered < $0.covered }) ?? true { best = (y, covered) }
    }
    return CGPoint(x: x, y: best?.y ?? places[0])
}

// The panel of the control picked: down the side of the screen away from it, within the safe area.
func editorPanelFrame(control: CGRect, bounds: CGRect, area: CGRect, width: Double = 304) -> CGRect {
    let top = max(Double(area.minY), Double(bounds.minY) + 12)
    let bottom = min(Double(area.maxY), Double(bounds.maxY) - 12)
    let x = control.midX > bounds.midX ? max(Double(area.minX), Double(bounds.minX) + 14)
        : min(Double(area.maxX), Double(bounds.maxX) - 14) - width
    return CGRect(x: x, y: top, width: width, height: max(bottom - top, 0))
}

// The controls to add, beside the bar: under it in the top half of the screen, over it in the bottom half.
func paletteCenter(bar: CGRect, size: CGSize, bounds: CGRect) -> CGPoint {
    let shift = Double(bar.height + size.height) / 2 + 10
    return CGPoint(x: Double(bar.midX), y: Double(bar.midY) + (bar.midY < bounds.midY ? shift : -shift))
}

// What a d-pad's arms send, as a whole: the controller's d-pad, the arrow keys, W, A, S and D, or arms of the player's
// own choosing.
enum ArmsMapping: CaseIterable {
    case dpad, arrows, wasd, own

    static let presets: [ArmsMapping: [[TouchOutput]]] = [
        .dpad: [[.pad(.up)], [.pad(.down)], [.pad(.left)], [.pad(.right)]],
        .arrows: [[.key(0xff52)], [.key(0xff54)], [.key(0xff51)], [.key(0xff53)]],
        .wasd: [[.key(0x77)], [.key(0x73)], [.key(0x61)], [.key(0x64)]],
    ]

    init(_ arms: [[TouchOutput]]) {
        self = Self.presets.first { $0.value == arms }?.key ?? .own
    }

    var title: String {
        switch self {
        case .dpad: return "D-pad"
        case .arrows: return "Arrow keys"
        case .wasd: return "WASD"
        case .own: return "Own keys"
        }
    }
}
