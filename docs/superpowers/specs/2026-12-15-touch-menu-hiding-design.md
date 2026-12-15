# On-screen controls over a game's menus

The user, after playing GMod: « faudrait que l'overlay disparaisse quand on est dans les menus d'un jeu ». Then:
« aussi la possibilité de faire à la main si jamais ça détecte mal ou si on veut cacher la manette pendant un moment ».
The user chose detection that holds only in games that took the pointer (option B below), plus a choice by hand.

## Detection

The engine knows two facts about the game's pointer: whether a program captured it (a grab: mouse look), and whether
the cursor it draws is all transparent. A game's menu shows a free cursor, and play captures the pointer.

- **The rule.** The controls go while the game shows a cursor, the pointer free or grabbed with the cursor drawn, if
  that game has taken the pointer to aim at least once: captured with its cursor hidden. The engine's capture is any X
  client's grab, so a drop-down open in a game's menu grabs with the cursor drawn and keeps the controls hidden. MetalDeck keeps the games seen aiming from one
  start to the next, and never forgets one; the switch below covers a game kept wrongly.
- **Strategy games** never take the pointer and always show their cursor, so they keep their controls. A cursor hidden
  through an intro is no capture, and a popup or a drag that grabs the pointer with its cursor drawn is no aiming,
  which is why the two facts come apart.
- **A finger holding a control** keeps the controls, and the rule is weighed again as the last finger lifts. Hiding
  them lets go of what they hold, and letting go of a key can close the menu it holds open, as GMod's spawn menu on Q.
- **Pad-driven menus**, with no cursor drawn and the pointer free, keep the controls, so the d-pad can walk them.
- **Before the engine says anything**, and in a game's first menu before it ever took the pointer, the controls show.
- **Options left aside.**
  - A: hiding for any free cursor, which would take the controls from strategy games for good.
  - C alone: no detection at all.

## By hand

Over a game whose controls the mode shows, Quick settings' Controls tab has a Hide on-screen controls switch.

- It shows whether the controls are hidden over the game. Changing it hides or shows them, whatever the detection says.
- The choice holds until it is changed or the game ends. The next start, of the same game too, never begins with
  controls hidden by a choice left from before: the choice and the pointer go as a game starts.
- Choosing what the detection would show gives the say back to it, so showing the controls again after hiding them
  for a while brings the detection back.
- The mode's Off stays the lasting way to hide them in every game.

## While they are hidden

- Hiding them lets go of everything they held.
- A touch reaches the game as the screen's own touches do: a tap clicks, a long press right-clicks.

## Engine

`pinguin_gamepad_set_cursor_handler` (Pinguin 0d740d6f, in `ios/Engine/Gamepad.h`) reports `captured` and
`cursor_shown` on the main queue once both are known and at each change. `captured` is any X client's grab: mouse look,
a Qt or GTK drop-down, a drag, the window manager moving a window. MetalDeck sets the handler as a game starts
(`SteamService.reveal`) and clears it as the game ends, which also forgets the pointer.
