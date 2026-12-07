# MetalDeck native home: library, game page and Play

Date: 2026-12-07. Status: approved 2026-12-07.

## Intent

MetalDeck should feel like a Steam Deck in your pocket. The user wants Steam's way of working and a layout as close to the Deck's as is legal. On Steam's own Deck interface, this phone pays about 3.15 GB of memory, 25 s of start-up and 1.5 to 2.5 CPU cores at idle. MetalDeck therefore draws its own home screen. Steam's client keeps running underneath for the account, Steamworks, cloud saves and downloads.

This document covers the first piece: the library home, the game page and the Play button, on top of a Steam client that runs signed in without its interface. The rest of the approved structure follows in later documents (see Non-goals).

## What exists today (verified on the phone, builds 65 to 73)

- Steam's files hold the whole owned library offline:
  - `appcache/packageinfo.vdf` and `appcache/appinfo.vdf` (binary VDF, appinfo v29 with a string table) list 187 games, 178 of them in owned packages.
  - 56 of the 178 have a native Linux launch entry. The others are Windows-only.
  - Covers are in `appcache/librarycache/<appid>/`. appinfo's `common/library_assets_full` names the hashed path (e.g. `<hash>/library_capsule.jpg`, `<hash>/library_hero.jpg`, `<hash>/logo.png`); older apps have a flat `library_600x900.jpg`. 168 of the 178 owned games have a cover on the phone.
  - `userdata/<id>/config/localconfig.vdf` holds `LastPlayed` and `Playtime` per app. `steamapps/appmanifest_<id>.acf` says what is installed.
- Pinguin (main at 6fbb5d5) can:
  - start the client hidden (`-silent`), let its web helper sign in, then end the helper (`steamWebHelperUntilSignedIn`) and report `steamSignedIn` / `steamSignInChanged`;
  - start an installed game itself (`launchSteamGame:installDir:executable:arguments:directory:exit:`), report `steamGameRunning`, and end the game (`stopSteamGameWithDone:`);
  - quit the client cleanly (`shutdownSteamWaiting:done:`); keep Steam on its Deck update channel.
- Measured on build 73 with Upload Labs (3606890, x86_64 Linux, Godot):
  - signed in 15 s after the client started, helper ended 3 s later;
  - the game's window appears 6 s after Play, runs at 120 fps;
  - Steamworks works: SteamAPI_Init succeeds, stats load, cloud sync runs;
  - the client counts the run: LastPlayed and Playtime in localconfig moved;
  - footprint 1.4 GB signed in and idle, 2.5 GB in game;
  - a full stop (game, then client) takes about 3.5 s.

## Goals

1. The app opens on a native home screen: the library from Steam's files appears at once, before Steam is signed in.
2. Rows, Deck-style:
   - a large "Recent" row (by LastPlayed, the latest first and larger);
   - then "Installed";
   - then "Library" (all owned games).
3. A game page: hero image and logo, Play or Install, playtime, last played, size on disk, and whether it runs on MetalDeck (Linux build or not).
4. Play starts the game through Pinguin's launcher, next to the signed-in client, and shows the game fullscreen. When the game ends, the home comes back.
5. Steam runs signed in, without its web helper, from app start to app exit, and quits cleanly.
6. The home is driven by touch and by the controller; the PS button in a game brings the player back to the game page for now (the side menu comes later).

## Non-goals (later documents)

- The startup animation and the M logo.
- The PS-button side menu (Home, Library, Store, Downloads, Settings, Power) and the quick access menu.
- The Store, Friends and a Downloads page. A game that isn't installed gets one Install button, which opens Steam's own install dialog (see Install below); browsing and buying stay in a later document.
- Windows-only games (Proton, milestone 4). They appear in "Library" with "Needs Windows support", and Play is disabled.
- Collections, search, sorting options, per-game settings.
- A native sign-in screen: the first sign-in uses Steam's own window (see Lifecycle).

## Anti-goals

- No Valve trade dress: no Steam or Steam Deck names or logos as our branding, no copy of Valve's graphics, icons, sounds, colours or exact layout. Game covers and logos from Steam's cache are the publishers' art and are fine, as in every launcher.
- No second Steam login or download system of our own (`Stores/` stays unused here).
- No look that has to be thrown away when the side menu and quick access arrive.

## Constraints

- AGENTS.md: engine work goes to Pinguin; MetalDeck's code lives in `App/`. `main`, the app delegate and the scene delegate stay Objective-C, and the SwiftUI home stays one replaceable view controller. Zero warnings.
- One engine and one guest session per process; JIT is authorised once per launch. Without JIT, the home can still read the library but cannot start Steam.
- iOS pauses the guest when the app leaves the foreground.
- Landscape only, fullscreen.

## Approaches considered

1. **Steam's own Deck interface** (`-gamepadui`). It works: Upload Labs launched from it at 115–120 fps. It costs about 3.15 GB at idle, 25 s to start and 1.5–2.5 cores. Dropped for the cost.
2. **Native home driving Steam through `steam://` URLs** (the pipe, Pinguin 6077d7a). The client reads the URLs. But every launch step ("ShowLaunchOption", "ShowInterstitials", "CreatingProcess") waits for the web UI's `Apps.ContinueGameAction`, so without the helper a launch never completes. With the helper running it works, at 2.4–2.7 GB.
3. **Native home with Pinguin's launcher** (chosen by the user, "Lanceur maison"). The client signs in with its helper, then runs without it. The engine starts games the way the client does (compat-exec, SteamAppId, SteamGameId). Cost: 1.4 GB idle, 2.5 GB in game. Risk: games with SteamStub DRM may relaunch through Steam and need its UI.
4. **Our own Steam client** (`Stores/`, DroidDeck's crate) for the library and downloads. Dropped: a second login and a second download system, and Steam's files already hold the library.

## Design

### Lifecycle

- **App opens.** The home reads Steam's files and shows the library. If Steam isn't installed, the home shows the existing "Install Steam" flow.
- **Steam starts at once,** in the background, when the app opens with JIT.
  - It uses the desktop client, not `-steamdeck`, because a Deck-mode client without its UI doesn't read the pipe.
  - It doesn't need `-silent`, because its X screen isn't shown while the home is in front.
  - Settings: `steamWebHelperUntilSignedIn = YES`, CPU web helper, `--enable-low-end-device-mode`.
- **Play** is enabled for an installed Linux game once `steamSignedIn` is YES. Before that, the page shows "Connecting to Steam…".
- **No saved sign-in or an expired token.** The helper stays until the client is signed in. If `steamSignedIn` is still NO after a time limit (my proposal: 45 s from the client's start), the home shows a "Sign in to Steam" button.
  - The button presents the same background client's X screen; nothing restarts. It calls `showSteamWindow`, and Steam's own sign-in window is there.
  - Once `steamSignedIn` turns YES, the engine ends the helper, and the home comes back on its own.
  - A client that stays offline with a saved sign-in looks the same to the home: Play stays disabled with "Steam is offline". *(My call; offline play is a later topic.)*
- **Knowing whether JIT is there.** The library shows at once and Play starts greyed. `checkJIT:` (Pinguin 58eab49) answers once StikDebug has authorised or refused the code memory, a few seconds after launch. Steam starts in the background only on YES; on NO, Play stays greyed with the "Launch with JIT" hint.
- **Quitting.** iOS gives no reliable callback when an app is closed, and a backgrounded app's guest is paused, so it can't quit Steam then. The home gets a Quit item in its top-bar menu, which closes the game (`stopSteamGameWithDone:`), then the client (`shutdownSteamWaiting:8`), then the engine, and then leaves the app. An app killed by iOS or swiped away exits uncleanly; the next start then re-extracts the client (about 25 s), until Pinguin finds why the bootstrapper reads "installed version 0". *(My call.)*
- **Steam's screen size.** The client's X screen is every game's resolution. It uses the whole display at 800 lines, the shape the Deck interface had (1736x800 on this iPhone), because the user asked twice for real fullscreen. Upload Labs ran at 115–120 fps at that size on build 63. The size is computed from the window scene's bounds at app start, before any session view is on screen.
- **Without JIT.** The library shows; Play is disabled with "Open MetalDeck with Launch with JIT".

### Library reader (Swift, `App/`)

- Parse the binary VDF in Swift: appinfo v29 with its string table, and packageinfo. Parse the text VDF for localconfig, appmanifest and libraryfolders.
- **Owned games:** `type == game`, and either listed in a package of `packageinfo.vdf` other than package 0, or listed in package 0 (the free-for-everyone package, e.g. Team Fortress 2, Dota 2) with a LastPlayed in localconfig. That rule mirrors Steam, which shows free games once played. On this phone it gives the 178 figure plus the free games played. Library folders come from `libraryfolders.vdf`. *(My call.)*
- For each game:
  - name;
  - cover, hero and logo paths from `library_assets_full`, falling back to the flat names;
  - LastPlayed and Playtime from localconfig;
  - installed, size and install dir from the appmanifest;
  - the launch entry.
- **Launch entry:** among the `config/launch` entries whose oslist includes linux, or that have no oslist and an executable that isn't `.exe`/`.bat`: the first with no type or type `default`, else the first of type `none`, else the first `optionN`. Server, editor, VR, safe-mode, benchmark and other typed entries never count. A game without one is Windows-only. *(Revised after the final review: about 11 owned Linux games have only a `none` or `option1` entry.)*
- **Refresh** when the home appears and after a game ends: Steam rewrites localconfig on its own schedule.
- **Art:** local only for now. The 10 owned games with no cached cover show a generated tile with the name. Downloading art from Steam's CDN is left to the builder (optional).

### Screens

The look is our own: a dark theme (background #101216) with one accent for buttons and the selection, a deep blue (#1f6fd1), close to the logo's ball but not Steam's colours. The layout is in `docs/superpowers/specs/2026-12-07-native-home-mockup.html`: the home, the game page, the Install and Windows-only states, the connecting state and the sign-in prompt. It is binding for structure and order, not for pixel sizes. The top bar's "M" is a placeholder letter in a circle until the logo (a non-goal here) is made.

The user's direction on approval: "fait juste en sorte que ce soit grave beau et dans l'idée de Steam". It has to be really beautiful and feel like Steam: a console library where the game art fills the screen, everything works from the controller, and nothing gets between the player and Play. Within the anti-goals, that means:

- **Art first.** The covers are the interface. The selected game's hero fills the home's background, blurred and darkened under a gradient so the text stays readable. It cross-fades when the selection moves. Covers are large, in the 2:3 capsule shape, with rounded corners and a soft shadow.
- **Focus you can feel.** The selected cover grows (about 1.1×) with an accent glow, on a spring animation (about 0.3 s, no bounce past the target). Rows scroll so the selection stays in view, and the row title of the focused row brightens. A light haptic on each focus move, a stronger one on Play.
- **Smooth everywhere.** Every change animates; nothing pops in. Covers are decoded and downsampled off the main thread and cached, so scrolling holds the display's frame rate (120 Hz on ProMotion). Missing art shows a placeholder that fades to the image, never an empty frame.
- **Depth.** The top bar is a translucent material over the art. The game page is a full-bleed hero with the logo over it, a large accent Play button, and the facts (playtime, last played, size) in a quiet row underneath.
- **Type.** The system font (SF Pro): display weights for titles, at most three sizes per screen, monospaced digits for times and sizes, no all-caps labels.
- **Generated tiles** for games with no cover use a dark gradient seeded from the appid, with the name set in the display font, so they sit well next to real covers.
- **Sound:** none for now. Valve's interface sounds are excluded by the anti-goals; our own come with the startup animation.

Screen by screen:

- **Home:**
  - the top bar shows Steam's state (connecting / signed in / not signed in), the time and the battery;
  - the rows scroll horizontally, and the home scrolls vertically;
  - the selected cover is enlarged, with the accent glow.
- **Game page:** hero, logo (or the name), Play / "Not installed" / "Needs Windows support", playtime, last played, size.
- **In game:** the existing session screen (Screen, HUD, `...` menu). When the game exits, or after "Close the game" from the menu, it returns to the game page.

### Install

1. Install on a game page calls `restoreSteamWebHelper`.
2. Then it waits for the helper to come back. Pinguin estimates 10–20 s; the page shows "Opening Steam…".
3. Then it sends `steam://install/<appid>` and puts the session screen in front, showing Steam's own install dialog.
4. When the player leaves the screen (B or the `...` menu), `stopSteamWebHelper` ends the helper again and the home comes back.

Whether the download keeps going without the helper is not verified. The game page reads progress from the appmanifest (`StateFlags`, `BytesDownloaded`, `BytesToDownload`). If downloads stop without the helper, the helper stays until the download ends.

### Input

- **Touch** works everywhere.
- **Controller navigation** of the home: D-pad or stick to move, A to open or play, B to go back. It uses Pinguin's Gamepad switch (1626f2c):
  - `pinguin_gamepad_set_guest_input(false)` while the home is in front, `true` while a game is on screen;
  - `pinguin_gamepad_set_listener` drives the home's selection;
  - `pinguin_gamepad_set_guide_handler` is set for the app's whole life. In a game, PS turns guest input off and shows the game page over the game. Resume turns it back on; Close ends the game.
- The app must not replace the pad's `valueChangedHandler`, which the engine owns.

### Session controller changes

`MetalSessionController` today presents a fullscreen session and starts it.

- It is split into:
  - a background Steam service that starts and stops the client;
  - the fullscreen screen, presented only while a game runs.
- The X server and the client run while the home is in front; the home is drawn over them by UIKit, not in the guest.

### Pinguin pieces this relies on (main at 58eab49, compiled, not yet run on a phone)

1. `restoreSteamWebHelper` brings the real helper back on a running client. The client restarts a dead helper by itself, as seen in build 73.
2. The Gamepad switch: guest input on and off, the Guide handler, and the listener.
3. `jitAvailable` and `checkJIT:` (58eab49).

### What happens to today's home

- **The new home replaces the list.** The top bar's menu holds:
  - "Steam" (shows the background client's screen, with its helper restored);
  - Diagnostics;
  - Logs;
  - Quit.
- **Diagnostics need the one guest session,** so starting a check or test session first quits Steam cleanly. When it ends, Steam starts again in the background. *(My call.)*
- **Removed:**
  - the two "Steam Deck interface (test)" sessions;
  - "Steam hidden (test)";
  - the "Steam commands (test)" menu;
  - the `steam://open/main` probe.
- **Autorun (tools/device.py) keeps its check names.** Its Steam entries become `play:<appid>`: wait for sign-in, then launch that game. When an autorun is pending, Steam's background start waits for it. *(My call.)*

### README

The README's roadmap items 1 and 2 describe launching without the Steam client and porting `Stores/`. They are replaced by this design: the client stays signed in, and the engine launches games.

## Verified and not yet verified

- **Verified:** everything in "What exists today", on one Linux game (Upload Labs).
- **Not verified:**
  - other Linux games, in particular Source and Unity titles and games with SteamStub DRM;
  - games that read their install path or arguments in other ways;
  - build 74's controller fix (Steam's HIDAPI loop);
  - Pinguin 1626f2c's `restoreSteamWebHelper` and Gamepad switch, and whether downloads continue without the helper;
  - a client whose token has expired;
  - several library folders;
  - how long a session with the client running in the background lasts on battery.

## Left to the builder

- The Swift structure of the reader and the views, file names, caching of parsed data.
- Exact sizes, spacing and colours, within the anti-goals.
- Whether art downloads from Steam's CDN are worth adding now.
- The sign-in time limit (45 s proposed).
