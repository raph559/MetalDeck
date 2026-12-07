# Shell: logo, startup, side menu, quick access, Downloads and Settings

The native home (`2026-12-07-native-home-design.md`) left these for later: the startup animation and the M logo, the PS-button side menu with quick access, and a Downloads page. The user asked for all of them at once while away from the phone ("vasy fait tout ça, je veux un app nickel quand je rentre"). None of it ran on the phone before it shipped. Calls made without the user are marked *(my call)*.

## Goals

- MetalDeck opens like a console: its own logo, a short animation, then the library.
- The PS button opens the same menu everywhere, holding it opens quick settings, and both work fully from the controller.
- A download can be followed and stopped from one page, with its speed and time left.
- Account, checks and logs move out of the old menu into Settings.

Non-goals: Store and Friends (nothing behind them without Steam's web helper, which stays ruled out), browsing the home while a game runs, and a startup sound (see Startup).

## Logo

The logo is the app icon's geometry drawn as vector shapes. The source is `tools/icon.py`, removed in eebcf822. On its 512 canvas, the M is the even-odd polygon (96,84) (190,84) (256,178) (322,84) (416,84) (416,428) (326,428) (326,250) (256,330) (186,250) (186,428) (96,428). A ring of radius 112 around (256,256) is cut out of it, and a ball of radius 86 in #1A9FFF sits inside. Off the icon the black parts are transparent, so the mark works on any background. The M splits into two mirror halves, which the startup animation moves apart. The top bar and the sign-in panel use the mark in place of the placeholder "M".

## Startup

On a black screen, the same black as the launch screen, the startup runs:

1. The two halves of the M slide in from the sides.
2. The ball drops through the V into its ring, with a soft haptic as it lands.
3. A ripple spreads from the ball.
4. "MetalDeck" fades in under the mark.
5. Everything fades to the home.

It takes 2.6 s, or 1.4 s with Reduce Motion: a fade, with no movement. A tap or any controller button skips it. The home owns the deadline, so the startup ends even if the animation is interrupted. The animation never delays the runtime's start. A test session started by autorun covers it like it covers the home. Settings can turn it off. *(My call: timing, the drop through the V, and the haptic.)*

No sound. The engine activates its audio session as `.playback` when the game session starts, at launch, and that category plays through the silent switch. A startup chime would then ring on a muted phone. It can come once the engine opens its audio session only when a guest plays sound. That is Pinguin's side, and it is not asked for now. *(My call.)*

## Side menu (PS)

A short press on PS opens the side menu from the left. On the home its items are:

- Home
- Library
- Downloads, with the progress of downloads in flight
- Settings
- Power

In a game, the menu is drawn over the blurred game. It has the game's name and cover, Resume, Quick settings, Close the game and Power. The game stays in front: the menu never takes the player to the home while the game runs.

Power opens a small panel with:

- Restart the runtime, only on the home and when nothing is running or checking
- Quit MetalDeck
- Cancel

It works with the controller, which the old Quit dialog didn't. PS again, or B, closes the menu, and in a game that resumes it. The ≡ button keeps opening the menu on the home screens. The top bar's menu button moves to the left, next to the mark. *(My call: the in-game items, and Power's contents.)*

## Quick access (hold PS)

Holding PS for 0.45 s opens quick settings from the right. A short press on PS switches to the side menu, and holding again closes it. Tapping the clock and battery opens it by touch. Rows:

- Performance HUD: on or off.
- Frame limit: the screen's highest, 80, 60 or 30, as offered.
- Scaling: MetalFX, Linear, Sharp or FSR.
- Frame generation: on or off, from the next game.
- While frames are made: generation mode and multiplier.
- Brightness.
- In a game: Keyboard.

Each row says when it takes effect, with the session menu's own wording ("From the next game started"). The frame limit takes effect at once only while frames are made, as `useShownRate:` does; otherwise it says so. Changes go through `MetalSessionController`, which applies them to the screen and refreshes the session's `...` menu, so the two always agree. Left and right change a value, A toggles or steps it, and B closes.

## Downloads

The Downloads page lists, in stable order:

- downloads in flight, in the order they started;
- partial downloads on disk, which can be resumed;
- games installed since MetalDeck opened.

A row shows the cover, the name, the phase, bytes done and total, the speed and the time left, with Cancel, Resume or Play. Speed is measured by MetalDeck over the last 5 s of progress during the downloading phases. It starts over when the phase changes or the count goes back. The time left shows once a speed is known. Controller: up and down move by game (focus follows the appid, not the row number), A opens the game's page, X does the row's action, and B goes back. The top bar's download chip now opens this page. A finished install shows a short "Installed" banner.

## Settings

Settings has:

- Steam: the account, which opens the sign-in sheet; sign-out lives there.
- Startup: the animation on or off.
- Games: the quick settings that are saved for the next game, plus Low input lag and Short screen queue.
- System: Diagnostics and Logs.
- About: the version.

The controller moves by row, left and right change values, A opens or toggles, and B goes back.

## Input

`InputContext` gains:

- the startup;
- quick access;
- the Power panel;
- the home's section (home, library, downloads, settings), which replaces the library flag.

`inputTarget` and `guideAction` stay pure and tested, and long press is a time-fed state machine (`GuidePress`). During the startup, any button skips it, so nothing reaches the screens under it. During the fade after a menu closes over a game, input goes nowhere until the guest has the controller again.
