# On-screen sticks as zones Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Sticks get a third mode, Swipe. MetalDeck's built-in controller layout becomes a Floating left zone and a Swipe right zone. A tap in any zone still reaches the game.

**Status:** Built on branch `ui/touch-controls`. Tasks 1–6 are the plan as first written, with the final values. Tasks 7–13 came from review, from the coordinator's calls and from the user's request for taps in zones.

**Later:** the stick's Speed became Sensitivity, and its 100% now does what the speed of 2 below did: full tilt at 450
points a second, the mouse at 2800 pixels a second, two X pixels per swipe pixel. The numbers below are this plan's own,
in the first units. See the spec's Sensitivity section.

**Architecture:** A stick's mode is a stored `StickMode`. The swipe math is Foundation-only, in `App/TouchInput.swift`, so the tracked Linux checks cover it. The defaults, the touch routing and the editor's rules stay in their Foundation files. `TouchControlsView` and `TouchControlView` only apply the result.

**Tech Stack:** Swift 5 (Foundation, UIKit), Objective-C for the session screen, `tests/swift.py controls` on Linux (WSL), and `python3 tools/package.py --check` for the iOS compile.

**Spec:** `docs/superpowers/specs/2026-12-15-touch-zones-design.md`

## Global Constraints

- Every stick can be Fixed, Floating or Swipe, and can be moved, resized and tuned in the layout editor.
- v3 layout files load unchanged. Layouts the player edited keep what they have; only defaults never changed follow the new design.
- No presets: the zone's size and the speed are typed or dragged values.
- A zone never takes a finger that lands on another control.
- In the built-in controller layout:
  - the left zone is Floating, from the left edge across 40% of the width, bottom-anchored, 75% of the height;
  - the right zone is Swipe, over the right half, bottom-anchored, 75% of the height, driving the right stick.
- The built-in keyboard and mouse layout gets the same zones (Task 10 undone at the user's request, 2026-12-15).
- Face buttons, d-pad, triggers, bumpers, Back, Guide and Start keep their places. No zone goes into the top quarter.
- Swipe on the mouse: the finger's points × the X screen's pixels per point × the stick's speed.
- Swipe on a stick: the finger's velocity becomes the deflection, smoothed, back to centre within about 50 ms of the finger stopping and at once when it lifts. On keys or the d-pad, Swipe behaves as Floating. A double tap and hold still presses the stick's click.
- A touch on a zone is a tap for the game when it lifts within 0.25 s and never moves more than 10 pt, the screen's TouchSlop. A double tap's second touch, held, presses the stick's click.
- Log a game's first swipe on each target. When the game ends or the layout changes, log one line per target with its touches.
- Every commit is `feat`, `fix` or `test(touch-controls)` (this plan and the spec: `docs`), lowercase, at most 72 characters, no trailers. Run `tests/swift.py controls` and `tools/package.py --check`; no warnings.

## Review Focus

1. A button inside a zone takes the finger whatever the drawing order, including a layout kept on the iPad and used on an iPhone SE, where the zone is taller than the screen (Task 3, Task 4).
2. A swipe on the mouse before the game's first frame, when the X screen's size is still zero, moves 1 pixel per point and never divides by zero (Task 2).
3. Touch samples out of order or with equal timestamps are ignored, never an infinite speed (Task 2).
4. A thumb resting still on a Swipe zone shakes by under a point; the stick stays centred (Task 2).
5. A file written by this build and read by an older one shows a Swipe stick as Floating, not as Fixed (Task 1).

---

### Task 1: Stick mode in the model and the file

**Files:**
- Modify: `App/TouchLayout.swift` (`TouchControl`, its `Codable` extension)
- Modify, mechanically, every reader of `floating`: `App/TouchInput.swift` (`shapeDistance`), `App/TouchEditing.swift` (`touchValues`, `isRound`, `settingFloating`), `App/TouchControlView.swift`, `App/TouchControlsView.swift`, `App/TouchEditorPanels.swift`
- Test: `tests/controls/main.swift`; add `TouchEditing` to `SUITES["controls"]` in `tests/swift.py`

**Interfaces:**
- Produces: `enum StickMode: String, CaseIterable, Codable { case fixed, floating, swipe }` with `var title: String` ("Fixed", "Floating", "Swipe").
- Produces: `TouchControl.mode: StickMode` (default `.fixed`), replacing the stored `floating`.
- Produces: `TouchControl.hasArea: Bool`, true for a stick whose mode isn't `.fixed`.
- Produces: `TouchControl.swipes: Bool`, true for a stick in `.swipe` whose target is `.leftStick`, `.rightStick` or `.mouse`.

- [x] **Step 1: Write the failing test `checkModes()`**
  - A v3 control with `"floating": true` decodes as `.floating`. With `"floating": false`, or with no key, it decodes as `.fixed`.
  - `"mode": "swipe"` decodes as `.swipe`. An unknown `"mode": "glide"` with `"floating": true` falls back to `.floating`.
  - Encoding a `.swipe` stick writes `"mode":"swipe"` and `"floating":true`; a `.fixed` one writes `"floating":false`. A round trip of a three-control layout is equal.
  - `hasArea` and `swipes` hold for these cases: a swipe stick on `.keys` has an area but doesn't swipe; a button never has an area.

- [x] **Step 2: Run it and see it fail**

Run: `python3 -B tests/swift.py controls` (WSL, swiftly first on `PATH`)
Expected: compile error, `StickMode` and `mode` are undefined.

- [x] **Step 3: Implement**
  - Decode `mode` with `try?`. Without it, derive the mode from `floating`.
  - Write `encode(to:)` by hand, with every key plus `floating: mode != .fixed`, so an older build reads a swipe stick as floating.
  - Replace each `control.floating` with `control.hasArea`, and each assignment with `mode`. Behaviour is unchanged.

- [x] **Step 4: Run the checks**

Run: `python3 -B tests/swift.py controls` and `python3 tools/package.py --check`
Expected: `PASS`; the link prints only the ld64.lld notice.

- [x] **Step 5: Commit** — `feat(touch-controls): store a stick's mode as fixed, floating or swipe`

### Task 2: Swipe math

**Files:**
- Modify: `App/TouchInput.swift`
- Test: `tests/controls/main.swift`

**Interfaces:**
- Produces: `struct SwipeTracker`, with:
  - `static let window: TimeInterval = 0.05`
  - `static let fullSpeed = 900.0`: points a second for full deflection at a speed of 1
  - `static let start = 0.27`: the deflection a moving finger starts at, past the right-stick dead zone XInput recommends (8689/32767). It was first built at 0.2; Task 8 raised it.
  - `static let still = 20.0`: points a second under which the finger counts as still
  - `mutating func begin(at: CGPoint, time: TimeInterval)`, `mutating func move(to: CGPoint, time: TimeInterval)`, `mutating func end()`
  - `func deflection(at time: TimeInterval, speed: Double) -> (x: Double, y: Double)`
- Produces: `func swipeMouseMotion(dx: Double, dy: Double, pixelsPerPoint: Double, speed: Double) -> (x: Double, y: Double)`
- Produces: `func pixelsPerPoint(xScreen: CGSize, shown: CGSize) -> Double`, the larger of the two ratios, or 1 while either size is empty.
- Produces: `MotionCarry.move(dx: Double, dy: Double) -> (dx: Int32, dy: Int32)`; `step(vx:vy:seconds:)` calls it.

- [x] **Step 1: Write the failing test `checkSwipe()`**
  - Begin at (0, 0) at t = 0, move to (10, 0) at 0.05: the deflection at 0.05 is about (0.27 + 0.73 × 200 / 900, 0) = (0.4322, 0), within 0.001.
  - Move to (60, 0) at 0.05 instead (1200 pt/s): the deflection is (1, 0).
  - A diagonal swipe keeps its direction, with length at most 1.
  - At speed 2, full deflection comes at 450 pt/s.
  - Decay: moves every 10 ms from 0 to 0.1 s at 500 pt/s, then still. At 0.12 the deflection isn't zero; at 0.15 it is (0, 0).
  - Still: moves of ±0.3 pt every 8 ms give (0, 0).
  - Order: a move stamped earlier than or equal to the last is ignored.
  - `end()` gives (0, 0) at once. A `begin` after it doesn't remember the old samples.
  - `swipeMouseMotion(dx: 10, dy: -5, pixelsPerPoint: 2, speed: 1.5)` is (30, -15).
  - `pixelsPerPoint` is 1 for zero sizes and 2 for a 1748×804 X screen shown on 874×402.
  - `MotionCarry.move` with eight steps of (0.25, -0.5) sends (1, -2) twice and loses nothing.

- [x] **Step 2: Run it and see it fail**

Run: `python3 -B tests/swift.py controls`
Expected: compile error, `SwipeTracker` is undefined.

- [x] **Step 3: Implement**
  - The velocity is the finger's displacement over the last `window`, divided by `window`.
  - The position at `time - window` comes by linear interpolation between the two samples around it. Before the first sample it is the first sample; after the last, the last.
  - Keep only the samples the window needs.
  - The deflection is `start + (1 - start) × min(|v| / (fullSpeed / max(speed, 0.05)), 1)` along `v`, or (0, 0) under `still`.

- [x] **Step 4: Run the checks** — Run: `python3 -B tests/swift.py controls`. Expected: `PASS`.

- [x] **Step 5: Commit** — `feat(touch-controls): turn a swipe's speed into stick deflection`

### Task 3: A zone yields to every other control

**Files:**
- Modify: `App/TouchInput.swift` (`touchedControl`)
- Test: `tests/controls/main.swift`

**Interfaces:**
- Consumes: `TouchControl.hasArea` (Task 1).
- Produces: `touchedControl` returns a control without an area whenever one takes the point. Only otherwise does it return the nearest area stick, the topmost on a tie.

- [x] **Step 1: Write the failing test `checkRouting()`**
  - A button inside a floating stick's area, with the stick listed last (drawn on top): the button's centre returns the button.
  - A point in the area clear of the button returns the stick.
  - Of two overlapping areas, the one listed last wins on a tie.

- [x] **Step 2: Run it and see it fail.** Expected: the button check fails (today's tie goes to the stick drawn on top).

- [x] **Step 3: Implement.** Pick among controls without an area first, then among area sticks, with today's nearest-shape rule in each pass.

- [x] **Step 4: Run the checks** — Expected: `PASS`. The editor's selection uses the same function, so a button inside a zone stays selectable.

- [x] **Step 5: Commit** — `feat(touch-controls): let buttons take a touch before a stick's area`

### Task 4: Built-in layouts with zones

**Files:**
- Modify: `App/TouchLayout.swift` (`TouchLayout.builtIn(_:on:)`, its comment)
- Test: `tests/controls/main.swift`

**Interfaces:**
- Consumes: `StickMode` (Task 1).
- Produces: in `builtIn`, control 1 is the left zone and control 3 the right zone, at the same ids and order as today.
  - Left zone: `.floating`. Width `0.4 × W / scale` and height `0.75 × H / scale` units, placed `.start` at half its width and `.end` at half its height.
  - Right zone: `.swipe`. Width `0.5 × W / scale` and height `0.75 × H / scale` units, placed `.end` at half its width and `.end` at half its height.
  - The zones leave the `low` group that `nearSides` moves. That group keeps the d-pad and the face buttons, still 16 units in.

- [x] **Step 1: Write the failing test `checkZones()`** for compact, phone, window and tablet, and both families:
  - The left zone is `.floating`, its frame equal to (minX, minY + 0.25H, 0.4W, 0.75H) within 0.001. Its target is `.leftStick`, or `.keys` with WASD.
  - The right zone is `.swipe` on `.rightStick` or `.mouse`, its frame equal to (minX + 0.5W, minY + 0.25H, 0.5W, 0.75H).
  - The zones don't overlap, and neither goes above minY + 0.25H.
  - The d-pad's centre is at (minX + 178 × scale, maxY − 60 × scale). The left zone reaches at least 44 pt past the d-pad's right edge, so the thumb has room beside it on every screen.
  - B's right edge is at maxX − 16 × scale.
  - A layout kept on the tablet and used on compact: every control without an area still owns its centre.
  - The existing "each control owns its centre" check keeps passing on every screen.

- [x] **Step 2: Run it and see it fail.** Expected: the zone checks fail.

- [x] **Step 3: Implement** with private constants for 0.4, 0.5 and 0.75.

- [x] **Step 4: Run the checks** — Expected: `PASS`, the earlier checks included.

- [x] **Step 5: Commit** — `feat(touch-controls): make the built-in sticks floating and swipe zones`

The keyboard and mouse family's zones were taken back out in Task 10.

### Task 5: Editor

**Files:**
- Modify: `App/TouchEditing.swift`, `App/TouchEditor.swift` (`setMode`), `App/TouchEditorPanels.swift` (chips, note)
- Test: `tests/controls/main.swift`

**Interfaces:**
- Consumes: `StickMode`, `hasArea`, `swipes` (Task 1).
- Produces: `func settingMode(_ mode: StickMode, on control: TouchControl, screen: TouchScreen) -> TouchControl`, which replaces `settingFloating`.
  - Fixed to an area gives today's floating area.
  - Floating to Swipe, and back, changes only the mode.
  - An area to Fixed gives the stick's size again.
- Produces: `TouchEditorModel.setMode(_ mode: StickMode)`.
- Produces: `touchValues` for a stick:
  - one that swipes: `[.width, .height, .speed, .opacity]`;
  - any other with an area: `[.width, .height, .stickSize, .deadZone]`, then `.speed` on the mouse, then `.opacity`;
  - a fixed one: `[.size, .deadZone]`, then the mouse's `.speed`, then `.opacity`.
- `TouchValue.speed.title` becomes "Speed".

- [x] **Step 1: Write the failing test `checkEditor()`**
  - `settingMode(.swipe)` on a fixed 104-unit stick gives an area with `stickSize` 104 and the same centre.
  - `.floating` back from `.swipe` keeps width, height and place.
  - `.fixed` gives width = height = `stickSize`.
  - `touchValues` returns the three lists above.
  - `isRound` is false for every stick with an area.

- [x] **Step 2: Run it and see it fail.** Expected: `settingMode` is undefined.

- [x] **Step 3: Implement.**
  - The chips are `StickMode.allCases` titles.
  - The note is one line per mode:
    - Fixed: "Double tap the stick and hold to press its click."
    - Floating: "A floating stick starts where the finger lands in its area."
    - Swipe on the mouse: "A swipe in its area moves the mouse with the finger."
    - Swipe on a stick: "A swipe in its area tilts the stick with the finger's speed; it centres when the finger stops."
    - Swipe on keys or the d-pad: "On keys or the d-pad, a swipe stick floats."

- [x] **Step 4: Run the checks** — `tests/swift.py controls` and `tools/package.py --check`.

- [x] **Step 5: Commit** — `feat(touch-controls): choose fixed, floating or swipe in the editor`

### Task 6: Swipe in play

**Files:**
- Modify: `App/TouchControlsView.swift`, `App/TouchControlView.swift`, `App/TouchControls.swift` (`attach`)
- Modify: `App/MetalSessionController.h` and `.m`, adding `@property(nonatomic, readonly) CGSize xScreenSize;` (the Screen's `frameSize`) and `@property(nonatomic, readonly) CGSize shownScreenSize;` (the Screen view's bounds size)

**Interfaces:**
- Consumes: `SwipeTracker`, `swipeMouseMotion`, `pixelsPerPoint`, `MotionCarry.move` (Task 2), `swipes` and `hasArea` (Task 1).
- Produces: `TouchControlsView.xPixelsPerPoint: (() -> Double)?` (from `pixelsPerPoint(xScreen:shown:)` and the session's two sizes) and `TouchControlsView.note: ((String) -> Void)?`, both set in `TouchControls.attach`.

- [x] **Step 1: Touch handling in `TouchControlsView`**
  - For a control that swipes, the origin is where the finger lands. A `SwipeTracker` per control begins there with `touch.timestamp`.
  - A move sends the mouse's carried `swipeMouseMotion` through `MDTouchMouseMotion` at once. On a stick, it feeds the tracker.
  - Lifting ends the tracker and resets the carry.
  - First built with a log line at each touch's start and end; Task 11 replaced it with a count.
  - First built with the double tap counting a touch as moved past 8 pt; Task 13 replaced it with `ZoneTouch`.

- [x] **Step 2: Deflection and decay**
  - `refresh()` moves the stick target by `deflection(at: CACurrentMediaTime(), speed:)`. Touch timestamps share that clock.
  - The display link runs while the mouse moves or a swipe on a stick is held, and each tick calls `refresh()`, so the stick centres when the finger stops.

- [x] **Step 3: Drawing in `TouchControlView`**
  - A swipe stick has no plate and no base.
  - In play, at rest, its knob and label are hidden. Held, the knob sits under the finger, lit.
  - In the editor, it shows the dashed area and the knob with its label in the middle, as a floating stick does.

- [x] **Step 4: Run the checks**
  - Run `tests/swift.py controls` and `python3 tools/package.py --check`. Expected: `PASS`, no warnings.
  - Nothing runs on a device here: the coordinator builds and installs.

- [x] **Step 5: Commit** — `feat(touch-controls): drive the stick or the mouse from a swipe`

## Tasks added after review

### Task 7: A floating stick rests clear of other controls

- Produces: `func restingCenter(in area: CGRect, radius: Double, clearOf others: [CGRect]) -> CGPoint` in `App/TouchInput.swift`. It returns the area's middle, or the nearest spot above or below it where a base of that radius clears every other frame.
- Wiring: `TouchControlView.restingOrigin` is set by `TouchControlsView.layoutSubviews`.
- [x] Test: on the four screens, the controller layout's left stick rests in its zone clear of the d-pad and every button. An empty area rests in the middle.
- [x] Commit: `feat(touch-controls): rest a floating stick clear of other controls`

### Task 8: Swipe start tilt and haptics

- `SwipeTracker.start` goes from 0.2 to 0.27.
- Touches on a swipe stick give no haptic tap.
- [x] Test: `SwipeTracker.start > 8689.0 / 32767`, with the deflection values updated.
- [x] Commit: `fix(touch-controls): start a swipe's tilt past games' right dead zone`

### Task 9: The editor's resize handle stays on the screen

- In `TouchEditorCanvas.placeRing`, the handle is held 22 pt inside the screen's edges, for a zone flush with a corner. This is UIKit only, with no Linux check.
- [x] Commit: `fix(touch-controls): keep the editor's resize handle on the screen`

### Task 10: The keyboard and mouse layout keeps fixed sticks

- `builtIn` makes zones for the controller family only.
- The keyboard family keeps its fixed WASD stick (`.start` 62, `.end` 132, 124 units) and mouse stick (`.end` 162, `.end` 60, 104 units) in the group `nearSides` moves.
- [x] Test: `checkZones` now checks each family. For the keyboard family it checks two fixed sticks at their old frames.
- [x] Commit: `feat(touch-controls): keep fixed sticks in the keyboard and mouse layout`
- Undone on 2026-12-15 at the user's request: the keyboard family gets the floating WASD zone and the swipe mouse
  zone again. `checkZones` checks both families' zones again.

### Task 11: One count of swipe touches per game in the log

- Produces: `struct SwipeTally`, in `App/TouchInput.swift`:
  - `mutating func begin(_ target: StickTarget) -> Bool` is true for the game's first touch on that target;
  - `mutating func end(_ target: StickTarget, seconds: Double)`;
  - `mutating func flush() -> [String]` returns one line per target: "swipe stick on the <target>: N touches, M s in all".
- Wiring: `TouchControlsView.flushSwipes()` runs when the layout changes (`apply`) and when the game changes (`TouchControls.gameChanged`).
- [x] Test: `checkSwipeTally`.
- [x] Commit: `feat(touch-controls): log a game's swipe touches as one count`

### Task 12: A second tap on a picked zone deselects it

- Produces: `func selectionAfterTap(on control: TouchControl?, selected: Int?) -> Int?` in `App/TouchEditing.swift`. It returns nil for a tap on the zone already picked.
- Wiring: `TouchEditorCanvas.tapped` leaves the selection alone for a tap on the resize handle.
- [x] Test: in `checkEditor`.
- [x] Commit: `feat(touch-controls): let a second tap on a picked zone let it go`

### Task 13: Taps in zones go to the game

The user asked: "faut qu'un simple clic fonctionne, même s'il est fait dans une zone".

- Produces: `struct ZoneTouch`, in `App/TouchInput.swift`:
  - `static let slop = 10.0`;
  - `mutating func down(at:time:)`, `mutating func update(to:time:)`;
  - `mutating func up(at:time:) -> Bool`, true when the touch is a tap;
  - `stick`, `clicking`.
  - A touch is a tap when it lifts within `DoubleTap.tapLength` (0.25 s) inside the slop.
  - A touch landing within `DoubleTap.window` (0.3 s) of such a tap is the second of a double tap. It clicks once it is the stick's, and is another tap if it lifts sooner.
- Produces: `MetalSessionController.passTap(_:event:)`. It replays the touch into the Screen view's `touchesBegan`/`touchesEnded`, so the engine taps there as off the controls.
- Wiring, in `TouchControlsView`:
  - it gates a zone's output until `stick`;
  - it settles zones at the tap time and on display ticks;
  - it passes taps on lift;
  - it counts only non-tap touches in `SwipeTally`.
  - Zones give no haptic tap.
- [x] Test: `checkZoneTouch` covers:
  - a tap, a drag, a flick and a held touch;
  - a double tap and hold, and the second touch moving;
  - a quick double tap, a touch landing late, and a touch after a drag;
  - the 10 pt slop.
- [x] Commits:
  - `feat(touch-controls): pass a quick tap in a zone to the game`;
  - `fix(touch-controls): give a tap in a zone the screen's 10 point slop`, which replaced the first slop (the floating stick's dead zone, at least 4 pt) with the screen's TouchSlop.
