# MetalDeck

MetalDeck is a handheld game launcher for iPhone and iPad. It runs Valve's ARM64 Linux Steam client and Linux games on the [Pinguin](https://github.com/raph559/pinguin) engine: ARM64 Linux programs run natively through the JIT that iOS grants to a debugged app, x86 programs run under FEX, and Vulkan and OpenGL go to Metal through KosmicKrisp.

MetalDeck is sideload-only. It needs JIT, so it runs from LiveContainer opened with **Launch with JIT** (StikDebug).

## Status

Milestone 0: the app builds on Linux or WSL and starts Pinguin's sessions fullscreen. The home screen offers Steam (or its installer). A Diagnostics screen holds Pinguin's self-test, Vulkan and FEX checks and four test sessions (Mines, Vulkan cube, OpenGL, x86 cube). Before Steam installs its Linux runtime, Pinguin runs the x86 tests on its own x86 root.

Next:

1. Library: read Steam's `libraryfolders.vdf`, `appmanifest_*.acf` and `localconfig.vdf`, show cover art, and launch games directly through Pinguin and `x86-exec` with Steam Linux Runtime 4, without the Steam client. "Launch via Steam" stays available per game.
2. Stores: port `Stores/` to `aarch64-apple-ios` as a static library with a C interface, for Steam sign-in, owned games and depot downloads into `steamapps/`.
3. Controller-first interface and an in-game quick access overlay: HUD, render scale, FSR and MetalFX, frame generation, low input lag, virtual controls, per-game profiles.
4. Windows games through ARM64 Proton, DXVK and vkd3d-proton (Pinguin 1.1).
5. GOG, Epic, Amazon, EA and Ubisoft, a storage manager, external displays and release packaging.

## Layout

| Path | Contents |
| --- | --- |
| `external/pinguin` | The Pinguin engine, a git submodule (Apache-2.0). Its `ios/Engine/` holds the iOS runtime MetalDeck compiles in: the screen, frame generation and scaling, sound, controller, HUD and Steam installer |
| `App/` | The app: an Objective-C entry point and scene delegate, `MetalSessionController` (one fullscreen session at a time with its menu) and the SwiftUI home screen |
| `Stores/` | DroidDeck's store client crate (Steam, GOG, Epic, Amazon, EA, Ubisoft), not built yet |
| `reference/droiddeck/` | DroidDeck's `droiddeck-proton-run` and `steam-compatibility` launch scripts, kept for the Proton milestone |
| `tools/` | `package.py` builds the IPA, `device.py` installs and runs it on a phone |

Clone with `--recursive`, or run `git submodule update --init` after cloning.

## Build

The build runs on Linux or WSL. It needs:

- an iPhoneOS SDK installed as a Swift SDK (`~/.swiftpm/swift-sdks`, for example from xtool), or `IPHONEOS_SDK` set to its directory;
- swiftly's Swift and clang first on `PATH`. Ubuntu's clang cannot read the iPhoneOS 27 SDK headers;
- Pinguin's guest root and cross toolchain: run `external/pinguin/tools/host-toolchain.sh`, then the FEX, x86 root, Mesa and benchmark-world steps that Pinguin's [iOS README](external/pinguin/ios/README.md) lists. They write to `~/.cache/pinguin` (`MD_NATIVE_CACHE`).

```sh
export PATH="$HOME/.local/share/swiftly/bin:$PATH"
python3 tools/package.py --check     # compile and link the app only, about a minute
python3 tools/package.py             # build/MetalDeck-<version>.ipa
```

Raise `--build` with every install: the app unpacks its Linux root only when the build number changes. Objective-C and C compile with `-Werror`, Swift with `-warnings-as-errors`. The packager fails on any linker output except the iOS platform notice that this toolchain's `ld64.lld` prints for every object file.

## Run

1. Install `build/MetalDeck-<version>.ipa` in LiveContainer.
2. Open it with **Launch with JIT**.
3. Tap **Install Steam** once. The download needs no JIT. Then tap **Steam**.

A session runs fullscreen in landscape. The `...` button holds the keyboard, the performance HUD, frame generation, scaling, input lag settings and **Stop session**. A paired controller drives a virtual Xbox 360 pad in the guest.

After the first manual install, `tools/device.py` installs new builds over Wi-Fi, copying the Linux root only when it changed. With `--test` it also starts MetalDeck with JIT, runs a check or session and fetches its log:

```sh
uvx --offline --python 3.11 --from pymobiledevice3 python tools/device.py --host PHONE_ADDRESS --test mines
```

Logs are in the app's `Application Support/Pinguin/` folder: `NativeSession.log` for sessions, `NativeSelfTest.log`, `NativeHost.log` for the app's own errors.

## Licence

MetalDeck is licensed under the GNU General Public License v3.0 (`LICENSE`).

- Pinguin, in `external/pinguin`, is licensed under the Apache License 2.0. The IPA carries Pinguin's `LICENSE` and `NOTICE` as `Pinguin-LICENSE` and `Pinguin-NOTICE`.
- `Stores/` and `reference/droiddeck/` come from [DroidDeck](https://github.com/Droid-Deck/DroidDeck) (GPL-3.0-or-later): `app/src/main/rust/stores` and `tools/linuxfs/overlay/usr/local/bin`, as of commit `e4c582e2` of the earlier MetalDeck fork, kept on the local branch `archive/droiddeck-qemu-fork`.
- The IPA embeds ANGLE from UTM's release and KosmicKrisp from Mesa. Their notices come from Pinguin's packager.
