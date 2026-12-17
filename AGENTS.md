# Rules

- Comments should be rare, factual, and explain only non-obvious external constraints or business invariants.
- Commit messages and PR bodies carry no `Co-Authored-By` or other bot trailers.
- Commit messages follow Conventional Commits: a subject line `type(scope): summary`, in lowercase imperative, at most 72 characters, with no final period. Details, if any, go in the body after a blank line.
  - Types: `feat`, `fix`, `perf`, `refactor`, `test`, `docs`, `build`, `chore`.
  - Scopes name the area: `home`, `library`, `game-page`, `menus`, `settings`, `downloads`, `updates`, `prompt`, `launch`, `stores`, `steamclient`, `touch-controls`, `readme`, `release`, `engine` (a submodule move), `build`.
  - A build commit is `build(release): build N`, with the Pinguin pin it moves in its body.
- Engine work (guest crashes, syscalls, JIT, FEX, X11, GL and Vulkan in the guest) belongs to the Pinguin project, not here. Change `external/pinguin` only by moving the submodule to a published Pinguin commit.
- The iOS runtime (screen, frame generation, sound, controller, HUD, Steam installer) is compiled from `external/pinguin/ios/Engine`. Fixes to it go to Pinguin; MetalDeck never keeps a copy. Its own code is in `App/`.
- Files use LF line endings (`.gitattributes`). Shell scripts from the submodule go into the guest root, where CRLF breaks them.

# Building

- Every build starts with `git submodule update --remote external/pinguin`, so MetalDeck builds on Pinguin's latest `main`. Commit the new pin with that build, so each build records the exact engine commit. If Pinguin's `main` breaks the build, report it to the Pinguin project instead of patching around it here.
- Builds run in WSL (Ubuntu-24.04). From Windows, put the commands in a script file and run `wsl.exe -d Ubuntu-24.04 -- bash -l /mnt/c/.../script.sh`; `wsl.exe -- bash -lc '...'` expands `$VARS` in the outer shell. From Git Bash, prefix `MSYS_NO_PATHCONV=1`.
- swiftly's toolchain must come first on `PATH` (`~/.local/share/swiftly/bin`). Ubuntu's clang fails on the iPhoneOS 27 SDK headers.
- `python3 tools/package.py --check` compiles what changed into `build/objects` and links the app in seconds. Use it for each change. `python3 tools/package.py` builds the IPA with the guest root.
- During diagnosis, run the focused reproduction and its control. For releases, commit and push the engine pin to `main` or `ci/**`, wait for the [Compatibility workflow](tests/README.md#release-workflow), and package with `--ci-compatibility`. Packaging uses the workflow's FEX and guest root by default (`--local-components` overrides them for debugging), and `--compatibility` or `--fresh-compatibility` runs the pass locally. Check the release Mesa archive before packaging.
- The build must stay free of compiler and linker warnings. The only accepted output is `ld64.lld`'s iOS platform notice, which the packager filters by its exact text.
- Swift calls Objective-C through `App/MetalDeck-Bridging.h`. Objective-C calls Swift through the generated `MetalDeck-Swift.h`. Keep `main`, the app delegate and the scene delegate in Objective-C, so the SwiftUI home screen stays one replaceable view controller.

# Device

- The phone runs MetalDeck in LiveContainer with JIT from StikDebug.
- A build that compiles is not a build that works: say which sessions ran on the phone and which did not.
