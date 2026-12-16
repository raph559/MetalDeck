# On-screen sticks as zones

## Intent

The user played Tomb Raider on the iPhone with the on-screen controls (build 332) and found fixed sticks
"un peu horrible": with the eyes on the game, the thumb misses a small fixed stick. They asked for joystick zones
instead, with look-by-swipe on the right ("oui vas-y pour B à droite"), while everything stays configurable
("faut garder la possibilité d'ajouter la config").

After the first build of the zones, they asked that a simple tap still work inside a zone: "faut qu'un simple clic
fonctionne, même s'il est fait dans une zone".

## Goals

- A thumb landing anywhere in a large area moves the left stick from that point.
- On the right, the camera follows the finger like a mobile shooter's look area, and stops when the finger stops.
- Both are the defaults of MetalDeck's built-in controller layout.
- A simple tap in a zone still reaches the game, as a tap off the controls does.
- Every stick can still be set Fixed, Floating or Swipe, moved, resized and tuned in the layout editor.

## Non-goals

- No change to buttons, triggers, the d-pad or the editor bar.
- Layouts the player edited keep what they have. Only defaults never changed follow the new design, as today.
- The built-in keyboard and mouse layout gets the same zones: WASD floats on the left, the mouse swipes on the right.
  The user asked for it on 2026-12-15, after the first build kept fixed sticks there. A quick tap in a zone still
  clicks the game. A drag in a zone moves WASD or the mouse instead of dragging in the game, so a strategy game that
  needs drags gets fixed sticks back with the editor.

## Anti-goals

- A zone must never steal a touch meant for a button. A button under the finger wins.
- No presets for the zone's size or the sensitivity: typed or dragged values, as for every other setting.

## Approaches

1. **A third stick mode, "Swipe", next to Fixed and Floating (chosen).** It reuses the stick's area, the editor's
   chips and the stored layout. The Swipe mode outputs a mouse motion or a right-stick deflection depending on the
   stick's target.
2. A separate "look area" control in the add palette. It would be clearer in the palette, but it needs a whole new
   kind in the model, the editor and the file format for the same behaviour.
3. A global "sticks as zones" switch in Settings › Controller. It's simple but can't be set per stick, which goes
   against keeping the configuration free.

The user approved approach 1 on 2026-12-15 and set the left zone's height at about 75% of the screen. The
coordinator then kept the zones to the controller layout and settled the log and the tap slop below.

## Design

### Swipe mode

A stick's mode (fixed, floating, swipe) is stored as `mode`. The `floating` flag stays beside it, true for floating
and swipe sticks. v3 files load with their sticks' modes unchanged, and an older MetalDeck reads a swipe stick as floating.

- **Target mouse.** Each finger movement goes out at once as relative mouse motion: the finger's points × the X
  screen's pixels per point × 2 × the stick's sensitivity. Fractions of a pixel carry over.
- **Target right or left stick.** The finger's velocity over the last 50 ms becomes the stick's deflection.
  - Full deflection comes at 450 points a second divided by the stick's sensitivity.
  - A moving finger tilts the stick at least 0.27, past the right-stick dead zone XInput recommends to games
    (8689 of 32767). Under 20 points a second the finger counts as still.
  - The stick returns to centre 50 ms after the finger stops, and at once when it lifts.
- **Target keys or d-pad.** Behaves as Floating: swiping has no meaning for held keys.

### Taps in zones

- **A tap goes to the game.** A touch on a floating or swipe stick's area is a tap when it lifts within 0.25 s and
  never moves more than 10 points from where it landed. That slop is the same as the screen's own touch-as-mouse
  (TouchSlop).
  - When the finger lifts, the touch is replayed into the screen's own touch handling. The pointer goes there and
    the left button clicks, as for a tap off the controls.
  - Until the touch moves past the slop or stays past 0.25 s, the stick sends nothing.
- **Double tap.** A touch landing within 0.3 s of such a tap is the second of a double tap.
  - Held or moved, it presses the stick's click.
  - Lifted sooner, it is another tap, so a quick double tap double-clicks in the game.
  - Fixed sticks keep their own double tap and hold.
- **Not passed on.** Only taps go to the game. A long press, a drag or a two-finger gesture inside a zone is the
  stick's.

### Built-in layouts

- **Controller layout.**
  - Left stick: Floating, an area from the left edge across 40% of the width, bottom-anchored, 75% of the
    screen's height.
  - Right stick: Swipe, an area over the right half of the width, bottom-anchored, 75% of the height.
- **Keyboard and mouse layout.** The same zones: the left one presses WASD (Ctrl as its click), the right one
  moves the mouse as far as the finger goes (middle button as its click).
- **Both layouts.**
  - Face buttons, d-pad, triggers, bumpers, Back, Guide and Start keep their places.
  - The top quarter is left to the triggers and the middle buttons.
  - Touches go to every other control first. A zone only takes a finger that lands on no other control, whatever the
    drawing order.
- **At rest.** A floating stick rests at the nearest spot above or below its area's middle where its base clears
  every other control, so it is never drawn over the d-pad.

### Editor

- The stick's mode chips are Fixed | Floating | Swipe.
- A swipe stick shows its area's width and height and its sensitivity. That value is called Sensitivity, for the
  mouse and for swipes alike, with a slider under its typed or dragged number. See "Sensitivity" below.
- The hint line says what each mode does.
- Width and height go up to 1000 units, so a zone as wide as half an iPad isn't shrunk.
- A tap on the empty area of a zone already selected deselects it, since zones cover most of the screen. A tap on the
  resize handle keeps the selection, and the handle stays on the screen for a zone flush with a corner.

### Feedback and log

- Touches on zones give no haptic tap, since most taps there are the game's.
- The log gets one line for a game's first swipe on each target. When the game ends or the layout changes, it gets
  one line per target: "swipe stick on the <target>: N touches, M s in all". Taps passed to the game aren't counted.

## Chosen values

- **Swipe constants.** The 50 ms window, 450 points a second at 100%, the 0.27 start and the 20 points a second
  still threshold. They stay as they are until the user's feedback from a device.
- **The 40% width.** It leaves at least 44 points of the zone past the default d-pad on the iPhone SE, the iPhone 16
  Pro, the iPad and an 800×600 window. `tests/controls/main.swift` checks this.

## Sensitivity

The user asked, after playing GMod, for the stick's Speed to be called Sensitivity, set with a slider or a typed
number, and for its 100% to do twice what the first builds' 100% did.

- It covers a fixed or floating stick on the mouse, a swipe on the mouse, and a swipe on the left or right stick.
- 100% moves the mouse at 2800 pixels a second at a stick's full reach, two X pixels for each of a swipe's, and tilts
  a swipe stick all the way at 450 points a second. New sticks and MetalDeck's layouts start at 100%.
- It runs from 2% to 500%. 500% is as much as the first builds' 1000%, and every value a file kept fits.
- The slider is logarithmic and continuous, with no steps. The number is still typed or dragged as a whole percent.
- Layouts files go to version 4. An earlier file's sensitivities are halved as it is read on a screen, so each stick
  keeps its feel.

## Taps while the game aims

The user, in GMod on the iPad (build 345): a tap in the look zone fired but flicked the view ("la tête fait aussi un
flick de fou"), and a tap in the move zone moved the stick at once.

- A tap in a zone used to be the screen's own touch: the pointer went to the finger, then clicked. While the game holds
  the pointer to aim, that jump turned the view as far.
- Now a tap clicks where the pointer is while the game hides its cursor, aiming or not, as Pinguin's cursor handler
  tells it. It holds the left button 50 ms, so a game reading it once a frame sees it. Over a cursor shown, and before
  the engine says anything, the tap still lands at the finger.
- A zone's stick stays drawn at rest while the touch may still be a tap. It shows, at the finger, only once the touch is
  the stick's: past the 10-point slop or the tap time.

