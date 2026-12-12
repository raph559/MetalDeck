# Compatibility checks

Run these checks on x86-64 Linux or WSL with the submodule checked out at the revision
you want to test. No Steam account, installed game or iOS device is involved. The tests
send input only to private virtual displays.

## Running

Use Python 3.11 or later, Swift, Pinguin's [Linux toolchain and guest root](../external/pinguin/ios/README.md)
and the [launch test dependencies](launch/README.md). Install `libsdl2-dev` and `binutils`
for the SDL2 client. The runtime tests use the Pinguin cache's ARM64 SDL3, Vulkan tools,
Xtigervnc and lavapipe. Keep the Swift toolchain first on PATH.

```sh
python3 -B tests/compatibility.py
python3 -B tests/compatibility.py --groups app
python3 -B tests/compatibility.py --groups launch sdl2
python3 -B tests/compatibility.py --groups runtime
```

Set `PINGUIN_QEMU` to the AArch64 user executable. The reference version is 10.0.13.
For a standalone check, `PINGUIN_FEX` and `PINGUIN_MESA_ARCHIVE` select the FEX directory and
the Mesa release archive. FEX must match the revision and patch fingerprint in the
engine's build recipe. The runner records the hashes of FEX and FEXServer.
The test runner compiles the engine in temporary storage and copies the guest files it needs.
The runtime cases share one temporary root and run in sequence. Add `--parallel` to
run up to two groups at once in separate roots. Leave it off for timing comparisons.

Use `python3 tools/package.py --compatibility` to run all groups before packaging.
This takes FEX from `PINGUIN_FEX` or the packaging cache and uses the same Mesa archive as the IPA,
including an explicit `--mesa` argument. Specifying `-j 2` or higher also runs two
independent test groups in parallel. A failed or incomplete check stops this command
before packaging. The regular compile and package commands are unchanged.

## Evidence

The runner prints the path to `build/compatibility/<timestamp>/results.md`. The same
directory holds `results.json`, individual logs, the engine revision and the Mesa hashes
when the runtime group ran. Only the listed groups were run. A missing dependency,
an unexpected test count, a skipped required test or a change of engine revision during
the run prevents a pass. Run `python3 -B tests/test_compatibility.py` to check the reporting logic.

| Group | Behaviour checked |
| --- | --- |
| `app` | Production Swift logic for first frames, static windows, crash reporting, low memory, interrupted runs, second launches, controller changes, screen sizes and release of held inputs. |
| `launch` | Nine X11 client behaviours in 32 and 64 bits. Each has a native Linux reference and two FEX runs at 4 and 16 KiB. See the [54 launch cases](launch/README.md). |
| `sdl2` | The SDL2 API in Steam Linux Runtime 4, backed by SDL3. Three colours, a resize and three rounds of mouse movement, key press and release in the same six configurations. |
| `runtime` | Selected tests from Pinguin at both page sizes. Includes multiple processes, shared image memory on ARM64 and i386, thread cleanup, memory pressure and release, refresh rate, Vulkan resource lifetime, OpenGL depth and vertex data, glyph updates, texture upload peaks, SDL3 presentation, audio and virtual controller I/O. |

Four i386 tests fix the page size at 16 KiB in FEX. They check a second fork with
translated code in memory, a renderer waiting in a separate thread, updates to two
shared surfaces across a reply and unaligned atomic operations. They run only in
the 16 KiB group.

The runtime group also runs Pinguin's C tests, including simulated audio clock drift,
and records the CPU time and Linux memory figures for 2,520,000 translation index lookups.
Compare timings only under similar host load and with the same QEMU version. No phone
frame rate or iOS memory limit can be inferred from these measurements.

## Adding a regression

Reduce the symptom to a small client or a sequence of events. Include a working control
that changes just one relevant operation. Keep the same images, input acknowledgements
and exit checks before and after the change. A failing native reference makes the
translated comparison inconclusive. Keep the failed run alongside the new report.

Application tests use the production Swift files. Engine changes and the corresponding
low-level tests belong in Pinguin. Add a published test to `runtime.py` when it exercises
a behaviour shared by several applications. Keep the integration case here when the
failure requires more than one component.

Real devices remain necessary for UIKit, Metal, hardware audio, memory pressure under
iOS and the behaviour of a particular title. These tests exercise representative
operations independently of any game's assets or settings.
