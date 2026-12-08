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

### Steam library and downloads

Sign in with a QR code from the Steam mobile app, or enter your account name, password, and Steam Guard code. MetalDeck stays signed in.

The home screen groups your recent, installed, and ready-to-install games. Open the Library to browse everything you own across three tabs (Installed, Runs here, All games), with search and sorting by name, last played, or playtime.

Each game page shows the developer, release date, reviews, controller support, languages, download size, genres, Steam description, and screenshots. Descriptions and screenshots stay cached offline for three days after you open a page.

Downloads come straight from Steam's servers. Track or cancel them from the home screen or the Downloads view, and uninstall games from their page. The Steam Linux Runtime that many games need is installed with your first game.

<p>
  <img src="docs/screenshots/library.jpg" width="49%" alt="Library screen on the Installed tab showing four games alongside the Runs here and All games tabs">
  <img src="docs/screenshots/game-page.jpg" width="49%" alt="Hearts of Iron IV game page with Play and Uninstall buttons, the launch option, last played date, playtime, and size">
</p>

### Running games

Games render at your display's full resolution, either filling the whole screen or inset clear of the rounded corners.

Large games can need more memory than iOS gives a single app. When memory runs low, MetalDeck moves part of a game's memory into files that iOS doesn't count against the app's limit.

![Hearts of Iron IV running at 60 frames per second with the performance HUD in the top-left corner](docs/screenshots/in-game.jpg)

### In-game menu and quick access

During play, a short press on the PS button opens MetalDeck's menu over the game (Resume, Quick settings, Close the game, Power). Hold the PS button to open quick access directly:

- Performance HUD showing frame rate, frame times, memory, GPU load, and thermal state
- Frame limit set to the screen's highest rate, 80, 60, or 30 fps
- Scaling with MetalFX, FSR 1.0, Sharp, or Linear
- Frame generation (Performance, Balanced, or Quality at x2, x3, x4, or Auto), which can be turned on or off during play
- Full screen, rumble, brightness, and an on-screen keyboard that types into the game

Switching full screen resizes the game's screen at once. A game that keeps the size it started with stays cropped until you change its resolution in its own options or restart it.

On touch, the `...` button at the top right of a game opens the game settings and Close the game.

### Controls

Touch works like a mouse: tap to click, slide a finger to drag, and long-press to right-click. In strategy games, use two fingers to pan the map and pinch to zoom in or out.

Xbox, PlayStation, and MFi controllers work as an Xbox 360 controller in games that support one. In games that don't, the controller drives the mouse and keyboard: the left stick moves the pointer, A clicks, X right-clicks, the bumpers scroll, and the right stick and d-pad send the arrow keys. A PlayStation touchpad works like a laptop touchpad.

Outside a game, the controller navigates every screen: X opens the Library, Y opens search, and L1 and R1 switch tabs.

### Settings and diagnostics

MetalDeck includes a startup animation with its own sound and haptics, along with soft sounds and haptics across the interface. Each has its own switch in Settings, which also holds Diagnostics (the engine self-test, Vulkan and FEX checks, and test sessions) and MetalDeck's logs.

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
5. Sign in to Steam, open a game's page, tap **Install**, then **Play**.

The first launch takes longer while MetalDeck unpacks its Linux files. The same happens on the first launch after an update that changes them.

If a game page still asks you to open MetalDeck with Launch with JIT even though you already did, close MetalDeck and open it again the same way.

## Steam for games

Some games need Steam to be running and signed in. For those, turn on **Settings > Steam > Steam for games**. A game can then see your account, language, and owned games, and Steam shows it as played. Achievements, stats, cloud saves, friends, and multiplayer don't work yet.

This option is off by default. MetalDeck answers games itself instead of running Valve's client, which Valve doesn't support, and an unofficial client may put your Steam account at risk. MetalDeck never lets you play games you don't own.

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
| `App/` | The iOS app: home screen, library, sign-in, downloads, game screen, and in-game menu (Swift and Objective-C) |
| `Stores/` | Rust Steam client for sign-in, library, downloads, and uninstalls |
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
