# MetalDeck

MetalDeck is a handheld game launcher for iPhone and iPad. It runs Valve's ARM64 Linux Steam client and Linux games on the [Pinguin](https://github.com/raph559/pinguin) engine: ARM64 Linux programs run natively through the JIT that iOS grants to a debugged app, x86 programs run under FEX, and Vulkan and OpenGL go to Metal through KosmicKrisp.

MetalDeck is sideload-only. It needs JIT, so it runs from LiveContainer opened with **Launch with JIT** (StikDebug).

## Status

Milestone 1, the native home (`docs/superpowers/specs/2026-12-07-native-home-design.md`):

1. The home reads Steam's own files (`appinfo.vdf`, `packageinfo.vdf`, `localconfig.vdf`, `libraryfolders.vdf`, `appmanifest_*.acf`) for the owned games, their cached art, playtime, installs and Linux launch entries, and the engine launches games itself next to the client.
2. Steam's client starts in the background once JIT is there, signs in, and stays signed in without its interface (the web helper) until Quit. Install hands the game to the client's console (`app_install`) through Pinguin's `installSteamApp:done:`. The client takes console lines only while its interface runs, so when it doesn't take the line within 8 s, Pinguin brings the web helper back, unseen, until the client has taken it (about 30 s), then ends it again. The page says "Asking Steam…" meanwhile, then follows the download from its appmanifest; MetalDeck keeps the screen on, as iOS pauses Steam in the background. A first sign-in opens Steam's own window, and so does Install in Steam when the client didn't take the install or wrote no manifest within 45 s of taking it; leaving it ends the web helper again.
3. The home shows Recent, Installed (with downloads) and Ready to install (Linux games not installed yet), and a download in progress in its top bar. The Library screen holds every game in three tabs (Installed, Runs here, All games), sorted A–Z, by last played or by playtime, and searched by name. A game's page shows appinfo's details (developer, release, reviews, controller support, languages, the Linux download size) and, from Steam's public store page API, its description, genres, features and screenshots, kept in the app's caches for three days, so a page opened before keeps its description and the screenshots it showed offline (`docs/superpowers/specs/2026-12-07-home-v2-design.md`).

A controller moves through the home, the Library and the game pages: X opens the Library and Y the search with an on-screen keyboard, L1 and R1 switch tabs, and PS opens the game's menu over the running game. Every one of these has a touch control too. The home's menu holds the Library, the search, Steam's window, a Diagnostics screen (Pinguin's self-test, Vulkan and FEX checks and four test sessions: Mines, Vulkan cube, OpenGL, x86 cube) and Quit. Before Steam installs its Linux runtime, Pinguin runs the x86 tests on its own x86 root.

Next:

1. The in-game quick access overlay: HUD, render scale, FSR and MetalFX, frame generation, low input lag, virtual controls, per-game profiles; art from Steam's CDN for games with no cached cover; offline play.
2. MetalDeck's logo and a startup animation.
3. Windows games through ARM64 Proton, DXVK and vkd3d-proton (Pinguin 1.1).
4. GOG, Epic, Amazon, EA and Ubisoft, a storage manager, external displays and release packaging.

## Layout

| Path | Contents |
| --- | --- |
| `external/pinguin` | The Pinguin engine, a git submodule (Apache-2.0). Its `ios/Engine/` holds the iOS runtime MetalDeck compiles in: the screen, frame generation and scaling, sound, controller, HUD and Steam installer |
| `App/` | The app: an Objective-C entry point and scene delegate, `MetalSessionController` (the guest's screen with its menu), and the SwiftUI home: the library read from Steam's files, the Steam client's lifecycle and controller input |
| `Stores/` | The Steam client from DroidDeck's store crate: sign-in, owned games, depot downloads. Not linked into the app yet |
| `reference/droiddeck/` | DroidDeck's `droiddeck-proton-run` and `steam-compatibility` launch scripts, kept for the Proton milestone |
| `tools/` | `package.py` builds the IPA |

Clone with `--recursive`, or run `git submodule update --init` after cloning.

## Build

The build runs on Linux or WSL. It needs:

- an iPhoneOS SDK installed as a Swift SDK (`~/.swiftpm/swift-sdks`, for example from xtool), or `IPHONEOS_SDK` set to its directory;
- swiftly's Swift and clang first on `PATH`. Ubuntu's clang cannot read the iPhoneOS 27 SDK headers;
- Pinguin's guest root and cross toolchain: run `external/pinguin/tools/host-toolchain.sh`, then the FEX, x86 root, Mesa and benchmark-world steps that Pinguin's [iOS README](external/pinguin/ios/README.md) lists. They write to `~/.cache/pinguin` (`PINGUIN_NATIVE_CACHE`).

```sh
export PATH="$HOME/.local/share/swiftly/bin:$PATH"
python3 tools/package.py --check     # compile what changed and link the app, a few seconds
python3 tools/package.py             # build/MetalDeck-<version>.ipa
```

The app unpacks its Linux root again only when the root's archives change (`NativeRoot.digest`), so an app-only build starts at once. Objective-C and C compile with `-Werror`, Swift with `-warnings-as-errors`. The packager fails on any linker output except the iOS platform notice that this toolchain's `ld64.lld` prints for every object file.

## Run

1. Install `build/MetalDeck-<version>.ipa` in LiveContainer.
2. Open it with **Launch with JIT**.
3. Tap **Install Steam** once. The download needs no JIT. Then the library appears and Steam signs in in the background; the first time, sign in once in Steam's own window.

A game runs fullscreen in landscape. The `...` button holds the keyboard, the performance HUD, frame generation, scaling, input lag settings and **Close the game**. A paired controller drives a virtual Xbox 360 pad in the guest; its PS button opens the game's menu.

Logs are in the app's `Application Support/Pinguin/` folder: `NativeSession.log` for sessions, `NativeSelfTest.log`, `NativeHost.log` for the app's own errors.

## Licence

MetalDeck is licensed under the GNU General Public License v3.0 (`LICENSE`).

- Pinguin, in `external/pinguin`, is licensed under the Apache License 2.0. The IPA carries Pinguin's `LICENSE` and `NOTICE` as `Pinguin-LICENSE` and `Pinguin-NOTICE`.
- `Stores/` and `reference/droiddeck/` come from [DroidDeck](https://github.com/Droid-Deck/DroidDeck) (GPL-3.0-or-later): `app/src/main/rust/stores` and `tools/linuxfs/overlay/usr/local/bin`, as of commit `e4c582e2` of the earlier MetalDeck fork, kept on the local branch `archive/droiddeck-qemu-fork`.
- The IPA embeds ANGLE from UTM's release and KosmicKrisp from Mesa. Their notices come from Pinguin's packager.
