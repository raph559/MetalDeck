<p align="center">
  <img src="docs/icon.png" width="128" alt="MetalDeck's icon: a white M around a blue ball, on black">
</p>

<h1 align="center">MetalDeck</h1>

<p align="center">
  MetalDeck runs the Linux versions of your Steam games on iPhone and iPad.
</p>

<p align="center">
  <a href="https://github.com/raph559/MetalDeck/releases/latest"><img src="https://img.shields.io/github/v/release/raph559/MetalDeck" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/raph559/MetalDeck" alt="Licence: GPL-3.0"></a>
  <a href="#install"><img src="https://img.shields.io/badge/platform-iOS%2026%2B-007AFF?logo=apple&logoColor=white" alt="Platform: iOS 26+"></a>
  <a href="https://ko-fi.com/raph559"><img src="https://img.shields.io/badge/Ko--fi-Support-FF5E5B?logo=ko-fi&logoColor=white" alt="Support on Ko-fi"></a>
</p>

<p align="center">
  <a href="https://github.com/raph559/MetalDeck/releases/latest">Download</a> ·
  <a href="#install">Install</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="#support">Support</a>
</p>

![Tomb Raider (2013) running on iPhone, showing Lara Croft standing in a rainy forest with the performance HUD in the top-left corner (Displayed FPS 52.0, Frame interval 18.6 ms, Process RAM 3003 MiB, RAM headroom 3141 MiB, Thermal state Fair), the ... menu button in the top-right corner, and no on-screen controls](docs/screenshots/in-game.webp)

MetalDeck signs in to your Steam account, downloads the Linux versions of your games straight from Steam's servers, and runs them inside a Steam Deck-style interface without Valve's Steam client. Games run on [Pinguin](https://github.com/raph559/pinguin), an engine that executes Linux binaries inside an iOS app: FEX translates x86-64 code, ARM64 code runs directly, and Metal renders Vulkan and OpenGL.

MetalDeck is not on the App Store. You install it through [LiveContainer](https://github.com/LiveContainer/LiveContainer) and enable JIT with [StikDebug](https://github.com/StikDebug/StikDebug). Windows-only games don't run yet; Hearts of Iron IV, RimWorld, Garry's Mod, and Tomb Raider are playable and the most tested games so far.

## Highlights

**Steam Deck-style library and direct downloads.** Sign in with a QR code from the Steam mobile app or your account credentials, browse your library and Steam collections, and install or update Linux games straight from Steam's servers with live speed graphs and a shared speed limit.

**In-game Quick settings and upscaling.** Open Quick settings mid-game (long press on the PS button, or from the `...` menu) for a performance HUD, frame limits, MetalFX, FSR 1.0, Linear, or Sharp scaling with five render resolution presets (33% to 77%), and in-game frame generation up to x4.

<p>
  <img src="docs/screenshots/home.webp" width="49%" alt="MetalDeck home screen with RimWorld selected in Recent, showing its Play button and details under a top bar with the menu button, MetalDeck logo, Search, Library, and account capsule">
  <img src="docs/screenshots/library.webp" width="49%" alt="Library screen on the Runs Here tab sorted by Most played, showing the side column with All Games, Installed, Runs Here, Favorites, Collections, Settings, and storage beside a grid of covers">
</p>

**Controllers, mouse touch, and customizable on-screen controls.** Use an Xbox, PlayStation, or MFi controller across every menu and game, control mouse-driven games by touch (tap, drag, long-press right-click, two-finger pan, and pinch zoom), or customize on-screen buttons, triggers, sticks, and d-pads per game in the layout editor.

**Built for large games on iPhone and iPad.** When memory runs low, MetalDeck moves part of a game's memory into files that iOS doesn't count against the app's limit. Every screen fits any iPhone or iPad, including narrow iPad windows.

<p>
  <img src="docs/screenshots/editor.webp" width="49%" alt="Layout editor showing RimWorld's controller layout with triggers, bumpers, Back, Guide, Start, sticks, d-pad, and face buttons, and the draggable editor bar at the bottom">
  <img src="docs/screenshots/controller-settings.webp" width="49%" alt="Settings on the Controller category scrolled to the Games card, showing Hearts of Iron IV, People Playground, and Upload Labs on Keyboard and mouse and RimWorld on Controller, each with an Edit button">
</p>

## Install

### Requirements

- An iPhone or iPad running iOS 26 or later. Large games need plenty of memory; MetalDeck is developed on an iPhone 16 Pro.
- [LiveContainer](https://github.com/LiveContainer/LiveContainer) and [StikDebug](https://github.com/StikDebug/StikDebug), set up as StikDebug's guide describes, with LocalDevVPN connected.
- A Steam account that owns the games you want to play.

### Steps

1. Download `MetalDeck-<version>.ipa` from the [latest release](https://github.com/raph559/MetalDeck/releases/latest).
2. Install the IPA in LiveContainer.
3. Open MetalDeck's settings in LiveContainer, turn on JIT, and choose StikDebug's [`legacy.js`](https://github.com/StikDebug/StikDebug/blob/main/StikDebug/Scripts/legacy.js) as its JIT script.
4. Open MetalDeck with **Launch with JIT**.
5. Sign in to Steam, open a game's page, tap **Install** (MetalDeck asks first and shows the space the game takes on a storage bar), then **Play**.

### Notes and troubleshooting

- **First launch:** The first launch takes longer while MetalDeck unpacks its Linux files. The same happens on the first launch after an update that changes them.
- **Sideloading limit:** Free Apple accounts allow only 3 sideloaded apps per device, expired ones included.
- **"LiveContainer is no longer available":** The 7-day signature from a free Apple account has expired. Reinstall LiveContainer with iloader, or refresh it in SideStore.
- **Game page still asks for Launch with JIT:** If you already opened MetalDeck with Launch with JIT, close MetalDeck and open it again the same way.

## Features in detail

### Steam library and game pages

Sign in with a QR code from the Steam mobile app, or with your account name, password, and Steam Guard code. MetalDeck stays signed in. The home screen has three rows: Recent (the ten games played last), Installed (including games still downloading), and Ready to install (Linux games not installed yet).

The Library has five tabs: All Games, Installed, Runs Here, Favorites (kept on the device), and Collections (your Steam collections). You can sort A to Z, by Recently played, or by Most played, filter to games with full controller support, and search with an on-screen keyboard. Long-press a game or press the menu button for its Options menu (Play, Game page, Favorites, Pause download, or Uninstall).

A game page puts Play (or Install, Update, or Resume) beside buttons for controller support, Options (launch options and Favorites), and Pause or Uninstall. It also shows last played date, play time, and size, and explains under the main button when a game cannot start.

Three tabs cover Game Info (how the game starts, description, game details, and screenshots), Media (a full-screen screenshot viewer), and Launch Options (each way the game can start, with "Always start this way"). Descriptions and screenshots stay cached offline for three days. If a game has several launch entries and none is kept, MetalDeck opens a launch options screen showing each command.

![RimWorld game page with Play, last played date, play time, size, controller, settings, and uninstall buttons, the Game Info and Media tabs, and the description with screenshots](docs/screenshots/game-page.webp)

### Downloads and updates

Downloads come straight from Steam's servers, and the Steam Linux Runtime is installed with your first game. The Downloads screen filters by All Downloads, Downloading, Paused, and Completed, and shows Network and Disk speed graphs alongside progress, speed, and time left. Keep MetalDeck on screen while a download is running.

You can pause a download in Downloads, on its game page, or from Library Options. A paused download stays on disk and can be resumed later, even after MetalDeck restarts; it doesn't resume by itself. Downloads also pause while a game is running ("Paused while playing" in Downloads) and go on when it ends. Cancel download (in Downloads) asks first and removes what the download wrote.

One shared speed limit applies to every download at once. Turn Limit download speed on and type a value from 0.1 to 999.9 MB/s, or 1 to 7999 Mbps (with a controller, roll the digits). You can change it in **Settings > General** or beside the graph in Downloads, and switch between MB/s and Mbps under Show speeds in.

MetalDeck checks Steam for updates once signed in and every 30 minutes while no game runs. Games with an update show Update in place of Play; updates run one at a time in Downloads, skip re-reading the parts of a game they leave unchanged, and wait while a game is being played. Updates can be paused, not cancelled, and Update games automatically is on by default in Settings.

![Downloads screen with All Downloads selected in the side column (All Downloads 1, Downloading 1, Paused 0, Completed 0, and 1.3 GB / 25.9 GB storage with 3 installed), showing Network and Disk speed graphs at 11.0 MB/s and 10.8 MB/s with the Limit download speed switch off, and Rocket League downloading at 1% (176 MB of 10.8 GB, about 16 min left) with Pause and Cancel buttons](docs/screenshots/downloads.webp)

### Running games

Games render at your display's full resolution by default, or at a lower preset scaled up, either filling the whole screen or inset clear of the rounded corners.

If there is no internet connection, or no Steam session while Steam for games is on, Play asks before starting whether to play offline (Play anyway): the game can still launch, though online features won't work, games that need Steam online may not start, and Steam won't count the time played.

When a game starts, its cover expands to fill the screen with its logo and what is loading. The `...` button opens the menu so you can stop the launch with Close game. Closing a game ends every process left in its session, including programs started by a launcher script, and returns to the screen it was started from. If a game crashes, doesn't start, or closes right after starting, MetalDeck says so in a message.

### PS menu and Quick settings

A short press on the PS button opens MetalDeck's menu, and a long press opens Quick settings, both in a game and outside one. On touch, the `...` button in the corner opens the same menu in a game and on the launch screen.

In a game, the menu has Resume, Quick settings, Close game, and Power, with a Keyboard button under the status capsule to open or close the iOS keyboard. Outside a game, it has Home, Library, Downloads, Settings, and Power. Power offers Restart the runtime (outside a game, when nothing runs) and Quit MetalDeck.

Quick settings has three tabs, switched with a tap or LB/RB, and reopens on the tab used last:

- **Performance:** Performance HUD (frame rate, frame times, and memory), Frame limit (the screen's highest rate, or 80, 60, or 30 fps when under that rate), and Frame generation (Performance, Balanced, or Quality preset with x2, x3, x4, or Auto multiplier).
- **Screen:** Scaling (Native, or MetalFX, Linear, Sharp, and FSR 1.0), Resolution when below native (Ultra Perf 33%, Performance 50%, Balanced 58%, Quality 67%, or Ultra Quality 77%), Full screen, and Brightness.
- **Controls:** On-screen controls (Automatic, On, or Off), Layout (switching the running game between Controller and Keyboard and mouse at once), Edit on-screen controls, Rumble, and Keyboard.

<p>
  <img src="docs/screenshots/menu.webp" width="49%" alt="In-game menu over RimWorld showing Now Playing RimWorld with Resume, Quick settings, Close game, Power, a bottom status strip (Generation x2, Thermal Nominal, Memory left 4.0 GB), and the account capsule with the Keyboard button under it at the top right">
  <img src="docs/screenshots/quick-settings.webp" width="49%" alt="Quick settings over RimWorld on the Controls tab beside Performance and Screen tabs, showing On-screen controls set to Automatic, Layout set to Controller, Edit on-screen controls, Rumble on, and Keyboard">
</p>

Switching Resolution or Full screen resizes the game's screen at once. Games that draw their interface in fixed pixels show it larger at lower resolutions, and a game that keeps the size it started with stays cropped until you change its resolution in its own options or restart it.

iOS sends the PS button to Apple's Games app unless LiveContainer is added to Home Button Overrides in iOS Settings, under **General > Game Controller** (no app can add itself there). MetalDeck explains this the first time a controller is used on the home screen, and **Settings > Controller > PS button** opens iOS's settings.

### Controls

- **Touch:** On the home screen, tap a cover to focus it and tap the focused cover to open its page. In a game, touch works like a mouse: tap to click, slide a finger to drag, and long-press to right-click. In strategy games, use two fingers to pan the map and pinch to zoom in or out.
- **In-game controllers:** Xbox, PlayStation, and MFi controllers work as an Xbox 360 controller in games that support one, or in any game set to Controller in Settings or Quick settings. In other games, the controller drives the mouse and keyboard: the left stick moves the pointer, A clicks, X right-clicks, the bumpers scroll, and the right stick and d-pad send the arrow keys. A PlayStation touchpad works like a laptop touchpad.
- **Menu navigation:** Outside a game, the controller navigates every screen. On the home screen, A plays, installs, updates, or resumes (and opens the game's page if it cannot start), X opens the game's page, Y opens search, and the menu button opens MetalDeck's menu. In the Library, X opens Sort & filter, Y opens search, B goes back, and the menu button opens a game's Options. L1 and R1 switch tabs in the Library and on game pages, filters in Downloads, and categories in Settings.

### On-screen controls

MetalDeck can draw on-screen controls (buttons, triggers, sticks, and d-pads) over a game. Set On-screen controls to Automatic (shown while no controller is connected), On, or Off in Quick settings or under **Settings > Controller**. They work alongside a connected controller, and touches outside controls still work as the mouse.

Two default layouts use the whole screen: Controller games (for games Steam lists with controller support) and Keyboard and mouse games (keys and mouse for other games). Both default layouts use touch zones instead of fixed sticks: a movement zone on the left side where the stick appears under your finger, swipe aiming on the right side, and quick taps that send a click without moving the view when the cursor is hidden. Under **Settings > Controller**, the Games card lets you switch any installed game between Controller and Keyboard and mouse (or open its own layout with Edit), and **Quick settings > Controls > Layout** switches the running game at once.

Open the layout editor from Quick settings (Edit on-screen controls) while in a game, or from **Settings > Controller** to edit either default layout or an installed game's layout. Drag controls anywhere on the screen, drag the editor's bar out of the way so controls can sit under it, resize controls with the corner handle or a pinch, add or remove controls (including a Keyboard button from the palette to open or close the iOS keyboard), and remap them to controller inputs (including Guide for MetalDeck's menu), mouse buttons, or keyboard keys (up to four at once). You can also set size, opacity, trigger travel, dead zone, mouse speed, stick mode (Fixed, Floating, or Swipe), and d-pad arms. Over a game, save changes for This game or All games of that kind.

### Settings

Settings has five categories:

- **General:** Steam account, Steam for games, automatic updates, the download speed limit, Show speeds in (MB/s or Mbps), and switches for Startup animation, Interface sounds, and Haptics (hidden on devices without haptics).
- **Performance:** Defaults for Quick settings.
- **Controller:** Connected controller and its battery, On-screen controls (mode, Taps on devices with haptics, and default layouts), the Games card for each installed game's layout, the PS button row for iOS's settings, and Rumble.
- **Diagnostics:** Device and MetalDeck details, checks for JIT, FEX, Vulkan, OpenGL, Steam runtime, Steam, and Steam CDN, in-app log viewer, and sharing a redacted report.
- **About:** Version, source code, Pinguin, device summary, and a Support card with a link to [Ko-fi](https://ko-fi.com/raph559).

## Steam for games

Some games need Steam to be running and signed in. For those, turn on **Settings > General > Steam for games**. A game can then see your account, language, and owned games, and Steam shows it as played. Achievements, stats, cloud saves, friends, and multiplayer don't work yet.

This option is off by default and shows a warning before it turns on. MetalDeck answers games itself instead of running Valve's client, which Valve doesn't support, and an unofficial client may put your Steam account at risk. MetalDeck never lets you play games you don't own.

## Reporting a problem

[Open an issue](https://github.com/raph559/MetalDeck/issues/new?template=bug_report.md) and attach a report from **Settings > Diagnostics > Share report** (which packages device details, check results, and logs into one file with your Steam account name and ID removed), or attach MetalDeck's logs from its data folder in LiveContainer, under `Library/Application Support/Pinguin/`:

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

Use `python3 tools/package.py --compatibility` to run the [compatibility checks](tests/README.md)
before making an IPA. They exercise app logic, graphics, memory, sound, input and process
communication with small programs that run without a game or an iOS device.

| Folder | Contents |
| --- | --- |
| `App/` | The iOS app: home screen, library, game pages, sign-in, downloads, game updates, launch screen, game screen, menu, quick settings, and settings (Swift and Objective-C) |
| `Stores/` | Rust Steam client for sign-in, library, Steam collections, downloads, speed limit, update checks, and uninstalls |
| `SteamClient/` | `steamclient.so`, loaded by games when Steam for games is on (C, see `SteamClient/NOTICE.md`) |
| `external/pinguin` | Pinguin engine git submodule |
| `tools/` | `package.py`, which builds the app and packages the IPA |
| `reference/droiddeck/` | DroidDeck's Proton launch scripts, kept for Windows games |

## Support

MetalDeck is free and open source. If you enjoy it, you can buy the author a coffee at [ko-fi.com/raph559](https://ko-fi.com/raph559). The app's About page has the same link.

## Licence and credits

MetalDeck is licensed under the GNU General Public License v3.0 (`LICENSE`).

- Pinguin is licensed under the Apache License 2.0. The IPA includes its licence and notices, along with those of the projects it ships, such as FEX, Mesa (KosmicKrisp and zink), and ANGLE.
- `Stores/` and `reference/droiddeck/` come from [DroidDeck](https://github.com/Droid-Deck/DroidDeck) (GPL-3.0-or-later).
- `SteamClient/` contains no Valve code. `SteamClient/NOTICE.md` explains what its interface tables keep from Proton's `lsteamclient` description.
- The startup sound was made for MetalDeck with ElevenLabs' Sound Effects model on a paid plan. The other interface sounds were synthesized for MetalDeck.
- MetalDeck exists thanks to [LiveContainer](https://github.com/LiveContainer/LiveContainer) and [StikDebug](https://github.com/StikDebug/StikDebug).
