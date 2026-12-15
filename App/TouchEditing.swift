import Foundation

// A number the layout editor sets, typed or dragged to any value in its range. A size is kept in the iPhone 16 Pro's
// points and shown, typed and dragged in the points of the screen of this scale, whole; a share is shown and typed as
// a whole percent.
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
        case .speed: return "Sensitivity"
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
        case .width, .height: return 24...1000
        case .size, .stickSize: return 48...400
        case .opacity: return 0.05...1
        case .deadZone: return 0...0.9
        case .travel: return 0...400
        case .speed: return TouchControl.speeds
        }
    }

    func clamped(_ value: Double) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    // The number shown for a value: on-screen points or a percent, whole.
    func number(_ value: Double, scale: Double) -> Int {
        Int((clamped(value) * (percent ? 100 : scale)).rounded())
    }

    func text(_ value: Double, scale: Double) -> String {
        percent ? "\(number(value, scale: scale))%" : "\(number(value, scale: scale)) pt"
    }

    // What the field keeps of what is typed: up to four digits.
    func fieldText(_ typed: String) -> String {
        String(typed.filter { ("0"..."9").contains($0) }.prefix(4))
    }

    // The value a typed number sets, held to the range; nothing typed sets nothing.
    // The number shown for `current` sets `current` itself: a size kept in another screen's points isn't rounded to
    // this one's by being set again as it shows.
    func parse(_ typed: String, scale: Double, keeping current: Double? = nil) -> Double? {
        guard let number = Int(fieldText(typed)) else { return nil }
        if let current, number == self.number(current, scale: scale) { return current }
        return clamped(Double(number) / (percent ? 100 : scale))
    }

    // A finger dragged sideways along the field: an on-screen point a point, or a percent every two points. Until the
    // number shown changes, the value stays as it was.
    func dragged(from value: Double, by points: Double, scale: Double) -> Double {
        let shown = percent ? (value * 100 + points / 2).rounded() : (value * scale + points).rounded()
        if Int(shown) == number(value, scale: scale) { return value }
        return clamped(shown / (percent ? 100 : scale))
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

// The sensitivity's slider is logarithmic: each part of it multiplies the value by as much, so low values get as fine a
// hand as high ones. Its position runs from 0 to 1 over the value's range, with no steps.
func sensitivity(atSlider position: Double) -> Double {
    let range = TouchValue.speed.range
    return range.lowerBound * pow(range.upperBound / range.lowerBound, min(max(position, 0), 1))
}

func sliderPosition(ofSensitivity value: Double) -> Double {
    let range = TouchValue.speed.range
    return log(TouchValue.speed.clamped(value) / range.lowerBound) / log(range.upperBound / range.lowerBound)
}

// The values a control's editor shows, in order.
func touchValues(for control: TouchControl) -> [TouchValue] {
    switch control.kind {
    case .button: return [.width, .height, .opacity]
    case .trigger: return [.width, .height, .travel, .opacity]
    case .dpad: return [.size, .opacity]
    case .stick:
        if control.swipes { return [.width, .height, .speed, .opacity] }
        let size: [TouchValue] = control.hasArea ? [.width, .height, .stickSize] : [.size]
        return size + [.deadZone] + (control.target == .mouse ? [.speed] : []) + [.opacity]
    }
}

// Whether the control is drawn round: a fixed stick and a d-pad are, at their width.
func isRound(_ control: TouchControl) -> Bool {
    control.kind == .dpad || (control.kind == .stick && !control.hasArea)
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
func movingControl(_ control: TouchControl, to center: CGPoint, screen: TouchScreen) -> TouchControl {
    var moved = control
    let size = CGSize(width: control.width * screen.scale, height: control.height * screen.scale)
    moved.place = TouchPlacement(center: keptOnScreen(center, size: size, bounds: screen.bounds), on: screen)
    return moved
}

// A control resized from its corner to a size in the points of a screen of this scale: a round one keeps its shape,
// the others take each side as dragged.
func resizingControl(_ control: TouchControl, to size: CGSize, scale: Double) -> TouchControl {
    let width = Double(size.width) / scale, height = Double(size.height) / scale
    if isRound(control) { return TouchValue.size.setting(max(width, height), on: control) }
    return TouchValue.height.setting(height, on: TouchValue.width.setting(width, on: control))
}

// A stick given an area keeps its place and gets one around it for a finger to start it in; one that has an area keeps
// it from floating to swipe and back; turned fixed, it is its stick's size again, where the area's middle was.
func settingMode(_ mode: StickMode, on control: TouchControl, screen: TouchScreen) -> TouchControl {
    guard control.kind == .stick, control.mode != mode else { return control }
    var changed = control
    changed.mode = mode
    guard changed.hasArea != control.hasArea else { return changed }
    let center = control.place.center(on: screen)
    let room = (width: Double(screen.bounds.width) / screen.scale, height: Double(screen.bounds.height) / screen.scale)
    if changed.hasArea {
        changed.stickSize = control.width
        changed.width = TouchValue.width.clamped(min(max(control.width * 2.4, 220), room.width / 2))
        changed.height = TouchValue.height.clamped(min(max(control.height * 2, 200), room.height))
    } else {
        changed.width = TouchValue.size.clamped(control.stickSize)
        changed.height = changed.width
    }
    return movingControl(changed, to: center, screen: screen)
}

// A tap in the editor picks the control under it. A zone can fill most of the screen, so a tap on a picked zone's empty
// area lets it go.
func selectionAfterTap(on control: TouchControl?, selected: Int?) -> Int? {
    guard let control else { return nil }
    return control.hasArea && control.id == selected ? nil : control.id
}

// What a stick's target needs: keys move it with W, A, S and D until others are chosen.
func settingTarget(_ target: StickTarget, on control: TouchControl) -> TouchControl {
    var changed = control
    changed.target = target
    if target == .keys && changed.keys.count != 4 { changed.keys = [0x77, 0x73, 0x61, 0x64] }
    return changed
}

// A control added in the editor, at `center`, doing what that family of games most likely wants.
func newControl(_ kind: TouchControlKind, id: Int, family: TouchFamily, center: CGPoint,
                screen: TouchScreen) -> TouchControl {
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
    return movingControl(control, to: center, screen: screen)
}

// What the editor's palette adds: a control of each kind, and a button that opens and closes the keyboard.
enum TouchAddition: CaseIterable {
    case button, trigger, stick, dpad, keyboard

    var kind: TouchControlKind {
        switch self {
        case .button, .keyboard: return .button
        case .trigger: return .trigger
        case .stick: return .stick
        case .dpad: return .dpad
        }
    }

    var title: String { self == .keyboard ? "Keyboard" : kind.title }
}

func addedControl(_ addition: TouchAddition, id: Int, family: TouchFamily, center: CGPoint,
                  screen: TouchScreen) -> TouchControl {
    var control = newControl(addition.kind, id: id, family: family, center: center, screen: screen)
    if addition == .keyboard { control.outputs = [.keyboard] }
    return control
}

// Where the editor's bar stands, which the player drags it to: its share of the way across and down the room it moves
// in, the safe area less 10 points a side. One place for every layout and screen; at first the bottom's middle.
struct EditorBarPlace: Equatable {
    var x = 0.5
    var y = 1.0

    // Off the room's edges a dropped bar comes back inside.
    var clamped: EditorBarPlace {
        EditorBarPlace(x: x.isFinite ? min(max(x, 0), 1) : 0.5, y: y.isFinite ? min(max(y, 0), 1) : 1)
    }
}

private func editorBarTravel(size: CGSize, area: CGRect) -> (room: CGRect, x: Double, y: Double) {
    let room = area.insetBy(dx: 10, dy: 10)
    return (room, max(Double(room.width - size.width), 0), max(Double(room.height - size.height), 0))
}

// The editor's bar at its place, over any control there. Its width is what it measures in the room the safe area
// leaves it.
func editorBarFrame(size: CGSize, area: CGRect, place: EditorBarPlace = EditorBarPlace()) -> CGRect {
    let travel = editorBarTravel(size: size, area: area), place = place.clamped
    return CGRect(x: Double(travel.room.minX) + travel.x * place.x, y: Double(travel.room.minY) + travel.y * place.y,
                  width: Double(size.width), height: Double(size.height))
}

// The place of a bar dropped with this frame, kept inside the room.
func editorBarPlace(frame: CGRect, area: CGRect) -> EditorBarPlace {
    let travel = editorBarTravel(size: frame.size, area: area)
    return EditorBarPlace(x: travel.x > 0 ? (Double(frame.minX) - Double(travel.room.minX)) / travel.x : 0.5,
                          y: travel.y > 0 ? (Double(frame.minY) - Double(travel.room.minY)) / travel.y : 1).clamped
}

// The most width the editor's bar takes: the safe area's, less 10 points a side.
func editorBarRoom(area: CGRect) -> Double {
    max(Double(area.width) - 20, 0)
}

// The panel of the control picked: down the side of the screen away from it, within the safe area, its width the
// screen's scale of 304 points but never over half the screen. Where the bar crosses that side, the panel takes the
// taller part, above or under it, 10 points from it. Without a bar given, it stands at the bottom's middle.
func editorPanelFrame(control: CGRect, screen: TouchScreen, bar: CGRect? = nil) -> CGRect {
    let bounds = screen.bounds, area = screen.area
    let width = min(304 * screen.scale, Double(bounds.width) / 2)
    var top = max(Double(area.minY), Double(bounds.minY) + 12)
    var bottom = min(Double(bounds.maxY) - 12, Double(area.maxY))
    let x = control.midX > bounds.midX ? max(Double(area.minX), Double(bounds.minX) + 14)
        : min(Double(area.maxX), Double(bounds.maxX) - 14) - width
    let barTop = bar.map { Double($0.minY) } ?? Double(area.maxY) - 10 - EditorMetrics(scale: screen.scale).barHeight
    let barBottom = bar.map { Double($0.maxY) } ?? Double(area.maxY) - 10
    let crossed = bar.map { Double($0.minX) < x + width && Double($0.maxX) > x } ?? true
    if crossed {
        if barTop - 10 - top >= bottom - (barBottom + 10) {
            bottom = min(bottom, barTop - 10)
        } else {
            top = max(top, barBottom + 10)
        }
    }
    return CGRect(x: x, y: top, width: width, height: max(bottom - top, 0))
}

// The controls to add, 10 points over the bar, or under it when there is no room over it, kept on the screen.
func paletteCenter(bar: CGRect, size: CGSize, area: CGRect? = nil) -> CGPoint {
    let height = Double(size.height), width = Double(size.width)
    var y = Double(bar.minY) - 10 - height / 2
    var x = Double(bar.midX)
    if let area {
        if y - height / 2 < Double(area.minY) { y = Double(bar.maxY) + 10 + height / 2 }
        if width <= Double(area.width) {
            x = min(max(x, Double(area.minX) + width / 2), Double(area.maxX) - width / 2)
        }
    }
    return CGPoint(x: x, y: y)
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

// The editor's sizes on a screen of this scale, in points: what is drawn is the iPhone 16 Pro's size at the screen's
// scale, and a target for a finger is never under 44 points.
struct EditorMetrics: Equatable {
    let scale: Double

    func size(_ points: Double) -> Double { points * scale }

    func target(_ points: Double) -> Double { max(minimumTouch, points * scale) }

    var button: Double { target(44) }
    var barPadding: Double { size(6) }
    var barHeight: Double { button + 2 * barPadding }
    var chip: Double { target(44) }
    var row: Double { target(44) }
    // The panel's round buttons and the buttons beside a typed value: the target, and the circle drawn in it.
    var roundButton: Double { target(44) }
    var roundDrawn: Double { size(34) }
    var smallDrawn: Double { size(28) }
    var tileWidth: Double { target(82) }
    var tileHeight: Double { target(70) }
    var panelPadding: Double { size(14) }
    var corner: Double { size(22) }
    var headerFont: Double { size(17) }
    var titleFont: Double { size(15) }
    var textFont: Double { size(14) }
    var chipFont: Double { size(13) }
    var noteFont: Double { size(12) }
    var iconFont: Double { size(14) }
    var tileIconFont: Double { size(22) }
}

// A control's label for the shorter side of the control in points: a third of it, between 11 and 26 points; on a
// stick's knob, smaller.
func controlLabelSize(shortSide: Double, stick: Bool) -> Double {
    let size = min(max(shortSide * 0.34, 11), 26)
    return stick ? size * 0.62 : size
}
