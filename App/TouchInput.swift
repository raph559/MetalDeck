import Foundation

// The guest controller's state as the engine takes it (pinguin_native_gamepad in include/pinguin.h). Sticks point as
// Linux's do, down and right positive, which is also how UIKit measures a finger.
struct PadSnapshot: Equatable {
    var buttons: UInt32 = 0
    var lx: Int16 = 0
    var ly: Int16 = 0
    var rx: Int16 = 0
    var ry: Int16 = 0
    var lt: UInt8 = 0
    var rt: UInt8 = 0
    var hatX: Int8 = 0
    var hatY: Int8 = 0
}

// The four directions of a d-pad or of a stick pressing keys, each held or not.
struct Arms: Equatable {
    var up = false
    var down = false
    var left = false
    var right = false

    var isEmpty: Bool { !(up || down || left || right) }

    // In the order layouts keep them: up, down, left, right.
    var list: [Bool] { [up, down, left, right] }

    func union(_ other: Arms) -> Arms {
        Arms(up: up || other.up, down: down || other.down, left: left || other.left, right: right || other.right)
    }
}

// A finger's offset from a stick's centre as the stick's position, -1 to 1 on each axis: nothing within the dead zone,
// and past it the rest of the reach spread over the whole range, the edge at most.
func stickPosition(dx: Double, dy: Double, radius: Double, deadZone: Double) -> (x: Double, y: Double) {
    let distance = (dx * dx + dy * dy).squareRoot()
    guard radius > 0, distance > 0 else { return (0, 0) }
    let zone = min(max(deadZone, 0), 0.95)
    let reach = distance / radius
    guard reach > zone else { return (0, 0) }
    let scaled = min((reach - zone) / (1 - zone), 1)
    return (dx / distance * scaled, dy / distance * scaled)
}

func axisValue(_ value: Double) -> Int16 {
    Int16((min(max(value, -1), 1) * 32767).rounded())
}

// A trigger's pull with a finger `depth` points below its top: all the way at a touch when it has no travel.
func triggerPull(depth: Double, travel: Double) -> Double {
    guard travel > 0 else { return 1 }
    return min(max(depth / travel, 0), 1)
}

func triggerValue(_ pull: Double) -> UInt8 {
    UInt8((min(max(pull, 0), 1) * 255).rounded())
}

// What a trigger's pull presses when it isn't the controller's analog trigger: a key or a button goes down at half.
let triggerPressPull = 0.5

// The arms a finger on a d-pad presses: none near its middle, one along an arm, two between arms, where a diagonal
// takes the 30 degrees between two arms' 60.
func dpadArms(dx: Double, dy: Double, radius: Double) -> Arms {
    let distance = (dx * dx + dy * dy).squareRoot()
    guard radius > 0, distance >= radius * 0.2 else { return Arms() }
    var degrees = atan2(dy, dx) * 180 / .pi
    if degrees < 0 { degrees += 360 }
    let nearest = (degrees / 90).rounded() * 90
    if abs(degrees - nearest) > 30 {
        return Arms(up: dy < 0, down: dy > 0, left: dx < 0, right: dx > 0)
    }
    switch Int(nearest) % 360 {
    case 0: return Arms(right: true)
    case 90: return Arms(down: true)
    case 180: return Arms(left: true)
    default: return Arms(up: true)
    }
}

// A stick pressing keys or the d-pad: a direction comes on past half its reach and goes off again under 0.35, so it
// doesn't flicker at the edge.
func stickArms(x: Double, y: Double, held: Arms) -> Arms {
    func past(_ on: Bool, _ value: Double) -> Bool { on ? value > 0.35 : value > 0.5 }
    return Arms(up: past(held.up, -y), down: past(held.down, y), left: past(held.left, -x), right: past(held.right, x))
}

// The mouse's speed at a stick's full reach, in pixels a second, at a sensitivity of 1: across the screen in about half
// a second.
let mouseSpeed = 2800.0

// A stick moving the mouse: slow near the middle, for aiming, fast at the edge.
func mouseVelocity(x: Double, y: Double, speed: Double) -> (x: Double, y: Double) {
    let scale = (x * x + y * y).squareRoot() * mouseSpeed * speed
    return (x * scale, y * scale)
}

// Motion goes out in whole pixels; what is left of a pixel waits for the next tick.
struct MotionCarry {
    private var x = 0.0
    private var y = 0.0

    mutating func step(vx: Double, vy: Double, seconds: Double) -> (dx: Int32, dy: Int32) {
        move(dx: vx * seconds, dy: vy * seconds)
    }

    mutating func move(dx: Double, dy: Double) -> (dx: Int32, dy: Int32) {
        x += dx
        y += dy
        let wholeX = x.rounded(.towardZero), wholeY = y.rounded(.towardZero)
        x -= wholeX
        y -= wholeY
        return (Int32(wholeX), Int32(wholeY))
    }

    mutating func reset() {
        x = 0
        y = 0
    }
}

// A swipe tilting a stick: the finger's speed over the last `window` tilts it, all the way at `fullSpeed` points a
// second divided by the stick's sensitivity. A moving finger tilts it at least `start`, past the right stick's dead
// zone XInput gives games (8689 of 32767), so a slow swipe still aims; under `still` points a second the finger rests.
// The stick is centred `window` after the finger stops.
struct SwipeTracker {
    static let window: TimeInterval = 0.05
    static let fullSpeed = 450.0
    static let start = 0.27
    static let still = 20.0
    private var samples: [(time: TimeInterval, x: Double, y: Double)] = []

    mutating func begin(at point: CGPoint, time: TimeInterval) {
        samples = [(time, Double(point.x), Double(point.y))]
    }

    // A sample no later than the last one is left out.
    mutating func move(to point: CGPoint, time: TimeInterval) {
        guard let last = samples.last, time > last.time else { return }
        samples.append((time, Double(point.x), Double(point.y)))
        while samples.count > 2 && samples[1].time <= time - Self.window { samples.removeFirst() }
    }

    mutating func end() {
        samples = []
    }

    func deflection(at time: TimeInterval, speed: Double) -> (x: Double, y: Double) {
        guard let last = samples.last else { return (0, 0) }
        let then = position(at: time - Self.window)
        let vx = (last.x - then.x) / Self.window, vy = (last.y - then.y) / Self.window
        let velocity = (vx * vx + vy * vy).squareRoot()
        guard velocity >= Self.still else { return (0, 0) }
        let full = Self.fullSpeed / max(speed, TouchControl.speeds.lowerBound)
        let tilt = Self.start + (1 - Self.start) * min(velocity / full, 1)
        return (vx / velocity * tilt, vy / velocity * tilt)
    }

    // Where the finger was: on the line between the samples around that time, before the first at the first.
    private func position(at time: TimeInterval) -> (x: Double, y: Double) {
        guard let first = samples.first else { return (0, 0) }
        if time <= first.time { return (first.x, first.y) }
        for (a, b) in zip(samples, samples.dropFirst()) where time < b.time {
            let share = (time - a.time) / (b.time - a.time)
            return (a.x + (b.x - a.x) * share, a.y + (b.y - a.y) * share)
        }
        return (samples[samples.count - 1].x, samples[samples.count - 1].y)
    }
}

// A game's touches on its swipe sticks, for the log in place of a line per touch: whether a touch is the first on its
// target, and one line per target when the game ends or the layout changes.
struct SwipeTally {
    private var touches: [StickTarget: (count: Int, seconds: Double)] = [:]

    mutating func begin(_ target: StickTarget) -> Bool {
        let first = touches[target] == nil
        touches[target, default: (0, 0)].count += 1
        return first
    }

    mutating func end(_ target: StickTarget, seconds: Double) {
        touches[target, default: (0, 0)].seconds += max(seconds, 0)
    }

    mutating func flush() -> [String] {
        defer { touches = [:] }
        return StickTarget.allCases.compactMap { target in
            guard let tally = touches[target] else { return nil }
            let count = tally.count == 1 ? "1 touch" : "\(tally.count) touches"
            return "swipe stick on the \(target.title.lowercased()): \(count), "
                + String(format: "%.1f s in all", tally.seconds)
        }
    }
}

// The X screen's pixels a swipe on the mouse moves it for each of the finger's, at a sensitivity of 1.
let swipeMouseGain = 2.0

// A swipe on the mouse moves it as far as the finger goes, in the X screen's pixels, times swipeMouseGain and the
// stick's sensitivity.
func swipeMouseMotion(dx: Double, dy: Double, pixelsPerPoint: Double, speed: Double) -> (x: Double, y: Double) {
    let gain = pixelsPerPoint * swipeMouseGain * speed
    return (dx * gain, dy * gain)
}

// The X screen's pixels in a point of the screen showing it, which keeps the X screen's shape inside its own; 1 until
// both sizes are known.
func pixelsPerPoint(xScreen: CGSize, shown: CGSize) -> Double {
    guard xScreen.width > 0, xScreen.height > 0, shown.width > 0, shown.height > 0 else { return 1 }
    return max(Double(xScreen.width / shown.width), Double(xScreen.height / shown.height))
}

// A stick's click: a second touch landing soon after a short first one holds it until that finger lifts.
struct DoubleTap {
    static let window: TimeInterval = 0.3
    static let tapLength: TimeInterval = 0.25
    private var tappedAt: TimeInterval?
    private var downAt: TimeInterval?
    private var moved = false
    private var second = false

    // A finger lands: whether it is the second of a double tap.
    mutating func down(at time: TimeInterval) -> Bool {
        second = tappedAt.map { time - $0 <= Self.window } ?? false
        tappedAt = nil
        downAt = time
        moved = false
        return second
    }

    // The stick left its dead zone: the touch is not a tap.
    mutating func move() {
        moved = true
    }

    mutating func up(at time: TimeInterval) {
        if let downAt, !moved, !second, time - downAt <= Self.tapLength {
            tappedAt = time
        } else {
            tappedAt = nil
        }
        downAt = nil
        second = false
    }
}

// A finger on a stick's area, which may be a tap meant for the game: one that lifts within DoubleTap.tapLength and
// never goes further than `slop` points from where it landed, as far as a tap on the game may (the screen's
// TouchSlop). Until it is clearly the stick's, by moving or staying, the stick sends nothing. A finger landing within
// DoubleTap.window of such a tap is the second of a double tap: once it is the stick's it holds the stick's click;
// lifted sooner, it is another tap.
struct ZoneTouch {
    static let slop = 10.0
    private(set) var stick = false
    private(set) var second = false
    private var landed = CGPoint.zero
    private var landedAt: TimeInterval = 0
    private var tappedAt: TimeInterval?

    var clicking: Bool { stick && second }

    mutating func down(at point: CGPoint, time: TimeInterval) {
        second = tappedAt.map { time - $0 <= DoubleTap.window } ?? false
        tappedAt = nil
        landed = point
        landedAt = time
        stick = false
    }

    mutating func update(to point: CGPoint, time: TimeInterval) {
        guard !stick else { return }
        let distance = hypot(Double(point.x - landed.x), Double(point.y - landed.y))
        stick = distance > Self.slop || time - landedAt > DoubleTap.tapLength
    }

    // Whether the touch was a tap, for the game.
    mutating func up(at point: CGPoint, time: TimeInterval) -> Bool {
        update(to: point, time: time)
        let tap = !stick
        tappedAt = tap ? time : nil
        stick = false
        second = false
        return tap
    }
}

// A tap in a zone is the game's click. Over a cursor shown it lands where the finger is, as a tap on the game's screen;
// while the game hides its cursor, aiming or not, it clicks where the pointer is, since sending the pointer to the finger
// would turn the view as far.
func tapClicksInPlace(_ pointer: GamePointer) -> Bool {
    pointer == .aiming || pointer == .hidden
}

// How long a click in place holds the left button: a few frames, for a game that reads it once a frame.
let inPlaceClickLength: TimeInterval = 0.05

// Everything the controls hold at one moment: the controller, its Home with it, keys, mouse buttons, the mouse's
// motion, and the keyboard's control.
struct TouchFrame: Equatable {
    private var base = PadSnapshot()
    private var dpad = Arms()
    private(set) var keys: Set<UInt32> = []
    private(set) var mouse: Set<MouseButton> = []
    private(set) var keyboard = false
    // Pixels a second.
    private(set) var motionX = 0.0
    private(set) var motionY = 0.0

    var pad: PadSnapshot {
        var pad = base
        pad.hatX = Int8((dpad.right ? 1 : 0) - (dpad.left ? 1 : 0))
        pad.hatY = Int8((dpad.down ? 1 : 0) - (dpad.up ? 1 : 0))
        return pad
    }

    var moving: Bool { motionX != 0 || motionY != 0 }

    mutating func press(_ output: TouchOutput) {
        switch output {
        case .pad(let input): press(input)
        case .key(let keysym): keys.insert(keysym)
        case .mouse(let button): mouse.insert(button)
        case .keyboard: keyboard = true
        }
    }

    mutating func press(_ outputs: [TouchOutput]) {
        for output in outputs { press(output) }
    }

    mutating func press(_ input: GamepadInput) {
        switch input {
        case .lt: base.lt = 255
        case .rt: base.rt = 255
        case .up: dpad.up = true
        case .down: dpad.down = true
        case .left: dpad.left = true
        case .right: dpad.right = true
        default: base.buttons |= input.bit ?? 0
        }
    }

    // Two controls on one trigger: the further pulled.
    mutating func pull(_ input: GamepadInput, _ value: UInt8) {
        if input == .lt { base.lt = max(base.lt, value) }
        if input == .rt { base.rt = max(base.rt, value) }
    }

    // Two controls on one stick: the further from its middle.
    mutating func move(_ target: StickTarget, x: Double, y: Double) {
        let ax = axisValue(x), ay = axisValue(y)
        func further(_ cx: Int16, _ cy: Int16) -> Bool {
            Double(ax) * Double(ax) + Double(ay) * Double(ay) > Double(cx) * Double(cx) + Double(cy) * Double(cy)
        }
        switch target {
        case .leftStick:
            if further(base.lx, base.ly) {
                base.lx = ax
                base.ly = ay
            }
        case .rightStick:
            if further(base.rx, base.ry) {
                base.rx = ax
                base.ry = ay
            }
        case .dpad, .mouse, .keys:
            break
        }
    }

    mutating func press(arms: Arms, outputs: [[TouchOutput]]) {
        for (index, held) in arms.list.enumerated() where held && outputs.indices.contains(index) {
            press(outputs[index])
        }
    }

    mutating func moveMouse(x: Double, y: Double) {
        motionX += x
        motionY += y
    }
}

// What goes to the guest as the controls go from one frame to the next: what was let go first, then the controller,
// then what is pressed. A key two controls hold stays down until both let go of it. The keyboard is MetalDeck's: it
// opens or closes as its control is pressed, and nothing comes of letting go.
enum TouchEvent: Equatable {
    case pad(PadSnapshot)
    case key(UInt32, down: Bool)
    case mouse(MouseButton, down: Bool)
    case keyboard
}

func touchEvents(from old: TouchFrame, to new: TouchFrame) -> [TouchEvent] {
    var events: [TouchEvent] = []
    let order = MouseButton.allCases
    for key in old.keys.subtracting(new.keys).sorted() { events.append(.key(key, down: false)) }
    for button in order where old.mouse.contains(button) && !new.mouse.contains(button) {
        events.append(.mouse(button, down: false))
    }
    if old.pad != new.pad { events.append(.pad(new.pad)) }
    for key in new.keys.subtracting(old.keys).sorted() { events.append(.key(key, down: true)) }
    for button in order where new.mouse.contains(button) && !old.mouse.contains(button) {
        events.append(.mouse(button, down: true))
    }
    if new.keyboard && !old.keyboard { events.append(.keyboard) }
    return events
}

// A target for a finger is never under 44 points a side: a smaller control's zone grows around it to that.
let minimumTouch = 44.0

func touchZone(_ frame: CGRect) -> CGRect {
    frame.insetBy(dx: -max(minimumTouch - Double(frame.width), 0) / 2,
                  dy: -max(minimumTouch - Double(frame.height), 0) / 2)
}

// How far a point is outside a control's round or rounded shape in this frame, 0 inside. A floating stick's shape is
// the whole area a finger starts it in.
func shapeDistance(_ control: TouchControl, frame: CGRect, point: CGPoint) -> Double {
    let width = Double(frame.width), height = Double(frame.height)
    let radius = control.hasArea ? 0 : min(width, height) / 2
    let inner = (x: Double(frame.minX) + radius, y: Double(frame.minY) + radius,
                 maxX: Double(frame.maxX) - radius, maxY: Double(frame.maxY) - radius)
    let px = Double(point.x), py = Double(point.y)
    let dx = px < inner.x ? inner.x - px : px > inner.maxX ? px - inner.maxX : 0
    let dy = py < inner.y ? inner.y - py : py > inner.maxY ? py - inner.maxY : 0
    return max((dx * dx + dy * dy).squareRoot() - radius, 0)
}

// Where a floating stick's base rests in its area over the game: the area's middle, or the nearest spot above or below
// it where a base of this radius clears every other control; the middle when none does.
func restingCenter(in area: CGRect, radius: Double, clearOf others: [CGRect]) -> CGPoint {
    let middle = CGPoint(x: area.midX, y: area.midY)
    func clear(_ center: CGPoint) -> Bool {
        others.allSatisfy { frame in
            let dx = max(Double(frame.minX) - Double(center.x), 0, Double(center.x) - Double(frame.maxX))
            let dy = max(Double(frame.minY) - Double(center.y), 0, Double(center.y) - Double(frame.maxY))
            return dx * dx + dy * dy >= radius * radius
        }
    }
    if clear(middle) { return middle }
    let top = Double(area.minY) + radius, bottom = Double(area.maxY) - radius
    for offset in stride(from: 2.0, through: Double(area.height), by: 2) {
        for y in [Double(middle.y) - offset, Double(middle.y) + offset] where y >= top && y <= bottom {
            let center = CGPoint(x: middle.x, y: y)
            if clear(center) { return center }
        }
    }
    return middle
}

// Whether a point is on a control: in its shape grown to the smallest target, give or take a margin.
func controlContains(_ control: TouchControl, frame: CGRect, point: CGPoint, margin: Double) -> Bool {
    shapeDistance(control, frame: touchZone(frame), point: point) <= margin
}

// The control a finger lands on, among controls drawn in this order: of those whose target takes the point, the one
// whose own shape is nearest, the one drawn on top when two are as near. A small control's grown target never takes a
// finger off its neighbour's shape. A stick's area takes only a finger no other control takes.
func touchedControl(_ controls: [(control: TouchControl, frame: CGRect)], at point: CGPoint,
                    margin: Double) -> TouchControl? {
    func nearest(_ candidates: [(control: TouchControl, frame: CGRect)]) -> TouchControl? {
        var nearest: (control: TouchControl, distance: Double)?
        for (control, frame) in candidates where controlContains(control, frame: frame, point: point, margin: margin) {
            let distance = shapeDistance(control, frame: frame, point: point)
            if distance <= nearest?.distance ?? .infinity { nearest = (control, distance) }
        }
        return nearest?.control
    }
    return nearest(controls.filter { !$0.control.hasArea }) ?? nearest(controls.filter { $0.control.hasArea })
}

// On, off, or shown while no controller is connected.
enum TouchControlsMode: Int, CaseIterable {
    case automatic, on, off

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .on: return "On"
        case .off: return "Off"
        }
    }
}

// The controls show over a game in front with nothing drawn over it: always when on, in Automatic while no controller
// is connected.
func touchControlsShown(mode: TouchControlsMode, controllerConnected: Bool, gameInFront: Bool, covered: Bool) -> Bool {
    guard gameInFront, !covered else { return false }
    switch mode {
    case .automatic: return !controllerConnected
    case .on: return true
    case .off: return false
    }
}

// What the game in front does with the pointer, as the engine says: a grab with the cursor hidden to aim, or a grab
// with a cursor drawn, which any X client's drop-down, drag or moved window is too; or it leaves it free, with no
// cursor drawn or with one. Nothing is known until the engine says.
enum GamePointer: Equatable {
    case unknown, aiming, grabbed, hidden, free

    var title: String {
        switch self {
        case .unknown: return "unknown"
        case .aiming: return "captured, its cursor hidden"
        case .grabbed: return "grabbed, its cursor shown"
        case .hidden: return "free, its cursor hidden"
        case .free: return "free, its cursor shown"
        }
    }

    init(captured: Bool, cursorShown: Bool) {
        switch (captured, cursorShown) {
        case (true, false): self = .aiming
        case (true, true): self = .grabbed
        case (false, false): self = .hidden
        case (false, true): self = .free
        }
    }
}

// Whether the controls show over the game in front, as far as that game goes. MetalDeck hides them while a game that
// once took the pointer to aim shows a cursor, free or grabbed by a drop-down in its menus, and shows them again as it
// takes the pointer back to aim.
// A game that never aimed keeps them, as a strategy game whose cursor always shows, and so does a cursor hidden and
// free, as a menu walked with the pad. They stay while a finger holds one of them, since letting go of a key can close
// the menu it holds open. The player's choice comes first; it holds until it is changed or the game ends, and choosing
// what MetalDeck would show gives the say back to MetalDeck.
struct MenuHiding {
    // The games seen taking the pointer, kept from one start to the next.
    private(set) var aimingGames: Set<UInt32>
    private(set) var game: UInt32?
    private(set) var pointer = GamePointer.unknown
    private(set) var holding = false
    // Shown or hidden by hand.
    private(set) var choice: Bool?

    init(aimingGames: Set<UInt32> = []) {
        self.aimingGames = aimingGames
    }

    var detectedShown: Bool {
        guard pointer == .free || pointer == .grabbed, !holding, let game else { return true }
        return !aimingGames.contains(game)
    }

    var shown: Bool { choice ?? detectedShown }

    mutating func gameChanged(_ game: UInt32?) {
        guard game != self.game else { return }
        gameStarted(game)
    }

    // A game started, the same one again too: nothing is known of its pointer and nothing was chosen.
    mutating func gameStarted(_ game: UInt32?) {
        self.game = game
        pointer = .unknown
        choice = nil
    }

    mutating func holdingChanged(_ holding: Bool) {
        self.holding = holding
    }

    // Whether the game in front joined the games that aim, to keep.
    mutating func pointerChanged(_ pointer: GamePointer) -> Bool {
        self.pointer = pointer
        guard pointer == .aiming, let game else { return false }
        return aimingGames.insert(game).inserted
    }

    mutating func choose(shown: Bool) {
        choice = shown == detectedShown ? nil : shown
    }
}
