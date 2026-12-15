import Foundation

private var checks = 0
private var failures = 0

private func check(_ passed: Bool, _ name: String, line: Int = #line) {
    checks += 1
    if !passed {
        failures += 1
        print("FAIL controls/main.swift:\(line) \(name)")
    }
}

private let phone = TouchScreen(bounds: CGRect(x: 0, y: 0, width: 874, height: 402),
                               insets: TouchInsets(left: 62, bottom: 21, right: 62))
private let tablet = TouchScreen(bounds: CGRect(x: 0, y: 0, width: 1180, height: 820),
                                insets: TouchInsets(top: 24, bottom: 20))
private let window = TouchScreen(bounds: CGRect(x: 15, y: 30, width: 800, height: 600))
private let compact = TouchScreen(bounds: CGRect(x: 0, y: 0, width: 667, height: 375))

private func checkScreens() {
    for screen in [compact, phone, window, tablet] {
        let bounds = screen.bounds
        let curtain = curtainFrames(width: bounds.width, height: bounds.height)
        for box in [curtain.logo, curtain.name] {
            check(box.x >= 0 && box.y >= 0 && box.y + box.height <= bounds.height &&
                  abs(2 * box.x + box.width - bounds.width) < 0.001, "launch art at \(bounds.size)")
        }
        for family in TouchFamily.allCases {
            let label = "\(family) at \(bounds.size)"
            let controls = TouchLayout.builtIn(family, on: screen).controls
            let targets = controls.map { (control: $0, frame: $0.frame(on: screen)) }
            let menu = CGRect(x: bounds.maxX - 60, y: bounds.minY + 12, width: 44, height: 44)
            check(!targets.isEmpty && targets.allSatisfy { bounds.contains($0.frame) && !$0.frame.intersects(menu) },
                  "controls inside the screen and clear of the menu for \(label)")
            check(targets.allSatisfy { control, frame in
                let center = CGPoint(x: frame.midX, y: frame.midY)
                return touchedControl(targets, at: center, margin: 0)?.id == control.id
            }, "each control owns its centre for \(label)")
            let outputs = controls.flatMap(\.outputs)
            let action: TouchOutput = family == .controller ? .pad(.a) : .key(0x20)
            let start: TouchOutput = family == .controller ? .pad(.start) : .key(0xff1b)
            check([action, start, .pad(.guide)].allSatisfy(outputs.contains), "primary actions for \(label)")
            guard let dpad = controls.first(where: { $0.kind == .dpad }) else {
                check(false, "missing directional pad for \(label)")
                continue
            }
            var frame = TouchFrame()
            let radius = dpad.frame(on: screen).width / 2
            frame.press(arms: dpadArms(dx: radius / 2, dy: -radius / 2, radius: radius), outputs: dpad.arms)
            let diagonal = family == .controller
                ? frame.pad == PadSnapshot(hatX: 1, hatY: -1) && frame.keys.isEmpty
                : frame.keys == [0xff52, 0xff53] && frame.pad == PadSnapshot()
            check(diagonal, "diagonal input for \(label)")
        }
    }
}

private func checkSavedLayout() throws {
    var layouts = TouchLayouts()
    layouts.choose(.controller, for: 1, steam: .keyboard)
    var custom = layouts.editing(.game(1), family: .controller, on: phone)
    guard var button = custom.controls.first(where: { $0.outputs == [.pad(.a)] }) else {
        return check(false, "missing primary button")
    }
    button.outputs = [.key(0xffe3), .key(0x73)]
    custom.update(button)
    layouts.save(custom, for: .game(1))
    let restored = try JSONDecoder().decode(TouchLayouts.self, from: JSONEncoder().encode(layouts))
    let family = restored.family(of: 1, steam: .keyboard)
    check(family == .controller && guestPadOffered(steam: .keyboard, chosen: family), "controller override")
    check(restored.inUse(game: 2, family: .controller, on: tablet).layout == .builtIn(.controller, on: tablet),
          "overrides stay local to the selected game")
    let initial = button.frame(on: phone)
    for screen in [tablet, window, phone] {
        let layout = restored.inUse(game: 1, family: family, on: screen).layout
        let targets = layout.controls.map { (control: $0, frame: $0.frame(on: screen)) }
        let scale = screen.scale / phone.scale
        let tap = CGPoint(x: screen.bounds.maxX - (phone.bounds.maxX - initial.midX) * scale,
                          y: screen.bounds.maxY - (phone.bounds.maxY - initial.midY) * scale)
        check(touchedControl(targets, at: tap, margin: 0)?.outputs == button.outputs,
              "resized layout retains the mapped chord at \(screen.bounds.size)")
    }
}

private func checkControllerChanges() {
    let game = InputContext(screen: .game)
    var guide = GuidePress()
    guide.press(at: 0)
    check(guide.check(at: 0.6).map { guideAction(game, $0) } == .openQuick, "held Guide opens quick settings")
    check(guide.release(at: 0.7) == nil, "releasing a long press does not open a second menu")
    guide.press(at: 1)
    guide.cancel()
    check(guide.release(at: 1.1) == nil && !guide.held, "disconnect cancels the pending Guide press")
    guide.press(at: 2)
    check(guide.release(at: 2.1).map { guideAction(game, $0) } == .openMenu, "first press after reconnect")

    for mode in TouchControlsMode.allCases {
        let visible = [false, true, false].map {
            touchControlsShown(mode: mode, controllerConnected: $0, gameInFront: true, covered: false)
        }
        let expected = [mode != .off, mode == .on, mode != .off]
        check(visible == expected, "connect and disconnect in \(mode) mode")
        check(!touchControlsShown(mode: mode, controllerConnected: false, gameInFront: true, covered: true),
              "covered controls stay hidden in \(mode) mode")
    }
}

private func checkReleaseAndReentry() {
    var gate = GuestInputGate()
    var context = InputContext(screen: .game)
    check(gate.update(wanted: inputTarget(context) == .guest, buttonsHeld: false), "game accepts controller")
    var held = TouchFrame()
    held.press([.pad(.a), .key(0x20), .mouse(.left), .keyboard])
    held.move(.leftStick, x: -1, y: 0)
    held.pull(.rt, triggerValue(triggerPull(depth: 30, travel: 40)))
    held.pull(.rt, 80)
    let neutral = TouchFrame()
    let pressed: [TouchEvent] = [.pad(PadSnapshot(buttons: 1, lx: -32767, rt: 191)),
                                 .key(0x20, down: true), .mouse(.left, down: true), .keyboard]
    check(touchEvents(from: neutral, to: held) == pressed, "simultaneous key, pointer, trigger and stick")
    check(touchEvents(from: held, to: held).isEmpty, "no repeated presses or keyboard toggles")

    context.overlayOpen = true
    context.quickOpen = true
    check(inputTarget(context) == .quick && !gate.update(wanted: inputTarget(context) == .guest, buttonsHeld: true),
          "quick settings take controller focus")
    check(touchEvents(from: held, to: neutral) == [.key(0x20, down: false), .mouse(.left, down: false),
                                                 .pad(PadSnapshot())], "release every held input before re-entry")
    context.quickOpen = false
    check(inputTarget(context) == .ignore, "no button press during overlay dismissal")
    context.overlayOpen = false
    check(!gate.update(wanted: inputTarget(context) == .guest, buttonsHeld: true), "swallow the dismissing press")
    check(gate.update(wanted: inputTarget(context) == .guest, buttonsHeld: false), "restore focus after release")
    check(touchEvents(from: neutral, to: held) == pressed, "fresh press after re-entry")

    var chord = TouchFrame()
    chord.press([.key(0x20), .mouse(.right)])
    var overlap = chord
    overlap.press([.key(0x20), .pad(.b)])
    check(touchEvents(from: overlap, to: chord) == [.pad(PadSnapshot())], "shared key stays down")
    check(touchEvents(from: chord, to: neutral) == [.key(0x20, down: false), .mouse(.right, down: false)],
          "last contact releases shared key")
}

private func checkPointer() {
    for hz in [60, 120] {
        var carry = MotionCarry()
        let speed = mouseVelocity(x: 0.5, y: 0, speed: 1)
        let distance = (0..<hz).reduce(0) { total, _ in
            total + carry.step(vx: speed.x, vy: speed.y, seconds: 1 / Double(hz)).dx
        }
        check(abs(distance - 350) <= 1, "one second of mouse travel at \(hz) Hz")
    }
    var carry = MotionCarry()
    _ = carry.step(vx: 45, vy: -45, seconds: 1 / 60)
    carry.reset()
    let motion = carry.step(vx: 30, vy: -30, seconds: 1 / 60)
    check(motion == (0, 0), "release clears fractional movement")
}

private func checkModes() throws {
    func stick(_ extra: String) throws -> TouchControl {
        let json = #"{"id": 1, "kind": "stick", "place": {"h": "start", "x": 80, "v": "end", "y": 80}, "#
            + #""width": 200, "height": 160\#(extra)}"#
        return try JSONDecoder().decode(TouchControl.self, from: Data(json.utf8))
    }
    func written(_ control: TouchControl) throws -> String {
        String(decoding: try JSONEncoder().encode(control), as: UTF8.self)
    }
    check(try stick(#", "floating": true"#).mode == .floating, "a version 3 floating stick stays floating")
    check(try stick(#", "floating": false"#).mode == .fixed, "a version 3 fixed stick stays fixed")
    check(try stick("").mode == .fixed, "a stick that says nothing is fixed")
    check(try stick(#", "mode": "swipe", "floating": true"#).mode == .swipe, "a swipe stick reads back")
    check(try stick(#", "mode": "glide", "floating": true"#).mode == .floating,
          "an unknown mode falls back to the floating flag")
    var swipe = try stick(#", "mode": "swipe""#)
    let swipeText = try written(swipe)
    check(swipeText.contains(#""mode":"swipe""#) && swipeText.contains(#""floating":true"#),
          "a swipe stick is written as floating for a MetalDeck that has no swipe")
    let fixed = try stick("")
    check(try written(fixed).contains(#""floating":false"#), "a fixed stick is written as not floating")
    check(StickMode.allCases.map(\.title) == ["Fixed", "Floating", "Swipe"], "the modes' titles")

    check(swipe.hasArea && swipe.swipes, "a swipe stick on the left stick has an area and swipes")
    swipe.target = .mouse
    check(swipe.swipes, "a swipe stick on the mouse swipes")
    swipe.target = .keys
    check(swipe.hasArea && !swipe.swipes, "a swipe stick on keys floats")
    swipe.target = .dpad
    check(!swipe.swipes, "a swipe stick on the d-pad floats")
    check(!fixed.hasArea && !fixed.swipes, "a fixed stick has no area")
    var floating = fixed
    floating.mode = .floating
    check(floating.hasArea && !floating.swipes, "a floating stick has an area and doesn't swipe")
    var button = TouchControl(id: 2, kind: .button, place: TouchPlacement(h: .end, x: 80, v: .end, y: 80),
                              width: 54, height: 54)
    button.mode = .swipe
    check(!button.hasArea && !button.swipes, "only a stick has an area")

    let layout = TouchLayout(controls: [fixed, floating, swipe, button])
    let back = try JSONDecoder().decode(TouchLayout.self, from: JSONEncoder().encode(layout))
    check(back == layout, "a layout of every mode reads back as written")
}

private func checkSwipe() {
    func near(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Bool {
        abs(a.x - b.x) <= 0.001 && abs(a.y - b.y) <= 0.001
    }
    func swipe(to point: CGPoint) -> SwipeTracker {
        var tracker = SwipeTracker()
        tracker.begin(at: .zero, time: 0)
        tracker.move(to: point, time: 0.05)
        return tracker
    }
    check(SwipeTracker.start > 8689.0 / 32767, "a moving finger tilts the stick past XInput's right stick dead zone")
    check(near(swipe(to: CGPoint(x: 10, y: 0)).deflection(at: 0.05, speed: 1), (0.27 + 0.73 * 200 / 900, 0)),
          "a slow swipe tilts the stick a little, past games' dead zones")
    check(near(swipe(to: CGPoint(x: 60, y: 0)).deflection(at: 0.05, speed: 1), (1, 0)),
          "a swipe faster than 900 points a second tilts it all the way")
    let tilt = swipe(to: CGPoint(x: 30, y: -30)).deflection(at: 0.05, speed: 1)
    check(tilt.x > 0 && abs(tilt.x + tilt.y) < 1e-9 && tilt.x * tilt.x + tilt.y * tilt.y <= 1 + 1e-9,
          "a diagonal swipe keeps its direction")
    let quick = swipe(to: CGPoint(x: 0, y: 22.5))
    check(near(quick.deflection(at: 0.05, speed: 2), (0, 1)), "at speed 2 the full tilt comes at 450 points a second")
    check(near(quick.deflection(at: 0.05, speed: 1), (0, 0.635)), "at speed 1 that swipe tilts it part way")

    var stopping = SwipeTracker()
    stopping.begin(at: .zero, time: 0)
    for step in 1...10 { stopping.move(to: CGPoint(x: Double(step) * 5, y: 0), time: Double(step) * 0.01) }
    check(stopping.deflection(at: 0.12, speed: 1).x > 0, "still tilted 20 ms after the finger stops")
    check(near(stopping.deflection(at: 0.15, speed: 1), (0, 0)), "centred 50 ms after the finger stops")

    var resting = SwipeTracker()
    resting.begin(at: CGPoint(x: 100, y: 100), time: 0)
    for step in 1...20 {
        resting.move(to: CGPoint(x: 100 + (step % 2 == 0 ? 0.3 : -0.3), y: 100), time: Double(step) * 0.008)
    }
    check(near(resting.deflection(at: 0.16, speed: 1), (0, 0)), "a resting thumb's tremor leaves it centred")

    var ordered = SwipeTracker()
    ordered.begin(at: .zero, time: 1)
    ordered.move(to: CGPoint(x: 100, y: 0), time: 1)
    ordered.move(to: CGPoint(x: 100, y: 0), time: 0.9)
    check(near(ordered.deflection(at: 1, speed: 1), (0, 0)), "samples out of order or at the same time are left out")

    var lifted = swipe(to: CGPoint(x: 60, y: 0))
    lifted.end()
    check(near(lifted.deflection(at: 0.05, speed: 1), (0, 0)), "lifting the finger centres it at once")
    lifted.begin(at: CGPoint(x: 500, y: 0), time: 0.06)
    check(near(lifted.deflection(at: 0.06, speed: 1), (0, 0)), "a new touch doesn't remember the last")

    let motion = swipeMouseMotion(dx: 10, dy: -5, pixelsPerPoint: 2, speed: 1.5)
    check(motion.x == 30 && motion.y == -15, "a swipe moves the mouse the finger's points in X pixels, times its speed")
    let phoneSize = CGSize(width: 874, height: 402)
    check(pixelsPerPoint(xScreen: .zero, shown: phoneSize) == 1
          && pixelsPerPoint(xScreen: CGSize(width: 1748, height: 804), shown: .zero) == 1,
          "a point is a pixel until the game's first frame")
    check(pixelsPerPoint(xScreen: CGSize(width: 1748, height: 804), shown: phoneSize) == 2,
          "the X screen's pixels in a point of the screen showing it")
    check(pixelsPerPoint(xScreen: CGSize(width: 1280, height: 800), shown: phoneSize) == 800.0 / 402,
          "an X screen of another shape takes the larger share")

    var carry = MotionCarry()
    var steps: [(dx: Int32, dy: Int32)] = []
    for _ in 0..<8 { steps.append(carry.move(dx: 0.25, dy: -0.5)) }
    check(steps.map(\.dx) == [0, 0, 0, 1, 0, 0, 0, 1] && steps.map(\.dy).reduce(0, +) == -4
          && carry.move(dx: 0, dy: 0) == (0, 0), "a swipe's fractions of a pixel add up, none lost")
}

private func checkSwipeTally() {
    var tally = SwipeTally()
    check(tally.flush().isEmpty, "a game without swipes logs nothing")
    check(tally.begin(.rightStick), "the game's first swipe on the right stick is logged")
    tally.end(.rightStick, seconds: 0.5)
    check(!tally.begin(.rightStick), "the next swipes on it aren't")
    tally.end(.rightStick, seconds: 1)
    check(tally.begin(.mouse), "the first swipe on another target is")
    tally.end(.mouse, seconds: 0.4)
    check(tally.flush() == ["swipe stick on the right stick: 2 touches, 1.5 s in all",
                            "swipe stick on the mouse: 1 touch, 0.4 s in all"],
          "when the game ends, one line per target with its touches and their time")
    check(tally.flush().isEmpty && tally.begin(.rightStick), "the next game counts from nothing")
}

private func checkZoneTouch() {
    var tap = ZoneTouch()
    tap.down(at: CGPoint(x: 100, y: 100), time: 0, slop: 10)
    tap.update(to: CGPoint(x: 104, y: 103), time: 0.1)
    check(!tap.stick, "a finger within the slop and the tap time may be a tap: the stick sends nothing")
    check(tap.up(at: CGPoint(x: 104, y: 103), time: 0.2), "a short touch that stays put is a tap for the game")

    var drag = ZoneTouch()
    drag.down(at: .zero, time: 0, slop: 10)
    drag.update(to: CGPoint(x: 12, y: 0), time: 0.05)
    check(drag.stick && !drag.clicking, "a finger past the slop is the stick's at once")
    check(!drag.up(at: CGPoint(x: 12, y: 0), time: 0.1), "a drag is no tap")
    var flick = ZoneTouch()
    flick.down(at: .zero, time: 0, slop: 10)
    check(!flick.up(at: CGPoint(x: 0, y: 15), time: 0.1), "a quick flick past the slop is no tap")
    var held = ZoneTouch()
    held.down(at: .zero, time: 0, slop: 10)
    held.update(to: .zero, time: 0.3)
    check(held.stick && !held.up(at: .zero, time: 0.4), "a finger held past the tap time is the stick's, no tap")

    var double = ZoneTouch()
    double.down(at: .zero, time: 0, slop: 10)
    check(double.up(at: .zero, time: 0.1), "the first tap of a double tap goes to the game")
    double.down(at: .zero, time: 0.3, slop: 10)
    check(!double.clicking, "the second touch doesn't click while it could still be a tap")
    double.update(to: .zero, time: 0.6)
    check(double.stick && double.clicking, "the second touch, held, presses the stick's click")
    check(!double.up(at: .zero, time: 1), "and is no tap when it lifts")
    var moved = ZoneTouch()
    moved.down(at: .zero, time: 0, slop: 10)
    _ = moved.up(at: .zero, time: 0.1)
    moved.down(at: .zero, time: 0.2, slop: 10)
    moved.update(to: CGPoint(x: 20, y: 0), time: 0.25)
    check(moved.clicking, "the second touch moving the stick holds its click at once")

    var twice = ZoneTouch()
    twice.down(at: .zero, time: 0, slop: 10)
    _ = twice.up(at: .zero, time: 0.1)
    twice.down(at: .zero, time: 0.2, slop: 10)
    check(twice.up(at: .zero, time: 0.3) && !twice.clicking, "a quick second tap is a tap too: a double click in the game")
    var late = ZoneTouch()
    late.down(at: .zero, time: 0, slop: 10)
    _ = late.up(at: .zero, time: 0.1)
    late.down(at: .zero, time: 0.5, slop: 10)
    late.update(to: .zero, time: 0.9)
    check(late.stick && !late.clicking, "a touch landing long after a tap is no double tap")
    var afterDrag = ZoneTouch()
    afterDrag.down(at: .zero, time: 0, slop: 10)
    _ = afterDrag.up(at: CGPoint(x: 30, y: 0), time: 0.1)
    afterDrag.down(at: .zero, time: 0.2, slop: 10)
    afterDrag.update(to: .zero, time: 0.6)
    check(!afterDrag.clicking, "after a drag, the next touch is no double tap")

    var floating = TouchControl(id: 1, kind: .stick, place: TouchPlacement(h: .start, x: 150, v: .end, y: 150),
                                width: 300, height: 300)
    floating.mode = .floating
    check(zoneTapSlop(floating, scale: 1) == 6, "a tap on a floating stick stays within its dead zone")
    floating.deadZone = 0
    check(zoneTapSlop(floating, scale: 1) == 4, "even a stick without a dead zone lets a tap shake a little")
    var swiping = floating
    swiping.mode = .swipe
    swiping.target = .rightStick
    check(zoneTapSlop(swiping, scale: 1.25) == 10, "a tap on a swipe stick stays within 10 points")
}

private func checkRouting() {
    let place = TouchPlacement(h: .start, x: 150, v: .end, y: 150)
    var zone = TouchControl(id: 1, kind: .stick, place: place, width: 300, height: 300)
    zone.mode = .floating
    var button = TouchControl(id: 2, kind: .button, place: place, width: 54, height: 54)
    button.outputs = [.pad(.a)]
    let area = zone.frame(on: phone), key = button.frame(on: phone)
    let drawn = [(control: button, frame: key), (control: zone, frame: area)]
    check(touchedControl(drawn, at: CGPoint(x: key.midX, y: key.midY), margin: 8)?.id == 2,
          "a button in a zone drawn over it takes the finger")
    check(touchedControl(drawn, at: CGPoint(x: key.maxX + 6, y: key.midY), margin: 8)?.id == 2,
          "a finger just off the button, within its margin, is still the button's")
    check(touchedControl(drawn, at: CGPoint(x: area.minX + 10, y: area.minY + 10), margin: 8)?.id == 1,
          "the zone takes a finger off every other control")
    var swipe = zone
    swipe.id = 3
    swipe.mode = .swipe
    check(touchedControl([(control: zone, frame: area), (control: swipe, frame: area)],
                         at: CGPoint(x: area.minX + 10, y: area.minY + 10), margin: 8)?.id == 3,
          "of two zones over each other the one on top takes the finger")
}

private func checkZones() {
    func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.001 && abs(a.minY - b.minY) < 0.001 && abs(a.width - b.width) < 0.001
            && abs(a.height - b.height) < 0.001
    }
    for screen in [compact, phone, window, tablet] {
        let bounds = screen.bounds, scale = screen.scale
        for family in TouchFamily.allCases {
            let label = "\(family) at \(bounds.size)"
            let controls = TouchLayout.builtIn(family, on: screen).controls
            guard let dpad = controls.first(where: { $0.kind == .dpad }),
                  let faceB = controls.first(where: { $0.outputs == (family == .controller ? [.pad(.b)] : [.key(0xffe1)]) })
            else {
                check(false, "the d-pad and B for \(label)")
                continue
            }
            let pad = dpad.frame(on: screen)
            check(abs(pad.midX - (bounds.minX + 178 * scale)) < 0.001 && abs(pad.midY - (bounds.maxY - 60 * scale)) < 0.001,
                  "the d-pad keeps its place for \(label)")
            check(abs(bounds.maxX - faceB.frame(on: screen).maxX - 16 * scale) < 0.001, "B keeps its place for \(label)")
            check(controls.allSatisfy { TouchValue.width.range.contains($0.width) && TouchValue.height.range.contains($0.height) },
                  "the editor takes every default size as it is for \(label)")
            let sticks = controls.filter { $0.kind == .stick }
            if family == .keyboard {
                guard sticks.count == 2, let wasd = sticks.first(where: { $0.target == .keys }),
                      let mouse = sticks.first(where: { $0.target == .mouse }) else {
                    check(false, "a WASD stick and a mouse stick for \(label)")
                    continue
                }
                check(sticks.allSatisfy { $0.mode == .fixed } && wasd.keys == [0x77, 0x73, 0x61, 0x64],
                      "the keyboard and mouse layout keeps fixed sticks, so taps elsewhere click the game, for \(label)")
                check(near(wasd.frame(on: screen), CGRect(x: bounds.minX + 16 * scale, y: bounds.maxY - 194 * scale,
                                                          width: 124 * scale, height: 124 * scale)),
                      "WASD keeps its place for \(label)")
                check(near(mouse.frame(on: screen), CGRect(x: bounds.maxX - 230 * scale, y: bounds.maxY - 112 * scale,
                                                           width: 104 * scale, height: 104 * scale)),
                      "the mouse stick keeps its place for \(label)")
                continue
            }
            let zones = controls.filter(\.hasArea)
            guard zones.count == 2, let left = zones.first(where: { $0.mode == .floating }),
                  let right = zones.first(where: { $0.mode == .swipe }) else {
                check(false, "a floating and a swipe zone for \(label)")
                continue
            }
            let leftArea = left.frame(on: screen), rightArea = right.frame(on: screen)
            check(near(leftArea, CGRect(x: bounds.minX, y: bounds.minY + 0.25 * bounds.height, width: 0.4 * bounds.width,
                                        height: 0.75 * bounds.height)), "the left zone for \(label): \(leftArea)")
            check(near(rightArea, CGRect(x: bounds.minX + 0.5 * bounds.width, y: bounds.minY + 0.25 * bounds.height,
                                         width: 0.5 * bounds.width, height: 0.75 * bounds.height)),
                  "the right zone for \(label): \(rightArea)")
            check(left.target == .leftStick, "the left zone moves the left stick for \(label)")
            check(right.swipes && right.target == .rightStick, "the right zone swipes the right stick for \(label)")
            check(!leftArea.intersects(rightArea), "the zones don't overlap for \(label)")
            check(leftArea.maxX - pad.maxX >= 44, "the left zone leaves the thumb room past the d-pad for \(label)")
            let radius = left.stickSize * scale / 2
            let others = controls.filter { !$0.hasArea }.map { $0.frame(on: screen) }
            let rest = restingCenter(in: leftArea, radius: radius, clearOf: others)
            check(others.allSatisfy { frame in
                let dx = max(Double(frame.minX) - Double(rest.x), 0, Double(rest.x) - Double(frame.maxX))
                let dy = max(Double(frame.minY) - Double(rest.y), 0, Double(rest.y) - Double(frame.maxY))
                return dx * dx + dy * dy >= radius * radius
            } && Double(rest.y) - radius >= Double(leftArea.minY) && Double(rest.y) + radius <= Double(leftArea.maxY),
                  "the left stick rests in its zone clear of the d-pad and every button for \(label): \(rest)")
        }
    }
    let open = CGRect(x: 0, y: 100, width: 300, height: 300)
    check(restingCenter(in: open, radius: 60, clearOf: []) == CGPoint(x: 150, y: 250),
          "with nothing in its area a floating stick rests in the middle")
    for family in TouchFamily.allCases {
        let kept = TouchLayout.builtIn(family, on: tablet)
        let targets = kept.controls.map { (control: $0, frame: $0.frame(on: compact)) }
        check(targets.filter { !$0.control.hasArea }.allSatisfy { control, frame in
            touchedControl(targets, at: CGPoint(x: frame.midX, y: frame.midY), margin: 0)?.id == control.id
        }, "a \(family) layout kept on the iPad keeps every button on the iPhone SE")
    }
}

private func checkEditor() {
    let fixed = TouchControl(id: 1, kind: .stick, place: TouchPlacement(h: .start, x: 200, v: .end, y: 150),
                             width: 104, height: 104)
    let was = fixed.frame(on: phone)
    let swiping = settingMode(.swipe, on: fixed, screen: phone)
    let area = swiping.frame(on: phone)
    check(swiping.mode == .swipe && swiping.stickSize == 104 && swiping.width > 104 && swiping.height > 104
          && abs(area.midX - was.midX) < 0.5 && abs(area.midY - was.midY) < 0.5,
          "a fixed stick turned swipe gets an area around where it was")
    let floating = settingMode(.floating, on: swiping, screen: phone)
    check(floating.mode == .floating && floating.width == swiping.width && floating.height == swiping.height
          && floating.place == swiping.place, "a swipe stick turned floating keeps its area")
    check(settingMode(.swipe, on: floating, screen: phone) == swiping, "and turned swipe again it is as it was")
    let back = settingMode(.fixed, on: floating, screen: phone)
    check(back.mode == .fixed && back.width == 104 && back.height == 104, "turned fixed it is the stick's size again")

    check(touchValues(for: swiping) == [.width, .height, .speed, .opacity], "a swipe stick shows its area and speed")
    check(touchValues(for: settingTarget(.keys, on: swiping)) == [.width, .height, .stickSize, .deadZone, .opacity],
          "a swipe stick on keys shows a floating stick's values")
    check(touchValues(for: settingTarget(.mouse, on: floating))
              == [.width, .height, .stickSize, .deadZone, .speed, .opacity], "a floating stick on the mouse")
    check(touchValues(for: back) == [.size, .deadZone, .opacity], "a fixed stick shows its size")
    check(!isRound(swiping) && !isRound(floating) && isRound(back), "only a fixed stick is drawn round")
    check(TouchValue.speed.title == "Speed", "the speed is a swipe's as much as the mouse's")

    var button = TouchControl(id: 2, kind: .button, place: TouchPlacement(h: .end, x: 80, v: .end, y: 80),
                              width: 54, height: 54)
    button.outputs = [.pad(.a)]
    check(selectionAfterTap(on: nil, selected: 1) == nil, "a tap on nothing lets the picked control go")
    check(selectionAfterTap(on: floating, selected: nil) == 1, "a tap on a zone picks it")
    check(selectionAfterTap(on: floating, selected: 1) == nil, "a second tap on a picked zone's empty area lets it go")
    check(selectionAfterTap(on: button, selected: 2) == 2, "a picked button stays picked")
    check(selectionAfterTap(on: back, selected: 1) == 1, "a picked fixed stick stays picked")
}

checkScreens()
try checkSavedLayout()
checkControllerChanges()
checkReleaseAndReentry()
checkPointer()
try checkModes()
checkSwipe()
checkSwipeTally()
checkZoneTouch()
checkRouting()
checkZones()
checkEditor()
if failures > 0 {
    print("FAIL \(failures) of \(checks) checks")
    exit(1)
}
print("PASS \(checks) checks")
