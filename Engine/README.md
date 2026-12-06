# Engine

The Objective-C and Metal session runtime around the Pinguin engine. The engine itself (`core/`, `host/`, `gl/`, `vk/`) is compiled straight from `external/pinguin`.

## Origin

Taken from Pinguin's iOS test app, `external/pinguin/ios/App`, at Pinguin commit `7e2e6725da612935015f4aa3025c2aa60671e3ca` (1.0.0, build 268, plus documentation commits). Pinguin is licensed under the Apache License 2.0: see `external/pinguin/LICENSE` and `external/pinguin/NOTICE`. Both go into the app as `Pinguin-LICENSE` and `Pinguin-NOTICE`.

These files are byte-identical copies, so a later Pinguin update can be compared with a plain diff:

`AudioOut`, `FrameGen`, `GPUPasses`, `Gamepad`, `KeepUp`, `PerformanceHUD`, `PinguinEngine`, `Probe`, `RFB`, `RuntimeRoot`, `SteamInstaller`, `SteamPackages`

These files are MetalDeck's:

- `Screen.h` and `Screen.m`: the `Screen` class from Pinguin's `main.m` (lines 28 to 2340), moved without changes except that the names the session menu uses (`GenerationTitles`, `ScaleNames`, `ScaleNotes`, `FrameGenWideKey`, `FrameGenHoldKey`) are no longer `static`, and `ScreenInstall()` does what Pinguin's home screen did when it made the screen the Vulkan presenter and the controller's touch hooks.
- `MetalSessionController`: one session at a time, fullscreen in landscape. It starts sessions through `PinguinEngine`, attaches the X server's RFB socket to the screen, shows the performance HUD and the session menu (keyboard, HUD metrics, made frames, scaling, input lag, stop), watches for a stalled screen, pauses guest threads while the app is not in front, and sends the app's standard error to `NativeHost.log`.

Pinguin's bench (`Bench.m`) and its test home screen are not used. `Screen` still carries the bench's output modes in its present path; nothing in MetalDeck selects them.

## Updating Pinguin

1. Move the submodule: `git -C external/pinguin checkout <commit>`.
2. Diff the copied files against `external/pinguin/ios/App` and copy the changes over.
3. Diff `Screen` against the new `main.m`. If `Screen` changed there, repeat the move.
4. Update the commit in this file and build with `python3 tools/package.py --check`.
