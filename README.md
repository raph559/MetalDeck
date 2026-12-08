<p align="center">
  <img src="docs/icon.png" width="128" alt="MetalDeck's icon: a white M around a blue ball, on black">
</p>

<h1 align="center">MetalDeck</h1>

<p align="center">
  Play the Linux versions of your Steam games on an iPhone or iPad.
  <br>
  <a href="https://github.com/raph559/MetalDeck/releases/latest">Download</a> · <a href="#install">Install</a> · <a href="CHANGELOG.md">Changelog</a>
</p>

MetalDeck signs in to your Steam account, shows your library, downloads the Linux build of a game and runs it. Valve's Steam client never runs. The games run on [Pinguin](https://github.com/raph559/pinguin), an engine that runs Linux programs inside an iOS app: x86-64 code is translated by FEX, ARM64 code runs as it is, and Vulkan and OpenGL are drawn with Metal.

MetalDeck is not on the App Store. You install it yourself with LiveContainer, and it needs JIT, which StikDebug provides.

![MetalDeck's home screen: recent games in a row, with the side menu, search, the Library, the Steam account, the time and the battery at the top](docs/screenshots/home.jpg)

## Features

### Your Steam library

- Sign in with a QR code from the Steam mobile app, or with your account name, password and Steam Guard code. MetalDeck stays signed in.
- The home screen shows your recent games, the ones installed and the ones ready to install. The Library lists every game you own in three tabs (Installed, Runs here, All games), sorted by name, last played or playtime, with search.
- Each game has a page with its developer, release date, reviews, controller support, languages and download size, plus Steam's description, genres and screenshots. A page you've opened keeps its description and screenshots offline for three days.
- Downloads come straight from Steam's servers. You follow them on the home screen and in Downloads, cancel them, or uninstall a game from its page. The Steam Linux Runtime that many games need is installed with the first one.

<p>
  <img src="docs/screenshots/library.jpg" width="49%" alt="The Library's Installed tab, with four games and the Runs here and All games tabs">
  <img src="docs/screenshots/game-page.jpg" width="49%" alt="Hearts of Iron IV's page, with Play, Uninstall, the launch option, last played, playtime and size">
</p>

### Running games

- Linux games built for x86-64 run through FEX, and ARM64 ones run directly. Vulkan and OpenGL games are drawn with Metal.
- A game gets a screen at your display's full resolution, either over the whole display or kept clear of its rounded corners.
- Large games can use more memory than iOS gives an app: when the app runs low, MetalDeck keeps part of a game's memory in files that iOS doesn't count against it.
- Hearts of Iron IV and RimWorld are the games tested most so far. Games that only exist for Windows don't run yet.

![Hearts of Iron IV running at 60 frames a second, with the performance HUD in the corner](docs/screenshots/in-game.jpg)

### Quick access in a game

In a game, the PS button opens MetalDeck's menu over it (Resume, Quick settings, Close the game, Power). Hold PS to go straight to quick access:

- a performance HUD with the frame rate, frame times, memory, GPU load and thermal state;
- a frame limit: the screen's highest rate, 80, 60 or 30 frames a second;
- scaling with MetalFX, FSR 1.0, Sharp or Linear;
- frame generation (Performance, Balanced or Quality, at x2, x3, x4 or Auto), which you can turn on or off while you play;
- full screen, rumble, brightness, and an on-screen keyboard that types into the game.

Full screen changes the game's screen at once. A game that keeps the size it started with stays cut until you pick the new resolution in its own options or restart it.

On touch, the `...` button at the top right of a game holds the game settings and Close the game.

### Controls

Touch works like a mouse. A tap clicks, dragging a finger drags, and a long press right-clicks. Two fingers move the map in strategy games and zoom in or out as you pinch.

A controller (Xbox, PlayStation or MFi) works as an Xbox 360 controller in games that support one. In games that don't, it drives the mouse and keyboard: the left stick moves the pointer, A clicks, X right-clicks, the bumpers scroll, and the right stick and the d-pad send the arrow keys. A PlayStation touchpad works as a laptop touchpad.

Outside a game, the controller moves through every screen: X opens the Library, Y opens search, and L1 and R1 switch tabs.

### The rest

- A startup animation with its own sound and haptics, and soft sounds and haptics across the interface. Each has its own switch in Settings.
- Settings also holds Diagnostics (the engine's self-test, Vulkan and FEX checks, and test sessions) and MetalDeck's logs.

## What you need

- An iPhone or iPad on iOS 26 or later. Big games need a lot of memory; MetalDeck is developed on an iPhone 16 Pro.
- [LiveContainer](https://github.com/LiveContainer/LiveContainer) and [StikDebug](https://github.com/StikDebug/StikDebug), set up the way StikDebug's guide describes, with LocalDevVPN connected.
- A Steam account that owns the games you want to play.

## Install

1. Download `MetalDeck-<version>.ipa` from the [latest release](https://github.com/raph559/MetalDeck/releases/latest).
2. Install it in LiveContainer.
3. In MetalDeck's settings in LiveContainer, turn on JIT and choose StikDebug's `legacy.js` as its JIT script.
4. Open MetalDeck with **Launch with JIT**.
5. Sign in to Steam, open a game's page, tap **Install**, then **Play**.

The first launch unpacks MetalDeck's Linux files, and so does the first launch after an update that changes them, so those take longer.

If a game's page asks you to open MetalDeck with Launch with JIT although you did, close MetalDeck and open it again the same way.

## Steam for games

Some games need Steam to be running and signed in. Turn on **Settings, Steam, Steam for games** for those. A game then sees your account, your language and the games you own, and Steam shows it as played. Achievements, stats, cloud saves, friends and multiplayer don't work yet.

This is off until you turn it on. MetalDeck answers games itself instead of running Valve's client, which Valve doesn't support, and an unofficial client may put your Steam account at risk. MetalDeck never unlocks games you don't own.

## Reporting a problem

[Open an issue](https://github.com/raph559/MetalDeck/issues/new?template=bug_report.md) and attach MetalDeck's logs. They are in MetalDeck's data folder in LiveContainer, under `Library/Application Support/Pinguin/`: `MetalDeck.log`, `NativeSession.log` and `NativeHost.log`. They contain your Steam account name and ID, which you can remove first.

## Building from source

Clone with `--recursive`. The build runs on Linux or in WSL and needs:

- an iPhoneOS SDK installed as a Swift SDK (`~/.swiftpm/swift-sdks`), or `IPHONEOS_SDK` set to its folder;
- swiftly's Swift and clang first on `PATH` (Ubuntu's own clang can't read the iPhoneOS 27 SDK headers);
- Rust with the `aarch64-apple-ios` target, for `Stores/`;
- Pinguin's guest root and toolchain, built as Pinguin's [iOS README](external/pinguin/ios/README.md) explains. They go to `~/.cache/pinguin`.

```sh
export PATH="$HOME/.local/share/swiftly/bin:$HOME/.cargo/bin:$PATH"
python3 tools/package.py --check     # compile what changed and link the app
python3 tools/package.py             # build/MetalDeck-<version>.ipa
```

| Folder | What it holds |
| --- | --- |
| `App/` | The app: the home screen, the library, sign-in, downloads, the game screen and its menu (Swift and Objective-C) |
| `Stores/` | The Steam client in Rust: sign-in, library, downloads, uninstalls |
| `SteamClient/` | `steamclient.so`, which games load when Steam for games is on (C, see `SteamClient/NOTICE.md`) |
| `external/pinguin` | The Pinguin engine, a git submodule |
| `tools/` | `package.py`, which builds the app and the IPA |
| `reference/droiddeck/` | DroidDeck's Proton launch scripts, kept for Windows games |

## Licence and credits

MetalDeck is licensed under the GNU General Public License v3.0 (`LICENSE`).

- Pinguin is licensed under the Apache License 2.0. The IPA includes its licence and notices, and those of the projects it ships, such as FEX, Mesa (KosmicKrisp and zink) and ANGLE.
- `Stores/` and `reference/droiddeck/` come from [DroidDeck](https://github.com/Droid-Deck/DroidDeck) (GPL-3.0-or-later).
- `SteamClient/` contains no Valve code. `SteamClient/NOTICE.md` explains what its interface tables keep from Proton's `lsteamclient` description.
- The startup sound was made for MetalDeck with ElevenLabs' Sound Effects model on a paid plan. The other interface sounds were synthesized for MetalDeck.
- MetalDeck exists thanks to [LiveContainer](https://github.com/LiveContainer/LiveContainer) and [StikDebug](https://github.com/StikDebug/StikDebug).
