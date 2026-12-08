# MetalDeck

Play the Linux versions of your Steam games on an iPhone or iPad.

MetalDeck signs in to your Steam account, shows your library, downloads the Linux build of a game and runs it. Valve's Steam client never runs. The games run on [Pinguin](https://github.com/raph559/pinguin), an engine that runs Linux programs inside an iOS app: x86-64 code is translated by FEX, ARM64 code runs as it is, and Vulkan and OpenGL are drawn with Metal.

MetalDeck is not on the App Store. You install it yourself with LiveContainer, and it needs JIT, which StikDebug provides.

## What works

- Sign in with a QR code from the Steam mobile app, or with your account name, password and Steam Guard code.
- Your owned games appear on the home screen, sorted into Recent, Installed and Ready to install. The Library lists everything and can search it.
- Downloads go straight from Steam's servers, and you can cancel or uninstall a game from its page.
- Linux games for x86-64 or ARM64 run with Vulkan or OpenGL. Hearts of Iron IV and RimWorld are the games tested most so far.
- In a game, quick access offers a performance overlay, a frame limit, FSR and MetalFX scaling, and frame generation.

Games that only exist for Windows don't run yet.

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

## Playing

Touch works like a mouse. A tap clicks, dragging a finger drags, and a long press right-clicks. Two fingers move the map in strategy games and zoom in or out as you pinch.

A controller (Xbox, PlayStation or MFi) works as an Xbox 360 controller in games that support one. In games that don't, it drives the mouse and keyboard: the left stick moves the pointer, A clicks, X right-clicks, the bumpers scroll, and the right stick and the d-pad send the arrow keys. A PlayStation touchpad works as a laptop touchpad.

Outside a game, X opens the Library, Y opens search, and L1 and R1 switch tabs. In a game, the PS button (or the `...` button on screen) opens quick access, where you can also close the game.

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
