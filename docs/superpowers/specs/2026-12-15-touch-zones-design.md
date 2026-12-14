# On-screen sticks as zones

## Intent

The user, playing Tomb Raider on the iPhone with the on-screen controls (build 332), finds fixed sticks
"un peu horrible": the thumb misses a small fixed stick whenever the eyes are on the game. They asked for joystick
zones instead, with look-by-swipe on the right ("oui vas-y pour B à droite"), while everything stays configurable
("faut garder la possibilité d'ajouter la config").

## Goals

- A thumb landing anywhere in a large area moves the left stick from that point.
- On the right, the camera follows the finger like a mobile shooter's look area, and stops when the finger stops.
- Both are the defaults of MetalDeck's built-in layouts.
- Every stick can still be set Fixed, Floating or Swipe, moved, resized and tuned in the layout editor.

## Non-goals

- No change to buttons, triggers, the d-pad or the editor bar.
- Layouts the player edited keep what they have. Only defaults never changed follow the new design, as today.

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

The user approved approach 1 on 2026-12-15 and set the left zone's height at about 75% of the screen.

## Design

- **Swipe mode** (`TouchControl.floating` becomes a three-way mode: fixed, floating, swipe; older files read as before):
  - Target mouse: each finger movement is sent as relative mouse motion, finger points × the screen-to-X-screen
    scale × the stick's speed.
  - Target right or left stick: the finger's velocity becomes the stick's deflection. Full deflection is reached at a
    reference speed divided by the stick's speed, and the deflection is smoothed over a few input ticks. It returns
    to centre within about 50 ms of the finger stopping, and at once when it lifts.
  - Target keys or d-pad: behaves as Floating (swiping has no meaning for held keys).
  - Double tap and hold still presses the stick's click.
- **Built-in layouts:**
  - Left stick: Floating, an area from the left edge across about 40% of the width, bottom-anchored, 75% of the
    screen's height.
  - Right stick (controller layout) and mouse stick (keyboard and mouse layout): Swipe, an area over the right half
    of the width, bottom-anchored, 75% of the height.
  - Face buttons, d-pad, triggers, bumpers, Back, Guide and Start keep their places. The top quarter is left to the
    triggers and the middle buttons.
  - Touches go to a button first. A zone only takes a finger that lands on no other control.
- **Editor:** the stick's mode chips become Fixed | Floating | Swipe. Swipe shows the area's width and height and the
  speed as values. The hint line says what the mode does.
- **Log:** one line when a Swipe stick starts and ends a touch, with its mode and target, for the device logs.

## Left to the builder

- The reference speed for full deflection and the smoothing length, tuned so a slow swipe aims and a fast one
  turns: pick values, unit-test the math (velocity to deflection, decay to centre, mouse motion carry).
- How the three-way mode is stored, as long as v3 files load unchanged.
- The exact 40% width of the left area, checked against the default d-pad and the iPhone SE and iPad sizes
  (every screen as good as the iPhone 16 Pro).
