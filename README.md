# MetalDeck

MetalDeck is a handheld game launcher for iPhone and iPad. It signs in to Steam, lists owned games, and downloads Linux builds natively through its Rust `Stores/` crate, and runs Linux games on the [Pinguin](https://github.com/raph559/pinguin) engine: ARM64 Linux programs run natively through the JIT that iOS grants to a debugged app, x86 programs run under FEX, and Vulkan and OpenGL go to Metal through KosmicKrisp. Neither Valve's Steam client nor `steamwebhelper` is ever launched.

MetalDeck is sideload-only. It needs JIT, so it runs from LiveContainer opened with **Launch with JIT** (StikDebug).

## Requirements

- An iPhone or iPad on iOS 26 or later. MetalDeck is developed on an iPhone 16 Pro (6 GB of memory); big games need most of it.
- [LiveContainer](https://github.com/LiveContainer/LiveContainer) and [StikDebug](https://github.com/StikDebug/StikDebug), set up as StikDebug describes, with its LocalDevVPN connected.
- In LiveContainer, MetalDeck's JIT script set to StikDebug's `legacy.js`, or any script that answers one `brk #0x69` (x0: the region, x1: its length) by preparing that memory region and then detaches. Pinguin asks for its code memory that way once per launch.
- A Steam account. MetalDeck downloads and runs the Linux builds of the games the account owns.

## Status

Version 1.0.0. Linux games from Steam, x86-64 and ARM64, run with Vulkan or OpenGL. Hearts of Iron IV and RimWorld are the games it has been tested with most. A game that needs Windows (Proton) does not run yet. See `CHANGELOG.md` for what each release brings.

1. The home merges Steam's local files (`appinfo.vdf`, `packageinfo.vdf`, `localconfig.vdf`, `libraryfolders.vdf`, `appmanifest_*.acf`) with the owned library fetched directly from Steam's CM servers by `Stores/`.
2. Sign-in (saved `local.vdf` token, or native QR code / account + password + Steam Guard via `IAuthenticationService`), Linux depot downloads directly into `steamapps/common/` with `appmanifest_*.acf` and `libraryfolders.vdf` registration, cancellation, and uninstalls all run natively in MetalDeck with zero `steamwebhelper`. Pinguin's clientless game session (`startSteamGameSessionWithLine:attach:`, Pinguin `5e76d0c`) starts Xtigervnc, matchbox, FEXServer and the x86 launch chain once JIT is available and launches installed games via `launchSteamGame:`. With **Steam for games** on, games that need Steamworks (`SteamAPI_Init`) start too (see below).
3. The home shows Recent, Installed (with live downloads) and Ready to install (Linux games not installed yet), and a download in progress in its top bar. The Library screen holds every game in three tabs (Installed, Runs here, All games), sorted A–Z, by last played or by playtime, and searched by name. A game's page shows appinfo / CM details (developer, release, reviews, controller support, languages, the Linux download size), Cancel and Uninstall actions, and, from Steam's public store page API, its description, genres, features and screenshots, kept in the app's caches for three days, so a page opened before keeps its description and the screenshots it showed offline (`docs/superpowers/specs/2026-12-07-home-v2-design.md`).

A controller moves through the home, the Library and the game pages: X opens the Library and Y the search with an on-screen keyboard, L1 and R1 switch tabs, and PS opens the game's menu over the running game. Every one of these has a touch control too. The home's menu holds the Library, the search, Steam Account (native sign-in / refresh / sign-out), a Diagnostics screen (Pinguin's self-test, Vulkan and FEX checks and four test sessions: Mines, Vulkan cube, OpenGL, x86 cube) and Quit. Before `SteamLinuxRuntime_4` is present, Pinguin runs x86 programs on its own bundled x86 root.

In a game, quick access (the PS button, or the `...` button) holds the performance HUD, the frame limit, scaling (FSR and MetalFX), frame generation and its multiplier (changed at once while the game runs), and **Close the game**. Touch works as a mouse: a tap clicks, a drag drags, a long press right-clicks, and two fingers move a map with the middle button and zoom with the wheel as they pinch.

Next:

1. Windows games through ARM64 Proton, DXVK and vkd3d-proton (Pinguin 1.1).
2. Virtual controls and per-game profiles; art from Steam's CDN for games with no cached cover; offline play.
3. GOG, Epic, Amazon, EA and Ubisoft, a storage manager and external displays.

## Layout

| Path | Contents |
| --- | --- |
| `external/pinguin` | The Pinguin engine, a git submodule (Apache-2.0). Its `ios/Engine/` holds the iOS runtime MetalDeck compiles in: the screen, frame generation and scaling, sound, controller, HUD and Steam installer |
| `App/` | The app: an Objective-C entry point and scene delegate, `MetalSessionController` (the guest's screen with its menu), and the SwiftUI home: the library, native Steam sign-in, downloads, the game session's lifecycle and controller input |
| `SteamClient/` | `steamclient.so`, the x86-64 Linux library that games load as Steam's client library when Steam for games is on (C, built by `tools/package.py`; provenance in `SteamClient/NOTICE.md`) |
| `Stores/` | Rust static library (`libmetaldeckstores.a`) linked into the app: native Steam auth (QR / password / saved `local.vdf` token), CM library sync, Linux depot downloads, cancel, and uninstall |
| `reference/droiddeck/` | DroidDeck's `droiddeck-proton-run` and `steam-compatibility` launch scripts, kept for the Proton milestone |
| `tools/` | `package.py` builds the IPA |

Clone with `--recursive`, or run `git submodule update --init` after cloning.

## Build

The build runs on Linux or WSL. It needs:

- an iPhoneOS SDK installed as a Swift SDK (`~/.swiftpm/swift-sdks`, for example from xtool), or `IPHONEOS_SDK` set to its directory;
- swiftly's Swift and clang first on `PATH`. Ubuntu's clang cannot read the iPhoneOS 27 SDK headers;
- Rust (`cargo` + `rust-std` for `aarch64-apple-ios`) to cross-compile `Stores/` into `libmetaldeckstores.a`;
- Pinguin's guest root and cross toolchain: run `external/pinguin/tools/host-toolchain.sh`, then the FEX, x86 root, Mesa and benchmark-world steps that Pinguin's [iOS README](external/pinguin/ios/README.md) lists. They write to `~/.cache/pinguin` (`PINGUIN_NATIVE_CACHE`).

```sh
export PATH="$HOME/.local/share/swiftly/bin:$HOME/.cargo/bin:$PATH"
python3 tools/package.py --check     # compile what changed and link the app, a few seconds
python3 tools/package.py             # build/MetalDeck-<version>.ipa
```

The app unpacks its Linux root again only when the root's archives change (`NativeRoot.digest`), so an app-only build starts at once. Objective-C and C compile with `-Werror`, Swift with `-warnings-as-errors`. The packager fails on any linker output except the iOS platform notice that this toolchain's `ld64.lld` prints for every object file.

## Run

1. Install the IPA from the latest [release](https://github.com/raph559/MetalDeck/releases), or `build/MetalDeck-<version>.ipa` from your own build, in LiveContainer, and set its JIT script (see Requirements).
2. Open it with **Launch with JIT**.
3. Sign in to Steam natively with a QR code (Steam mobile app) or your account name, password and Steam Guard code (existing `local.vdf` tokens sign in automatically). Download any Linux game directly from its page and tap **Play**.

A game runs fullscreen in landscape. The `...` button holds the keyboard, the performance HUD, frame generation, scaling, input lag settings and **Close the game**. A paired controller drives a virtual Xbox 360 pad in the guest; its PS button opens the game's menu.

### Steam for games

Settings → Steam → **Steam for games** is off until you turn it on. When it is on, a game started from MetalDeck finds Steam running and signed in as you: `SteamAPI_Init` succeeds, and the game sees your Steam ID, persona name, language, the apps your account owns and its own install. Steam shows the game as played on your account. If another device is already playing on the account, MetalDeck asks before it takes over. Offline, games get the licenses from your last sign-in, as in Steam's offline mode.

MetalDeck does not run Valve's Steam client for this. Its own `steamclient.so` answers games from what `Stores/` knows. Valve does not support this, and an unofficial client may put your Steam account at risk, so MetalDeck asks you to accept that before it turns the setting on. It never makes up ownership or works around DRM: a game the account does not own does not start. Authentication tickets, achievements, stats, cloud saves, friends and multiplayer are not answered yet. Games see them as unavailable.

Logs are in the app's `Application Support/Pinguin/` folder: `NativeSession.log` for sessions, `NativeSelfTest.log`, `NativeHost.log` for the app's own errors.

## Licence

MetalDeck is licensed under the GNU General Public License v3.0 (`LICENSE`).

- Pinguin, in `external/pinguin`, is licensed under the Apache License 2.0. The IPA carries Pinguin's `LICENSE` and `NOTICE` as `Pinguin-LICENSE` and `Pinguin-NOTICE`.
- `Stores/` and `reference/droiddeck/` come from [DroidDeck](https://github.com/Droid-Deck/DroidDeck) (GPL-3.0-or-later): `app/src/main/rust/stores` and `tools/linuxfs/overlay/usr/local/bin`, as of commit `e4c582e2` of the earlier MetalDeck fork, kept on the local branch `archive/droiddeck-qemu-fork`.
- The IPA embeds ANGLE from UTM's release and KosmicKrisp from Mesa. Their notices come from Pinguin's packager.
- `App/Sound/Startup.caf` was generated for MetalDeck with ElevenLabs' Sound Effects v3 model on a paid plan, then trimmed, faded and levelled. The other interface sounds in `App/Sound/` were synthesized for MetalDeck as soft thumps.
- `SteamClient/` contains no Valve code; `SteamClient/NOTICE.md` says what its interface tables keep from Proton's `lsteamclient` description and what they leave out.
