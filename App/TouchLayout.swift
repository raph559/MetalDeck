import Foundation

// What an on-screen control presses on the guest's controller, the Xbox 360 controller the engine serves. Guide opens
// MetalDeck's menu, as the controller's own Home button does: the app keeps that button, so games never see it.
enum GamepadInput: String, CaseIterable, Codable {
    case a, b, x, y, lb, rb, lt, rt, back, start, guide, ls, rs, up, down, left, right

    // Its bit in the engine's controller state (PINGUIN_PAD_ in include/pinguin.h); the triggers and the d-pad have
    // values of their own.
    var bit: UInt32? {
        switch self {
        case .a: return 1 << 0
        case .b: return 1 << 1
        case .x: return 1 << 2
        case .y: return 1 << 3
        case .lb: return 1 << 4
        case .rb: return 1 << 5
        case .back: return 1 << 6
        case .start: return 1 << 7
        case .guide: return 1 << 8
        case .ls: return 1 << 9
        case .rs: return 1 << 10
        case .lt, .rt, .up, .down, .left, .right: return nil
        }
    }

    var label: String {
        switch self {
        case .a: return "A"
        case .b: return "B"
        case .x: return "X"
        case .y: return "Y"
        case .lb: return "LB"
        case .rb: return "RB"
        case .lt: return "LT"
        case .rt: return "RT"
        case .back: return "Back"
        case .start: return "Start"
        case .guide: return "Guide"
        case .ls: return "LS"
        case .rs: return "RS"
        case .up: return "↑"
        case .down: return "↓"
        case .left: return "←"
        case .right: return "→"
        }
    }

    var title: String {
        switch self {
        case .a, .b, .x, .y: return "\(label) button"
        case .lb: return "Left bumper"
        case .rb: return "Right bumper"
        case .lt: return "Left trigger"
        case .rt: return "Right trigger"
        case .back: return "Back"
        case .start: return "Start"
        case .guide: return "Guide (MetalDeck's menu)"
        case .ls: return "Left stick click"
        case .rs: return "Right stick click"
        case .up: return "D-pad up"
        case .down: return "D-pad down"
        case .left: return "D-pad left"
        case .right: return "D-pad right"
        }
    }
}

// Mouse buttons by X's numbers: 1 left, 2 middle, 3 right, 4 and 5 a step of the wheel.
enum MouseButton: String, CaseIterable, Codable {
    case left, right, middle, wheelUp, wheelDown

    var number: Int32 {
        switch self {
        case .left: return 1
        case .middle: return 2
        case .right: return 3
        case .wheelUp: return 4
        case .wheelDown: return 5
        }
    }

    // The wheel turns one step for each press; held, it stays where it went.
    var isWheel: Bool { self == .wheelUp || self == .wheelDown }

    var label: String {
        switch self {
        case .left: return "LMB"
        case .right: return "RMB"
        case .middle: return "MMB"
        case .wheelUp: return "Wheel ↑"
        case .wheelDown: return "Wheel ↓"
        }
    }

    var title: String {
        switch self {
        case .left: return "Left click"
        case .right: return "Right click"
        case .middle: return "Middle click"
        case .wheelUp: return "Wheel up"
        case .wheelDown: return "Wheel down"
        }
    }
}

// A key as X names it (its keysym), with what a control shows and what a list calls it.
struct GuestKey: Equatable {
    let keysym: UInt32
    let label: String
    let title: String

    init(_ keysym: UInt32, _ label: String, _ title: String? = nil) {
        self.keysym = keysym
        self.label = label
        self.title = title ?? label
    }
}

// The keys a control can press, in the groups the mapping lists them in.
let guestKeyGroups: [(title: String, keys: [GuestKey])] = [
    ("Letters", (UInt32(0x61)...0x7a).map { GuestKey($0, String(UnicodeScalar($0 - 0x20)!)) }),
    ("Numbers", (UInt32(0x30)...0x39).map { GuestKey($0, String(UnicodeScalar($0)!)) }),
    ("Common", [
        GuestKey(0x20, "Space"), GuestKey(0xff1b, "Esc", "Escape"), GuestKey(0xff0d, "Enter"),
        GuestKey(0xff09, "Tab"), GuestKey(0xff08, "Bksp", "Backspace"), GuestKey(0xffe1, "Shift"),
        GuestKey(0xffe3, "Ctrl", "Control"), GuestKey(0xffe9, "Alt"), GuestKey(0xffe5, "Caps", "Caps Lock"),
        GuestKey(0xffeb, "Super"),
    ]),
    ("Arrows", [
        GuestKey(0xff52, "↑", "Up arrow"), GuestKey(0xff54, "↓", "Down arrow"),
        GuestKey(0xff51, "←", "Left arrow"), GuestKey(0xff53, "→", "Right arrow"),
    ]),
    ("Function", (UInt32(1)...12).map { GuestKey(0xffbd + $0, "F\($0)") }),
    ("Editing", [
        GuestKey(0xffff, "Del", "Delete"), GuestKey(0xff63, "Ins", "Insert"), GuestKey(0xff50, "Home"),
        GuestKey(0xff57, "End"), GuestKey(0xff55, "PgUp", "Page Up"), GuestKey(0xff56, "PgDn", "Page Down"),
    ]),
    ("Symbols", [
        GuestKey(0x2d, "-", "Minus"), GuestKey(0x3d, "=", "Equals"), GuestKey(0x5b, "[", "Left bracket"),
        GuestKey(0x5d, "]", "Right bracket"), GuestKey(0x3b, ";", "Semicolon"), GuestKey(0x27, "'", "Quote"),
        GuestKey(0x2c, ",", "Comma"), GuestKey(0x2e, ".", "Period"), GuestKey(0x2f, "/", "Slash"),
        GuestKey(0x5c, "\\", "Backslash"), GuestKey(0x60, "`", "Grave"),
    ]),
]

func guestKey(_ keysym: UInt32) -> GuestKey? {
    for group in guestKeyGroups {
        if let key = group.keys.first(where: { $0.keysym == keysym }) { return key }
    }
    return nil
}

// One thing a control presses: a controller input, a key or a mouse button, or the keyboard, which MetalDeck opens or
// closes over the game as Quick settings' Keyboard does. Kept as a short code, "pad:a", "key:65307", "mouse:left" or
// "app:keyboard", so a layout file stays readable.
enum TouchOutput: Hashable {
    case pad(GamepadInput)
    case key(UInt32)
    case mouse(MouseButton)
    case keyboard

    init?(code: String) {
        let parts = code.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "pad":
            guard let input = GamepadInput(rawValue: parts[1]) else { return nil }
            self = .pad(input)
        case "key":
            guard let keysym = UInt32(parts[1]), keysym > 0 else { return nil }
            self = .key(keysym)
        case "mouse":
            guard let button = MouseButton(rawValue: parts[1]) else { return nil }
            self = .mouse(button)
        case "app":
            guard parts[1] == "keyboard" else { return nil }
            self = .keyboard
        default:
            return nil
        }
    }

    var code: String {
        switch self {
        case .pad(let input): return "pad:\(input.rawValue)"
        case .key(let keysym): return "key:\(keysym)"
        case .mouse(let button): return "mouse:\(button.rawValue)"
        case .keyboard: return "app:keyboard"
        }
    }

    var label: String {
        switch self {
        case .pad(let input): return input.label
        case .key(let keysym): return guestKey(keysym)?.label ?? String(format: "0x%X", keysym)
        case .mouse(let button): return button.label
        case .keyboard: return "Keyboard"
        }
    }

    var title: String {
        switch self {
        case .pad(let input): return input.title
        case .key(let keysym): return guestKey(keysym).map { "\($0.title) key" } ?? String(format: "Key 0x%X", keysym)
        case .mouse(let button): return button.title
        case .keyboard: return "Keyboard"
        }
    }
}

extension TouchOutput: Codable {
    init(from decoder: Decoder) throws {
        let code = try decoder.singleValueContainer().decode(String.self)
        guard let output = TouchOutput(code: code) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown \(code)"))
        }
        self = output
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(code)
    }
}

// What several outputs pressed at once show: Ctrl+S.
func outputsLabel(_ outputs: [TouchOutput]) -> String {
    outputs.isEmpty ? "None" : outputs.map(\.label).joined(separator: "+")
}

func outputsTitle(_ outputs: [TouchOutput]) -> String {
    outputs.isEmpty ? "Nothing" : outputs.map(\.title).joined(separator: " + ")
}

// A control presses up to this many outputs at once.
let maxOutputs = 4

// The mapping's list: an output tapped is added, or taken out when it was there. A control keeps at least one; past
// the most, the oldest goes.
func togglingOutput(_ output: TouchOutput, in outputs: [TouchOutput]) -> [TouchOutput] {
    if let index = outputs.firstIndex(of: output) {
        guard outputs.count > 1 else { return outputs }
        var kept = outputs
        kept.remove(at: index)
        return kept
    }
    return Array((outputs + [output]).suffix(maxOutputs))
}

enum TouchControlKind: String, CaseIterable, Codable {
    case button, trigger, stick, dpad

    var title: String {
        switch self {
        case .button: return "Button"
        case .trigger: return "Trigger"
        case .stick: return "Stick"
        case .dpad: return "D-pad"
        }
    }
}

// What a stick moves: one of the controller's sticks, its d-pad, the mouse, or four keys.
enum StickTarget: String, CaseIterable, Codable {
    case leftStick, rightStick, dpad, mouse, keys

    var title: String {
        switch self {
        case .leftStick: return "Left stick"
        case .rightStick: return "Right stick"
        case .dpad: return "D-pad"
        case .mouse: return "Mouse"
        case .keys: return "Keys"
        }
    }
}

// How a stick takes a finger: at its own place, or anywhere in its area, where it floats from where the finger lands or
// follows the finger's swipes.
enum StickMode: String, CaseIterable, Codable {
    case fixed, floating, swipe

    var title: String {
        switch self {
        case .fixed: return "Fixed"
        case .floating: return "Floating"
        case .swipe: return "Swipe"
        }
    }
}

enum TouchAnchor: String, Codable {
    case start, center, end
}

// How large the controls and the editor are on a screen against the iPhone 16 Pro they are designed on: the screen
// scale every screen shares, and less only in a window narrower or lower than the iPhone SE, so what fits that phone
// fits there.
func touchScale(width: Double, height: Double) -> Double {
    max(0.5, min(screenScale(width: width, height: height), width / 667, height / 375))
}

// A screen the controls are laid out on: its bounds, its safe area's insets, and the scale its sizes and distances
// take.
struct TouchScreen: Equatable {
    let bounds: CGRect
    let insets: TouchInsets
    let scale: Double

    init(bounds: CGRect, insets: TouchInsets = .zero) {
        self.bounds = bounds
        self.insets = insets
        scale = touchScale(width: Double(bounds.width), height: Double(bounds.height))
    }

    var area: CGRect {
        CGRect(x: Double(bounds.minX) + insets.left, y: Double(bounds.minY) + insets.top,
               width: max(Double(bounds.width) - insets.left - insets.right, 0),
               height: max(Double(bounds.height) - insets.top - insets.bottom, 0))
    }
}

// Where a control's centre is: in from an edge of the whole screen, or from its middle, by a distance in the units of
// the iPhone 16 Pro that the screen's scale turns into points. A control keeps its place against the edge it is
// nearest on any screen, growing and shrinking with it, and stays where it is when the phone turns over.
struct TouchPlacement: Codable, Equatable {
    var h: TouchAnchor
    var x: Double
    var v: TouchAnchor
    var y: Double

    init(h: TouchAnchor, x: Double, v: TouchAnchor, y: Double) {
        self.h = h
        self.x = x
        self.v = v
        self.y = y
    }

    // From a centre on the screen: anchored to the edge of the third it is in, or to the middle.
    init(center: CGPoint, on screen: TouchScreen) {
        let cx = Double(center.x), cy = Double(center.y), scale = screen.scale, bounds = screen.bounds
        let left = Double(bounds.minX), right = Double(bounds.maxX), width = Double(bounds.width)
        let top = Double(bounds.minY), bottom = Double(bounds.maxY), height = Double(bounds.height)
        if cx < left + width / 3 {
            h = .start
            x = (cx - left) / scale
        } else if cx > right - width / 3 {
            h = .end
            x = (right - cx) / scale
        } else {
            h = .center
            x = (cx - (left + width / 2)) / scale
        }
        if cy < top + height / 3 {
            v = .start
            y = (cy - top) / scale
        } else if cy > bottom - height / 3 {
            v = .end
            y = (bottom - cy) / scale
        } else {
            v = .center
            y = (cy - (top + height / 2)) / scale
        }
    }

    func center(on screen: TouchScreen) -> CGPoint {
        let bounds = screen.bounds, dx = x * screen.scale, dy = y * screen.scale
        let px: Double
        switch h {
        case .start: px = Double(bounds.minX) + dx
        case .center: px = Double(bounds.midX) + dx
        case .end: px = Double(bounds.maxX) - dx
        }
        let py: Double
        switch v {
        case .start: py = Double(bounds.minY) + dy
        case .center: py = Double(bounds.midY) + dy
        case .end: py = Double(bounds.maxY) - dy
        }
        return CGPoint(x: px, y: py)
    }

    // The same place measured from the screen's edges, from one measured from the safe area inside these insets, on
    // a screen of this scale.
    func outside(_ insets: TouchInsets, scale: Double) -> TouchPlacement {
        var moved = self
        switch h {
        case .start: moved.x += insets.left / scale
        case .center: moved.x += (insets.left - insets.right) / 2 / scale
        case .end: moved.x += insets.right / scale
        }
        switch v {
        case .start: moved.y += insets.top / scale
        case .center: moved.y += (insets.top - insets.bottom) / 2 / scale
        case .end: moved.y += insets.bottom / scale
        }
        return moved
    }
}

// The safe area's insets on the screen: the editor's bar and panel keep inside them, and version 1 files measured from
// them; the controls themselves go anywhere.
struct TouchInsets: Equatable {
    var top = 0.0
    var left = 0.0
    var bottom = 0.0
    var right = 0.0

    static let zero = TouchInsets()
}

// One control: where it is, its size in the iPhone 16 Pro's points (a screen's scale turns them into its own), how
// opaque, and what it does.
struct TouchControl: Equatable, Identifiable {
    var id: Int
    var kind: TouchControlKind
    var place: TouchPlacement
    // A fixed stick and a d-pad are round: their width is their size. A floating or swipe stick's width and height are
    // the area a finger starts it in.
    var width: Double
    var height: Double
    var opacity = 0.8
    // A button or a trigger: what it presses, one output or several at once. A stick: what a double tap holds.
    var outputs: [TouchOutput] = []
    // A d-pad: what its arms press, up, down, left, right.
    var arms: [[TouchOutput]] = []
    var target = StickTarget.leftStick
    var mode = StickMode.fixed
    // A floating stick's size, where the finger lands.
    var stickSize = 120.0
    // The share of the stick's reach in which it stays centred.
    var deadZone = 0.1
    // A stick on keys: up, down, left, right.
    var keys: [UInt32] = []
    // A stick on the mouse: its speed, as a share of mouseSpeed.
    var speed = 1.0
    // A trigger: how far down from its top a finger goes for a full pull; 0 pulls it all the way at a touch.
    var travel = 0.0

    init(id: Int, kind: TouchControlKind, place: TouchPlacement, width: Double, height: Double) {
        self.id = id
        self.kind = kind
        self.place = place
        self.width = width
        self.height = height
    }

    var size: CGSize { CGSize(width: width, height: height) }

    var hasArea: Bool { kind == .stick && mode != .fixed }

    // A swipe drives the controller's sticks or the mouse; keys and the d-pad can't follow a swipe, so there it floats.
    var swipes: Bool { kind == .stick && mode == .swipe && [.leftStick, .rightStick, .mouse].contains(target) }

    // Where it is drawn on a screen, in points.
    func frame(on screen: TouchScreen) -> CGRect {
        let center = place.center(on: screen), width = self.width * screen.scale, height = self.height * screen.scale
        return CGRect(x: Double(center.x) - width / 2, y: Double(center.y) - height / 2, width: width, height: height)
    }

    // A control a file before version 3 kept in points, in the units of the iPhone 16 Pro on a screen of this scale.
    func unscaled(_ scale: Double) -> TouchControl {
        var control = self
        control.place.x /= scale
        control.place.y /= scale
        control.width /= scale
        control.height /= scale
        control.stickSize /= scale
        control.travel /= scale
        return control
    }

    // The trigger's analog input when it is the controller's: its pull is the value.
    var analogTrigger: GamepadInput? {
        guard kind == .trigger else { return nil }
        for output in outputs {
            if case .pad(let input) = output, input == .lt || input == .rt { return input }
        }
        return nil
    }

    // What the control shows on itself.
    var label: String {
        switch kind {
        case .button, .trigger: return outputsLabel(outputs)
        case .dpad: return ""
        case .stick:
            switch target {
            case .leftStick: return "L"
            case .rightStick: return "R"
            case .dpad: return "D-pad"
            case .mouse: return "Mouse"
            // Up, left, down, right, so W, S, A, D read WASD.
            case .keys:
                return [0, 2, 1, 3].filter(keys.indices.contains).compactMap { guestKey(keys[$0])?.label }.joined()
            }
        }
    }
}

extension TouchControl: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, kind, place, width, height, opacity, outputs, arms, target, mode, floating, stickSize, deadZone, keys,
             speed, travel
    }

    // A field a later MetalDeck added, or one missing, takes its default; an output this one doesn't know is left out.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(Int.self, forKey: .id), kind: try c.decode(TouchControlKind.self, forKey: .kind),
                  place: try c.decode(TouchPlacement.self, forKey: .place),
                  width: try c.decode(Double.self, forKey: .width), height: try c.decode(Double.self, forKey: .height))
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? opacity
        outputs = (try c.decodeIfPresent([Lenient<TouchOutput>].self, forKey: .outputs) ?? []).compactMap(\.value)
        arms = (try c.decodeIfPresent([[Lenient<TouchOutput>]].self, forKey: .arms) ?? []).map { $0.compactMap(\.value) }
        target = (try? c.decodeIfPresent(StickTarget.self, forKey: .target)) ?? target
        // Files from before swipe sticks only say whether a stick floats.
        let floating = try c.decodeIfPresent(Bool.self, forKey: .floating) ?? false
        mode = (try? c.decodeIfPresent(StickMode.self, forKey: .mode)) ?? (floating ? .floating : .fixed)
        stickSize = try c.decodeIfPresent(Double.self, forKey: .stickSize) ?? stickSize
        deadZone = try c.decodeIfPresent(Double.self, forKey: .deadZone) ?? deadZone
        keys = try c.decodeIfPresent([UInt32].self, forKey: .keys) ?? keys
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? speed
        travel = try c.decodeIfPresent(Double.self, forKey: .travel) ?? travel
    }

    // A MetalDeck from before swipe sticks reads `floating` alone, and takes a swipe stick as a floating one.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(place, forKey: .place)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        try c.encode(opacity, forKey: .opacity)
        try c.encode(outputs, forKey: .outputs)
        try c.encode(arms, forKey: .arms)
        try c.encode(target, forKey: .target)
        try c.encode(mode, forKey: .mode)
        try c.encode(mode != .fixed, forKey: .floating)
        try c.encode(stickSize, forKey: .stickSize)
        try c.encode(deadZone, forKey: .deadZone)
        try c.encode(keys, forKey: .keys)
        try c.encode(speed, forKey: .speed)
        try c.encode(travel, forKey: .travel)
    }
}

// A value that may not decode, so one bad entry doesn't lose the rest.
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

// The games a default layout is for: those Steam lists with controller support, where the controls are the
// controller's, and the others, where they are keys and the mouse. The same rule as the engine's for a controller.
enum TouchFamily: String, CaseIterable, Codable {
    case controller, keyboard

    init(controllerSupport: Bool) {
        self = controllerSupport ? .controller : .keyboard
    }

    // Steam's rule for a game.
    init(steam game: Game) {
        self.init(controllerSupport: game.details.controller != nil)
    }

    var title: String { self == .controller ? "Controller games" : "Keyboard and mouse games" }

    // What a game's row in Settings shows it plays with.
    var choiceTitle: String { self == .controller ? "Controller" : "Keyboard and mouse" }
}

// The game reads the controller itself where Steam lists controller support for it, or where the player chose the
// controller's layout for it; else the engine maps the controller to the keyboard and mouse.
func guestPadOffered(steam: TouchFamily, chosen: TouchFamily) -> Bool {
    steam == .controller || chosen == .controller
}

struct TouchLayout: Equatable {
    var controls: [TouchControl]

    var nextID: Int { (controls.map(\.id).max() ?? 0) + 1 }

    func control(_ id: Int) -> TouchControl? {
        controls.first { $0.id == id }
    }

    mutating func update(_ control: TouchControl) {
        guard let index = controls.firstIndex(where: { $0.id == control.id }) else { return }
        controls[index] = control
    }

    mutating func remove(_ id: Int) {
        controls.removeAll { $0.id == id }
    }
}

extension TouchLayout: Codable {
    private enum CodingKeys: String, CodingKey { case controls }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        controls = (try c.decodeIfPresent([Lenient<TouchControl>].self, forKey: .controls) ?? []).compactMap(\.value)
    }
}

// MetalDeck's own layouts on a screen, from the whole screen's edges: the d-pad and the face buttons low and near the
// sides, where the thumbs fall; the triggers and bumpers in the top corners; Back, Guide and Start close together at
// the top in the middle. The controller layout's sticks are zones over the lower three quarters, where a thumb lands
// anywhere: the left one floats, across 40% of the width from the left edge; the right one swipes, over the right
// half. The keyboard and mouse layout keeps fixed sticks beside the d-pad and the buttons, so a tap elsewhere still
// clicks the game. The controls stand in from the sides as little as the screen's room allows, the same on both
// sides, and so do the triggers and bumpers. A notch or Dynamic Island takes no room of its own, by design: the
// controls stand as near the sides beside one.
extension TouchLayout {
    static func builtIn(_ family: TouchFamily, on screen: TouchScreen) -> TouchLayout {
        let keys = family == .keyboard
        let room = DefaultRoom(screen)
        func key(_ keysym: UInt32) -> [TouchOutput] { [.key(keysym)] }
        func control(_ kind: TouchControlKind, _ h: TouchAnchor, _ x: Double, _ v: TouchAnchor, _ y: Double,
                     _ width: Double, _ height: Double, _ change: (inout TouchControl) -> Void) -> TouchControl {
            var control = TouchControl(id: 0, kind: kind, place: TouchPlacement(h: h, x: x, v: v, y: y),
                                       width: width, height: height)
            change(&control)
            return control
        }
        // A group moves in from the sides, every control in it as far, until each has room.
        func nearSides(_ group: [TouchControl]) -> [TouchControl] {
            func moved(_ inset: Double) -> [TouchControl] {
                group.map { control in
                    var control = control
                    control.place.x += inset
                    return control
                }
            }
            return stride(from: 16.0, through: 216, by: 0.5).lazy.map(moved)
                .first { $0.allSatisfy(room.allows) } ?? moved(16)
        }

        let face: [(GamepadInput, Double, Double, UInt32)] = [
            (.a, 75, 92, 0x20), (.b, 27, 140, 0xffe1), (.x, 123, 140, 0x65), (.y, 75, 188, 0x71),
        ]
        let dpad = control(.dpad, .start, 162, .end, 60, 104, 104) {
            $0.arms = keys ? [key(0xff52), key(0xff54), key(0xff51), key(0xff53)]
                : [[.pad(.up)], [.pad(.down)], [.pad(.left)], [.pad(.right)]]
        }
        let buttons = face.map { input, x, y, keysym in
            control(.button, .end, x, .end, y, 54, 54) { $0.outputs = keys ? key(keysym) : [.pad(input)] }
        }
        let low: [TouchControl]
        if keys {
            low = nearSides([
                control(.stick, .start, 62, .end, 132, 124, 124) {
                    $0.target = .keys
                    $0.keys = [0x77, 0x73, 0x61, 0x64]
                    $0.outputs = key(0xffe3)
                },
                dpad,
                control(.stick, .end, 162, .end, 60, 104, 104) {
                    $0.target = .mouse
                    $0.outputs = [.mouse(.middle)]
                },
            ] + buttons)
        } else {
            let zoneHeight = 0.75 * Double(screen.bounds.height) / screen.scale
            let leftWidth = 0.4 * Double(screen.bounds.width) / screen.scale
            let rightWidth = 0.5 * Double(screen.bounds.width) / screen.scale
            let leftZone = control(.stick, .start, leftWidth / 2, .end, zoneHeight / 2, leftWidth, zoneHeight) {
                $0.mode = .floating
                $0.outputs = [.pad(.ls)]
            }
            let rightZone = control(.stick, .end, rightWidth / 2, .end, zoneHeight / 2, rightWidth, zoneHeight) {
                $0.mode = .swipe
                $0.target = .rightStick
                $0.outputs = [.pad(.rs)]
            }
            let near = nearSides([dpad] + buttons)
            low = [leftZone, near[0], rightZone] + near.dropFirst()
        }
        let high = nearSides([
            control(.trigger, .start, 42, .start, 30, 84, 46) { $0.outputs = keys ? [.mouse(.right)] : [.pad(.lt)] },
            control(.button, .start, 42, .start, 79, 84, 38) { $0.outputs = keys ? [.mouse(.wheelUp)] : [.pad(.lb)] },
            control(.trigger, .end, 42, .start, 30, 84, 46) { $0.outputs = keys ? [.mouse(.left)] : [.pad(.rt)] },
            control(.button, .end, 42, .start, 79, 84, 38) { $0.outputs = keys ? [.mouse(.wheelDown)] : [.pad(.rb)] },
        ])
        let middle = [
            control(.button, .center, -52, .start, 22, 52, 30) { $0.outputs = keys ? key(0xff09) : [.pad(.back)] },
            control(.button, .center, 0, .start, 22, 36, 36) { $0.outputs = [.pad(.guide)] },
            control(.button, .center, 52, .start, 22, 52, 30) { $0.outputs = keys ? key(0xff1b) : [.pad(.start)] },
        ]
        return TouchLayout(controls: (low + high + middle).enumerated().map { index, control in
            var control = control
            control.id = index + 1
            return control
        })
    }
}

// Where MetalDeck's own layouts may put a control on a screen, in its points: inside corners as round as the iPhone
// 16 Pro's, the roundest for its size, with a little to spare for their curve, and clear of MetalDeck's menu button,
// which MetalSessionController keeps 44 points wide, 12 down and 16 in from the top right corner.
private struct DefaultRoom {
    let screen: TouchScreen
    let bounds: CGRect
    let corner: Double
    let menu: CGRect

    init(_ screen: TouchScreen) {
        self.screen = screen
        bounds = screen.bounds
        corner = 62 * screen.scale
        menu = CGRect(x: Double(bounds.maxX) - 60, y: Double(bounds.minY) + 12, width: 44, height: 44)
            .insetBy(dx: -4, dy: -4)
    }

    func allows(_ control: TouchControl) -> Bool {
        let frame = control.frame(on: screen)
        // A button or a stick is drawn round; a trigger's or a d-pad's frame is taken whole.
        let drawnRound = control.kind == .button || control.kind == .stick
        return insideCorners(frame, rounding: drawnRound ? Double(min(frame.width, frame.height)) / 2 : 0)
            && !overlapping(frame, menu)
    }

    // A shape is inside when its core, the frame less its rounding, is inside the screen's outline drawn in by that
    // rounding and 3 points more.
    private func insideCorners(_ frame: CGRect, rounding: Double) -> Bool {
        let inward = rounding + 3, curve = max(corner - inward, 0)
        let left = Double(bounds.minX) + inward + curve, right = Double(bounds.maxX) - inward - curve
        let top = Double(bounds.minY) + inward + curve, bottom = Double(bounds.maxY) - inward - curve
        let xs = [Double(frame.minX) + rounding, Double(frame.maxX) - rounding]
        let ys = [Double(frame.minY) + rounding, Double(frame.maxY) - rounding]
        return xs.allSatisfy { x in
            ys.allSatisfy { y in
                let dx = max(left - x, 0, x - right), dy = max(top - y, 0, y - bottom)
                return dx * dx + dy * dy <= curve * curve + 1e-9
            }
        }
    }

    private func overlapping(_ a: CGRect, _ b: CGRect) -> Bool {
        a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
    }
}

// Which layout is changed or used: a default for a family of games, or a game's own.
enum TouchLayoutScope: Hashable {
    case family(TouchFamily)
    case game(UInt32)
}

// Every layout the player kept: the two defaults once changed, and the games that have their own. A game without its
// own uses its family's default; a default never changed is MetalDeck's, which depends on the screen. A game's family
// is Steam's rule for it unless the player chose the other.
struct TouchLayouts: Equatable {
    private(set) var families: [String: TouchLayout] = [:]
    private(set) var games: [String: TouchLayout] = [:]
    private(set) var gameFamilies: [String: TouchFamily] = [:]
    // Version 1, from build 209, kept points from the safe area's edges; version 2, from build 213, points from the
    // screen's; version 3 the iPhone 16 Pro's units from the screen's.
    private(set) var version = 3

    var upgradeNeeded: Bool { version < 3 }

    // An earlier file's layouts in version 3's units, on the screen they were made on: each control stays where it
    // was, as large.
    func upgraded(on screen: TouchScreen) -> TouchLayouts {
        guard upgradeNeeded else { return self }
        let fromSafeArea = version < 2
        func convert(_ layout: TouchLayout) -> TouchLayout {
            TouchLayout(controls: layout.controls.map { control in
                var moved = control
                if fromSafeArea { moved.place = control.place.outside(screen.insets, scale: 1) }
                return moved.unscaled(screen.scale)
            })
        }
        var layouts = self
        layouts.families = families.mapValues(convert)
        layouts.games = games.mapValues(convert)
        layouts.version = 3
        return layouts
    }

    func saved(_ scope: TouchLayoutScope) -> TouchLayout? {
        switch scope {
        case .family(let family): return families[family.rawValue]
        case .game(let appid): return games[String(appid)]
        }
    }

    // The family's default as it is now, on this screen.
    func layout(for family: TouchFamily, on screen: TouchScreen) -> TouchLayout {
        families[family.rawValue] ?? .builtIn(family, on: screen)
    }

    // What a game plays with, and where that comes from.
    func inUse(game appid: UInt32?, family: TouchFamily, on screen: TouchScreen)
        -> (layout: TouchLayout, scope: TouchLayoutScope) {
        if let appid, let own = games[String(appid)] { return (own, .game(appid)) }
        return (layout(for: family, on: screen), .family(family))
    }

    // What editing the scope starts from: a game without its own starts from its family's default.
    func editing(_ scope: TouchLayoutScope, family: TouchFamily, on screen: TouchScreen) -> TouchLayout {
        switch scope {
        case .family(let family): return layout(for: family, on: screen)
        case .game(let appid): return games[String(appid)] ?? layout(for: family, on: screen)
        }
    }

    mutating func save(_ layout: TouchLayout, for scope: TouchLayoutScope) {
        switch scope {
        case .family(let family): families[family.rawValue] = layout
        case .game(let appid): games[String(appid)] = layout
        }
    }

    // A game goes back to its family's default; a default goes back to MetalDeck's.
    mutating func reset(_ scope: TouchLayoutScope) {
        switch scope {
        case .family(let family): families[family.rawValue] = nil
        case .game(let appid): games[String(appid)] = nil
        }
    }

    func family(of appid: UInt32, steam: TouchFamily) -> TouchFamily {
        gameFamilies[String(appid)] ?? steam
    }

    // Steam's family chosen again is no choice: the game follows Steam's rule once more.
    mutating func choose(_ family: TouchFamily, for appid: UInt32, steam: TouchFamily) {
        gameFamilies[String(appid)] = family == steam ? nil : family
    }

    var ownLayouts: Int { games.count }

    static func read(_ url: URL) -> TouchLayouts {
        guard let data = try? Data(contentsOf: url),
              let layouts = try? JSONDecoder().decode(TouchLayouts.self, from: data) else { return TouchLayouts() }
        return layouts
    }

    func write(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

extension TouchLayouts: Codable {
    private enum CodingKeys: String, CodingKey { case version, families, games, gameFamilies }

    // Games' families came after the layouts: a file without them, or with ones this MetalDeck can't read, keeps its
    // layouts.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        families = (try c.decodeIfPresent([String: Lenient<TouchLayout>].self, forKey: .families) ?? [:])
            .compactMapValues(\.value)
            .filter { TouchFamily(rawValue: $0.key) != nil }
        games = (try c.decodeIfPresent([String: Lenient<TouchLayout>].self, forKey: .games) ?? [:])
            .compactMapValues(\.value)
            .filter { UInt32($0.key) != nil }
        gameFamilies = ((try? c.decodeIfPresent([String: Lenient<TouchFamily>].self, forKey: .gameFamilies)) ?? [:])
            .compactMapValues(\.value)
            .filter { UInt32($0.key) != nil }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(families, forKey: .families)
        try c.encode(games, forKey: .games)
        try c.encode(gameFamilies, forKey: .gameFamilies)
    }
}
