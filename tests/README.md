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

While debugging, run only the affected group or a small pair of launch cases.
For example, the following command compares a process handoff with and without
a second X11 connection. Both cases include the native reference.

```sh
python3 -B tests/launch/run.py --bits 32 --pages 16384 --modes relay relay-x11 --workers 2
```

Set `PINGUIN_QEMU` to the AArch64 user executable. The reference version is 10.0.13.
For a standalone check, `PINGUIN_FEX` and `PINGUIN_MESA_ARCHIVE` select the FEX directory and
the Mesa release archive. FEX must match the revision and patch fingerprint in the
engine's build recipe. The runner records the hashes of FEX and FEXServer.
Check the Mesa archive against the intended release. The runtime checks compare its
declared patch list with the engine recipe before starting the guests.

The standalone runner uses one worker by default. Use `--parallel` for up to four
concurrent guests depending on available memory and CPUs, or `--workers N` to set
the total budget. Each worker has its own temporary root. The runtime tests share
one initial compilation. The graphics runner finishes the native references first.
Use one worker when comparing translation timings.

## Release workflow

Run one complete compatibility pass per final engine revision and set of guest
components. To start while the engine's own matrix is running, use a clean, committed
candidate checkout and divide the worker budget between both runs. The following
example uses two workers here while two more run the upstream checks.

```sh
python3 -B tests/compatibility.py --engine ../Pinguin --workers 2 --fail-fast
```

With `--fail-fast`, a failed or incomplete check stops new graphical cases and
runtime suites from starting. Active tests finish and keep their logs. A partial
run cannot qualify for packaging. Omit the option to collect all failures.

Only the standalone tests accept a candidate checkout. After publication, update
the submodule as usual. Package from the submodule with the same FEX, QEMU, guest
root and Mesa release. The package command uses `--mesa` for both validation and the IPA.

```sh
git submodule update --remote external/pinguin
python3 -B tools/package.py --compatibility --mesa "$PINGUIN_MESA_ARCHIVE" -j 2
```

The package command always runs the Swift checks. It can reuse a previous successful
run of **all three guest groups**. The revision, test sources, guest files, FEX,
Mesa, QEMU, build tools and evidence must match. A missing or changed record causes
a fresh run. The report names the original run and preserves its guest timings.
Use `--fresh-compatibility` instead of `--compatibility` to force a new pass.
The standalone runner only reads previous results with `--reuse`. Focused checks
never qualify for a release. Failed or incomplete checks block packaging.

Packaging chooses the worker count automatically. Use `--test-workers N` to override
it, or `-j 1` for a serial build and tests. The regular compile and package commands
without compatibility checks are unchanged.

## Evidence

The runner prints the path to `build/compatibility/<timestamp>/results.md`. The same
directory holds `results.json`, individual logs, the engine revision and the Mesa hashes
when the runtime group ran. Only the listed groups were run. A missing dependency,
an unexpected test count, a skipped required test or a change of engine revision during
the run prevents a pass. Run `python3 -B tests/test_compatibility.py` to check the reporting logic.

| Group | Behaviour checked |
| --- | --- |
| `app` | Production Swift logic for first frames, static windows, crash reporting, low memory, interrupted runs, second launches, controller changes, screen sizes and release of held inputs. |
| `launch` | Thirteen X11 client behaviours in 32 and 64 bits. Each has a native Linux reference and two FEX runs at 4 and 16 KiB. See the [78 launch cases](launch/README.md). |
| `sdl2` | The SDL2 API in Steam Linux Runtime 4, backed by SDL3. Three colours, a resize and three rounds of mouse movement, key press and release in the same six configurations. |
| `runtime` | Selected tests from Pinguin at both page sizes. Includes multiple processes, shared image memory on ARM64 and i386, thread cleanup, memory pressure and release, refresh rate, Vulkan resource lifetime, OpenGL depth and vertex data, glyph updates, texture upload peaks, SDL3 presentation, audio and virtual controller I/O. |

Four i386 tests fix the page size at 16 KiB in FEX. They check a second fork with
translated code in memory, a renderer waiting in a separate thread, updates to two
shared surfaces across a reply and unaligned atomic operations. They run only in
the 16 KiB group.

The runtime checks cover delayed replies from a newly created thread, isolation of
the child's memory while the parent runs, and crash reports when a signal handler
ends the process before it returns.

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
