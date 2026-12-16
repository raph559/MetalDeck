import UIKit

// The on-screen controls over the game. A finger that lands on a control drives it; every other finger falls through
// to the game's screen, where touch is the mouse. What the controls hold goes to the guest as soon as it changes.
final class TouchControlsView: UIView {
    var haptics = true
    // The screen's size or safe area changed (a turn, a window resized): MetalDeck's own layouts follow it.
    var screenChanged: (() -> Void)?
    // A control on the keyboard was pressed: it opens or closes.
    var keyboardToggled: (() -> Void)?
    // The X screen's pixels in a point, for a swipe on the mouse.
    var xPixelsPerPoint: (() -> Double)?
    // A line for the log: a game's first touch on a swipe stick, and its touches in all when it ends.
    var note: ((String) -> Void)?
    // A tap on a floating or swipe stick's area, meant for the game: the screen under the controls takes it.
    var passTap: ((UITouch, UIEvent?) -> Void)?
    // Whether such a tap clicks where the pointer is instead of at the finger (tapClicksInPlace).
    var tapsInPlace: (() -> Bool)?
    // A finger came to hold a control, or the last one lifted.
    var holdingChanged: ((Bool) -> Void)?
    private var holding = false
    private(set) var layout = TouchLayout(controls: [])
    // The view's bounds and safe area, and the scale the controls take on them.
    private(set) var screen = TouchScreen(bounds: .zero)
    private var views: [Int: TouchControlView] = [:]
    private var holds: [ObjectIdentifier: Hold] = [:]
    private var armsHeld: [Int: Arms] = [:]
    private var taps: [Int: DoubleTap] = [:]
    private var clicking: Set<Int> = []
    private var sent = TouchFrame()
    private var padSent = false
    // Counts releaseAll, which a Guide sent can run from inside send by opening the menu.
    private var releases = 0
    private var carry = MotionCarry()
    private var swipes: [Int: SwipeTracker] = [:]
    private var swipeStarts: [Int: TimeInterval] = [:]
    private var swipeCarry = MotionCarry()
    private var swipeTally = SwipeTally()
    private var zoneTouches: [Int: ZoneTouch] = [:]
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private let impact = UIImpactFeedbackGenerator(style: .light)
    private let selection = UISelectionFeedbackGenerator()

    private struct Hold {
        var control: Int
        var location: CGPoint
        // A stick's middle for this finger: the stick's own when it is fixed, where the finger landed when it floats.
        var origin: CGPoint
    }

    // A finger this close outside a control still lands on it.
    static let margin = 8.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ layout: TouchLayout) {
        flushSwipes()
        releaseAll()
        self.layout = layout
        for view in views.values { view.removeFromSuperview() }
        views = [:]
        for control in layout.controls {
            let view = TouchControlView(control: control)
            views[control.id] = view
            addSubview(view)
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let now = TouchScreen(bounds: bounds, insets: TouchInsets(safeAreaInsets))
        let changed = now != screen
        screen = now
        for control in layout.controls {
            guard let view = views[control.id] else { continue }
            let frame = control.frame(on: screen)
            let center = keptOnScreen(CGPoint(x: frame.midX, y: frame.midY), size: frame.size, bounds: bounds)
            view.scale = screen.scale
            view.bounds = CGRect(origin: .zero, size: frame.size)
            view.center = center
        }
        let others = layout.controls.filter { !$0.hasArea }.compactMap { views[$0.id].map(resting) }
        for control in layout.controls where control.hasArea && !control.swipes {
            guard let view = views[control.id] else { continue }
            let center = restingCenter(in: resting(view), radius: control.stickSize * screen.scale / 2, clearOf: others)
            view.restingOrigin = convert(center, to: view)
        }
        if changed { screenChanged?() }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    func prepareHaptics() {
        impact.prepare()
        selection.prepare()
    }

    // Only a control takes a finger; the game's screen under the view gets the rest.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        control(at: point) != nil
    }

    // A control's place without the shrink of a press.
    private func resting(_ view: UIView) -> CGRect {
        CGRect(x: view.center.x - view.bounds.width / 2, y: view.center.y - view.bounds.height / 2,
               width: view.bounds.width, height: view.bounds.height)
    }

    // The control under a point; the last one added is drawn over the others.
    private func control(at point: CGPoint) -> TouchControl? {
        touchedControl(layout.controls.compactMap { control in views[control.id].map { (control, resting($0)) } },
                       at: point, margin: Self.margin)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let point = touch.location(in: self)
            guard let control = control(at: point), let view = views[control.id] else { continue }
            if control.kind == .stick {
                // A stick follows one finger; another landing on it does nothing.
                guard !holds.values.contains(where: { $0.control == control.id }) else { continue }
                let origin = control.hasArea ? point : view.center
                holds[ObjectIdentifier(touch)] = Hold(control: control.id, location: point, origin: origin)
                if control.hasArea {
                    zoneTouches[control.id, default: ZoneTouch()].down(at: point, time: touch.timestamp)
                    // A finger that stays put is the stick's once the tap time is over: a double tap's click starts.
                    DispatchQueue.main.asyncAfter(deadline: .now() + DoubleTap.tapLength + 0.01) { [weak self] in
                        self?.settleZones()
                    }
                } else {
                    if taps[control.id, default: DoubleTap()].down(at: touch.timestamp) { clicking.insert(control.id) }
                    tap(0.45)
                }
                if control.swipes {
                    swipes[control.id, default: SwipeTracker()].begin(at: point, time: touch.timestamp)
                    swipeStarts[control.id] = touch.timestamp
                }
            } else {
                holds[ObjectIdentifier(touch)] = Hold(control: control.id, location: point, origin: view.center)
                if control.kind != .dpad { tap(0.7) }
            }
        }
        refresh()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard var hold = holds[ObjectIdentifier(touch)] else { continue }
            let previous = hold.location
            hold.location = touch.location(in: self)
            if let control = layout.control(hold.control), control.hasArea {
                zoneTouches[control.id]?.update(to: hold.location, time: touch.timestamp)
                if control.swipes { swipe(control, from: previous, to: hold.location, time: touch.timestamp) }
            }
            // A finger sliding from one button onto another presses that one instead.
            if layout.control(hold.control)?.kind == .button, let other = control(at: hold.location),
               other.kind == .button, other.id != hold.control {
                hold.control = other.id
                tap(0.7)
            }
            holds[ObjectIdentifier(touch)] = hold
        }
        refresh()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        end(touches, event: event, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        end(touches, event: event, cancelled: true)
    }

    private func end(_ touches: Set<UITouch>, event: UIEvent?, cancelled: Bool) {
        for touch in touches {
            guard let hold = holds.removeValue(forKey: ObjectIdentifier(touch)),
                  let control = layout.control(hold.control), control.kind == .stick else { continue }
            clicking.remove(hold.control)
            armsHeld[hold.control] = nil
            var tapped = false
            if !control.hasArea {
                taps[hold.control]?.up(at: touch.timestamp)
            } else if cancelled {
                zoneTouches[hold.control] = nil
            } else if zoneTouches[hold.control]?.up(at: touch.location(in: self), time: touch.timestamp) == true {
                tapped = true
                if tapsInPlace?() == true { clickInPlace() } else { passTap?(touch, event) }
            }
            guard control.swipes else { continue }
            swipes[hold.control] = nil
            swipeCarry.reset()
            let seconds = touch.timestamp - (swipeStarts.removeValue(forKey: hold.control) ?? touch.timestamp)
            if !tapped {
                if swipeTally.begin(control.target) {
                    note?("swipe stick on the \(control.target.title.lowercased()): first touch of the game")
                }
                swipeTally.end(control.target, seconds: seconds)
            }
        }
        refresh()
    }

    // The left button pressed and let go where the pointer is; a button the controls hold already stays held.
    private func clickInPlace() {
        guard !sent.mouse.contains(.left) else { return }
        MDTouchMouseButton(MouseButton.left.number, true)
        DispatchQueue.main.asyncAfter(deadline: .now() + inPlaceClickLength) { [weak self] in
            guard let self, !self.sent.mouse.contains(.left) else { return }
            MDTouchMouseButton(MouseButton.left.number, false)
        }
    }

    // The fingers on stick areas, as time passes: one held past the tap time is the stick's.
    private func settleZones() {
        let now = CACurrentMediaTime()
        for hold in holds.values where layout.control(hold.control)?.hasArea == true {
            zoneTouches[hold.control]?.update(to: hold.location, time: now)
        }
        refresh()
    }

    // The game ended or the layout changed: its swipe touches go to the log.
    func flushSwipes() {
        for line in swipeTally.flush() { note?(line) }
    }

    // Everything let go: the controls hide, a menu opens, a controller connects, MetalDeck leaves the screen.
    func releaseAll() {
        releases += 1
        holds = [:]
        clicking = []
        armsHeld = [:]
        taps = [:]
        zoneTouches = [:]
        swipes = [:]
        swipeStarts = [:]
        swipeCarry.reset()
        refresh()
        for view in views.values { view.reset() }
    }

    // After the engine let the on-screen controller go: what the controls still hold goes again, the wheel's steps and
    // the keyboard aside.
    func resend() {
        let events = touchEvents(from: TouchFrame(), to: sent).filter { event in
            if case .mouse(let button, _) = event { return !button.isWheel }
            return event != .keyboard
        }
        send(events)
    }

    // The controls are gone: the guest's controller is no longer theirs.
    func detach() {
        releaseAll()
        if padSent {
            MDTouchSetPad(nil)
            padSent = false
        }
    }

    private func tap(_ intensity: CGFloat) {
        guard haptics else { return }
        impact.impactOccurred(intensity: intensity)
    }

    // The guest's state from every finger on the controls, sent as it changes, and drawn.
    private func refresh() {
        var frame = TouchFrame()
        for control in layout.controls {
            guard let view = views[control.id] else { continue }
            let fingers = holds.values.filter { $0.control == control.id }
            switch control.kind {
            case .button:
                if !fingers.isEmpty { frame.press(control.outputs) }
                view.show(pressed: !fingers.isEmpty)
            case .trigger:
                let top = Double(resting(view).minY)
                let travel = control.travel * screen.scale
                let pull = fingers.map { triggerPull(depth: Double($0.location.y) - top, travel: travel) }.max()
                if let pull {
                    let analog = control.analogTrigger
                    if let analog { frame.pull(analog, triggerValue(pull)) }
                    if pull >= triggerPressPull { frame.press(control.outputs.filter { $0 != analog.map(TouchOutput.pad) }) }
                }
                view.show(pressed: pull != nil)
                view.show(pull: pull ?? 0)
            case .dpad:
                let arms = fingers.reduce(Arms()) { held, finger in
                    held.union(dpadArms(dx: Double(finger.location.x - finger.origin.x),
                                        dy: Double(finger.location.y - finger.origin.y),
                                        radius: Double(resting(view).width) / 2))
                }
                if arms != armsHeld[control.id] ?? Arms() {
                    if !arms.isEmpty && haptics { selection.selectionChanged() }
                    armsHeld[control.id] = arms
                }
                frame.press(arms: arms, outputs: control.arms)
                view.show(arms: arms)
            case .stick:
                guard let finger = fingers.first else {
                    view.showStick(origin: nil, offset: .zero, clicked: false)
                    continue
                }
                drive(control, finger: finger, view: view, frame: &frame)
            }
        }
        let events = touchEvents(from: sent, to: frame)
        sent = frame
        send(events)
        follow(sent.moving || swipeHeld)
        if holds.isEmpty == holding {
            holding = !holds.isEmpty
            holdingChanged?(holding)
        }
    }

    // A swipe stick on the controller's sticks, held: it is driven at the display's rate, so it centres as the finger
    // stops.
    private var swipeHeld: Bool {
        holds.values.contains { hold in layout.control(hold.control).map { $0.swipes && $0.target != .mouse } ?? false }
    }

    // A swipe stick's finger moved: a stick's tracker takes the sample for the next refresh; the mouse follows the
    // finger at once, once the touch is no tap.
    private func swipe(_ control: TouchControl, from previous: CGPoint, to point: CGPoint, time: TimeInterval) {
        guard control.target == .mouse else {
            swipes[control.id]?.move(to: point, time: time)
            return
        }
        guard zoneTouches[control.id]?.stick == true else { return }
        let motion = swipeMouseMotion(dx: Double(point.x - previous.x), dy: Double(point.y - previous.y),
                                      pixelsPerPoint: xPixelsPerPoint?() ?? 1, speed: control.speed)
        let step = swipeCarry.move(dx: motion.x, dy: motion.y)
        MDTouchMouseMotion(step.dx, step.dy)
    }

    private func drive(_ control: TouchControl, finger: Hold, view: TouchControlView, frame: inout TouchFrame) {
        // A finger on a stick's area that may still be a tap for the game moves nothing.
        let zone = control.hasArea ? zoneTouches[control.id] : nil
        let live = zone?.stick ?? true
        // Nor does it show: a tap is a click and nothing else, so the stick stays at rest until the finger is its.
        guard live else {
            view.showStick(origin: nil, offset: .zero, clicked: false)
            return
        }
        let clicked = zone?.clicking ?? clicking.contains(control.id)
        if control.swipes {
            if live, control.target != .mouse, let tracker = swipes[control.id] {
                let tilt = tracker.deflection(at: CACurrentMediaTime(), speed: control.speed)
                frame.move(control.target, x: tilt.x, y: tilt.y)
            }
            if clicked { frame.press(control.outputs) }
            view.showStick(origin: convert(finger.location, to: view), offset: .zero, clicked: clicked)
            return
        }
        let radius = control.hasArea ? control.stickSize * screen.scale / 2 : Double(resting(view).width) / 2
        let dx = Double(finger.location.x - finger.origin.x), dy = Double(finger.location.y - finger.origin.y)
        let position = stickPosition(dx: dx, dy: dy, radius: radius, deadZone: control.deadZone)
        if position.x != 0 || position.y != 0 { taps[control.id]?.move() }
        if live {
            switch control.target {
            case .leftStick, .rightStick:
                frame.move(control.target, x: position.x, y: position.y)
            case .dpad, .keys:
                let arms = stickArms(x: position.x, y: position.y, held: armsHeld[control.id] ?? Arms())
                armsHeld[control.id] = arms
                let outputs: [[TouchOutput]] = control.target == .dpad
                    ? [[.pad(.up)], [.pad(.down)], [.pad(.left)], [.pad(.right)]]
                    : control.keys.map { [.key($0)] }
                frame.press(arms: arms, outputs: outputs)
            case .mouse:
                let velocity = mouseVelocity(x: position.x, y: position.y, speed: control.speed)
                frame.moveMouse(x: velocity.x, y: velocity.y)
            }
        }
        if clicked { frame.press(control.outputs) }
        let origin = convert(finger.origin, to: view)
        view.showStick(origin: control.hasArea ? origin : CGPoint(x: view.bounds.midX, y: view.bounds.midY),
                       offset: CGPoint(x: dx, y: dy), clicked: clicked)
    }

    // The engine runs the guide handler inside MDTouchSetPad: a Guide let go can open the menu, which lets everything go
    // before this returns; what was left to send is then out of date.
    private func send(_ events: [TouchEvent]) {
        let round = releases
        for event in events {
            guard releases == round else { return }
            switch event {
            case .pad(let pad):
                var state = MDTouchPad(buttons: pad.buttons, lx: pad.lx, ly: pad.ly, rx: pad.rx, ry: pad.ry, lt: pad.lt,
                                       rt: pad.rt, hatX: pad.hatX, hatY: pad.hatY)
                padSent = true
                MDTouchSetPad(&state)
            case .key(let keysym, let down):
                MDTouchKey(keysym, down)
            case .mouse(let button, let down):
                MDTouchMouseButton(button.number, down)
            case .keyboard:
                keyboardToggled?()
            }
        }
    }

    // A stick on the mouse moves it at the display's rate while it is off its middle, and a swipe stick held on the
    // controller's sticks is driven at that rate.
    private func follow(_ moving: Bool) {
        if moving, link == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
            lastTick = 0
        } else if !moving, let link {
            link.invalidate()
            self.link = nil
            carry.reset()
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let seconds = lastTick == 0 ? link.duration : min(link.timestamp - lastTick, 0.05)
        lastTick = link.timestamp
        if swipeHeld { settleZones() }
        let step = carry.step(vx: sent.motionX, vy: sent.motionY, seconds: seconds)
        MDTouchMouseMotion(step.dx, step.dy)
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { follow(false) }
    }
}
