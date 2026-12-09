<p align="center">
  <img src="docs/icon.png" width="128" alt="MetalDeck's icon: a white M around a blue ball, on black">
</p>

<h1 align="center">MetalDeck</h1>

<p align="center">
  Play the Linux versions of your Steam games on an iPhone or iPad.
  <br>
  <a href="https://github.com/raph559/MetalDeck/releases/latest">Download</a> · <a href="#install">Install</a> · <a href="CHANGELOG.md">Changelog</a>
</p>

MetalDeck signs in to your Steam account, shows your library, downloads the Linux build of a game, and runs it without Valve's Steam client. Games run on [Pinguin](https://github.com/raph559/pinguin), an engine that executes Linux binaries inside an iOS app: FEX translates x86-64 code, ARM64 code runs directly, and Metal renders Vulkan and OpenGL.

MetalDeck is not on the App Store. You install it through LiveContainer and enable JIT with StikDebug. Windows-only games don't run yet; Hearts of Iron IV and RimWorld are the most tested games so far.

![MetalDeck home screen showing a row of recent games below a top bar with the menu button, search, Library, Steam account, time, and battery](docs/screenshots/home.jpg)

## Features

### Steam library and game pages

Sign in with a QR code from the Steam mobile app, or with your account name, password, and Steam Guard code. MetalDeck stays signed in. The home screen has three rows: Recent (the ten games played last), Installed (including games still downloading), and Ready to install (Linux games not installed yet).

The Library has five tabs: All Games, Installed, Runs Here, Favorites (kept on the device), and Collections (your Steam collections). You can sort A to Z, by Recently played, or by Most played, filter to games with full controller support, and search with an on-screen keyboard. Long-press a game or press the menu button for its Options menu (Play, Game page, Favorites, Pause download, or Uninstall).

A game page puts Play (or Install, Update, or Resume) beside buttons for controller support, Options (launch options and Favorites), and Pause or Uninstall. It also shows last played date, play time, and size, and explains under the main button when a game cannot start.

Three tabs cover Game Info (how the game starts, description, game details, and screenshots), Media (a full-screen screenshot viewer), and Launch Options (each way the game can start, with "Always start this way"). Descriptions and screenshots stay cached offline for three days. If a game has several launch entries and none is kept, MetalDeck opens a launch options screen showing each command.

<p>
  <img src="docs/screenshots/library.jpg" width="49%" alt="Library screen on the Installed tab showing four games alongside the Runs here and All games tabs">
  <img src="docs/screenshots/game-page.jpg" width="49%" alt="Hearts of Iron IV game page with Play and Uninstall buttons, the launch option, last played date, playtime, and size">
</p>

### Downloads and updates

Downloads come straight from Steam's servers, and the Steam Linux Runtime is installed with your first game. The Downloads screen filters by All Downloads, Downloading, Paused, and Completed, and shows progress, speed, and time left. Keep MetalDeck on screen while a download is running.

You can pause a download in Downloads, on its game page, or from Library Options. A paused download stays on disk and you can resume it later, even after MetalDeck restarts; it doesn't resume by itself. Cancel download (in Downloads) asks first and removes what the download wrote.

One shared speed limit applies to every download at once. Choose No limit, 1, 2, 5, or 10 MB/s, or type a value in MB/s to a tenth on a keypad (from 500 KB/s to 999.9 MB/s). You can change it in Settings, beside the running download's speed, or in a download's Options.

MetalDeck checks Steam for updates once signed in and every 30 minutes while no game runs. Games with an update show Update in place of Play; updates run one at a time in Downloads, and a game being played waits for its update. Updates can be paused, not cancelled, and Update games automatically is on by default in Settings.

### Running games

Games render at your display's full resolution, either filling the whole screen or inset clear of the rounded corners.

When a game starts, its cover expands to fill the screen with its logo and what is loading. The `...` button opens the menu so you can stop the launch with Close game. Closing a game ends every process left in its session, including programs started by a launcher script, and returns to the screen it was started from.

Large games can need more memory than iOS gives a single app. When memory runs low, MetalDeck moves part of a game's memory into files that iOS doesn't count against the app's limit.

![Hearts of Iron IV running at 60 frames per second with the performance HUD in the top-left corner](docs/screenshots/in-game.jpg)

### PS menu and Quick settings

A short press on the PS button opens MetalDeck's menu, and a long press opens Quick settings, both in a game and outside one. On touch, the `...` button in the corner opens the same menu in a game and on the launch screen.

In a game, the menu has Resume, Quick settings, Close game, and Power. Outside a game, it has Home, Library, Downloads, Settings, and Power. Power offers Restart the runtime (outside a game, when nothing runs) and Quit MetalDeck.

Quick settings holds:

- Performance HUD showing frame rate, frame times, and memory
- Frame limit set to the screen's highest rate, or 80, 60, or 30 fps when under that rate
- Scaling with MetalFX, Linear, Sharp, or FSR 1.0
- Full screen
- Frame generation (on or off during play; when on, Performance, Balanced, or Quality preset with x2, x3, x4, or Auto multiplier)
- Rumble, brightness, and an on-screen keyboard while in a game

Switching full screen resizes the game's screen at once. A game that keeps the size it started with stays cropped until you change its resolution in its own options or restart it.

iOS sends the PS button to Apple's Games app unless LiveContainer is added to Home Button Overrides in iOS Settings, under **General > Game Controller** (no app can add itself there). MetalDeck explains this the first time a controller is used on the home screen, and **Settings > Controller > PS button** opens iOS's settings.

### Controls

On the home screen, tap a cover to focus it and tap the focused cover to open its page. In a game, touch works like a mouse: tap to click, slide a finger to drag, and long-press to right-click. In strategy games, use two fingers to pan the map and pinch to zoom in or out.

Xbox, PlayStation, and MFi controllers work as an Xbox 360 controller in games that support one. In games that don't, the controller drives the mouse and keyboard: the left stick moves the pointer, A clicks, X right-clicks, the bumpers scroll, and the right stick and d-pad send the arrow keys. A PlayStation touchpad works like a laptop touchpad.

Outside a game, the controller navigates every screen. On the home screen, A plays, installs, updates, or resumes (and opens the game's page if it cannot start), X opens the game's page, Y opens search, and the menu button opens MetalDeck's menu.

In the Library, X opens Sort & filter, Y opens search, B goes back, and the menu button opens a game's Options. L1 and R1 switch tabs in the Library and on game pages, filters in Downloads, and categories in Settings.

### Settings

Settings has five categories: General, Performance, Controller, System, and About. General holds your Steam account, Steam for games, automatic updates, the download speed limit, and switches for Startup animation, Interface sounds, and Haptics.

Performance sets the defaults for Quick settings, and Controller shows the connected controller, its battery, and the PS button row for iOS's settings. System holds engine diagnostics and logs (with a share button), and About shows the version, source code, Pinguin, and device details.

## Install

You need:

- An iPhone or iPad running iOS 26 or later. Large games need plenty of memory; MetalDeck is developed on an iPhone 16 Pro.
- [LiveContainer](https://github.com/LiveContainer/LiveContainer) and [StikDebug](https://github.com/StikDebug/StikDebug), set up as StikDebug's guide describes, with LocalDevVPN connected.
- A Steam account that owns the games you want to play.

Steps:

1. Download `MetalDeck-<version>.ipa` from the [latest release](https://github.com/raph559/MetalDeck/releases/latest).
2. Install the IPA in LiveContainer.
3. Open MetalDeck's settings in LiveContainer, turn on JIT, and choose StikDebug's `legacy.js` as its JIT script.
4. Open MetalDeck with **Launch with JIT**.
5. Sign in to Steam, open a game's page, tap **Install** (MetalDeck asks first and shows the space the game takes on a storage bar), then **Play**.

The first launch takes longer while MetalDeck unpacks its Linux files. The same happens on the first launch after an update that changes them.

If a game page still asks you to open MetalDeck with Launch with JIT even though you already did, close MetalDeck and open it again the same way.

## Steam for games

Some games need Steam to be running and signed in. For those, turn on **Settings > General > Steam for games**. A game can then see your account, language, and owned games, and Steam shows it as played. Achievements, stats, cloud saves, friends, and multiplayer don't work yet.

This option is off by default and shows a warning before it turns on. MetalDeck answers games itself instead of running Valve's client, which Valve doesn't support, and an unofficial client may put your Steam account at risk. MetalDeck never lets you play games you don't own.

## Reporting a problem

[Open an issue](https://github.com/raph559/MetalDeck/issues/new?template=bug_report.md) and attach MetalDeck's logs from its data folder in LiveContainer, under `Library/Application Support/Pinguin/`:

- `MetalDeck.log` (and `MetalDeck.previous.log` if the problem happened on the previous launch)
- `NativeSession.log`
- `NativeHost.log`

These files contain your Steam account name and ID; you can remove those lines before uploading.

## Building from source

Clone the repository with `--recursive`. The build runs on Linux or in WSL and needs:

- An iPhoneOS SDK installed as a Swift SDK (`~/.swiftpm/swift-sdks`), or `IPHONEOS_SDK` set to its folder
- swiftly's Swift and clang first on `PATH` (Ubuntu's own clang can't read the iPhoneOS 27 SDK headers)
- Rust with the `aarch64-apple-ios` target, for `Stores/`
- Pinguin's guest root and toolchain, built as Pinguin's [iOS README](external/pinguin/ios/README.md) explains, in `~/.cache/pinguin`

```sh
export PATH="$HOME/.local/share/swiftly/bin:$HOME/.cargo/bin:$PATH"
python3 tools/package.py --check     # compile what changed and link the app
python3 tools/package.py             # build/MetalDeck-<version>.ipa
```

| Folder | Contents |
| --- | --- |
| `App/` | The iOS app: home screen, library, game pages, sign-in, downloads, game updates, launch screen, game screen, menu, quick settings, and settings (Swift and Objective-C) |
| `Stores/` | Rust Steam client for sign-in, library, Steam collections, downloads, speed limit, update checks, and uninstalls |
| `SteamClient/` | `steamclient.so`, loaded by games when Steam for games is on (C, see `SteamClient/NOTICE.md`) |
| `external/pinguin` | Pinguin engine git submodule |
| `tools/` | `package.py`, which builds the app and packages the IPA |
| `reference/droiddeck/` | DroidDeck's Proton launch scripts, kept for Windows games |

## Licence and credits

MetalDeck is licensed under the GNU General Public License v3.0 (`LICENSE`).

- Pinguin is licensed under the Apache License 2.0. The IPA includes its licence and notices, along with those of the projects it ships, such as FEX, Mesa (KosmicKrisp and zink), and ANGLE.
- `Stores/` and `reference/droiddeck/` come from [DroidDeck](https://github.com/Droid-Deck/DroidDeck) (GPL-3.0-or-later).
- `SteamClient/` contains no Valve code. `SteamClient/NOTICE.md` explains what its interface tables keep from Proton's `lsteamclient` description.
- The startup sound was made for MetalDeck with ElevenLabs' Sound Effects model on a paid plan. The other interface sounds were synthesized for MetalDeck.
- MetalDeck exists thanks to [LiveContainer](https://github.com/LiveContainer/LiveContainer) and [StikDebug](https://github.com/StikDebug/StikDebug).
