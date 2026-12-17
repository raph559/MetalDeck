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

The default release compatibility pass runs on GitHub in
[`.github/workflows/compatibility.yml`](../.github/workflows/compatibility.yml) on x86-64
Ubuntu runners with the reference `qemu-aarch64` 10.0.13. A push to `main` or `ci/**`, or
a manual `workflow_dispatch`, triggers it. A cached run takes about 3.5 minutes, or about
10 minutes when FEX must rebuild.

The workflow builds and caches FEX, the guest root (on an ARM64 runner) and Steam Linux
Runtime 4 from the pinned engine's scripts, then runs:

- `app`: `tests/test_compatibility.py` and the Swift suites (`--groups app`).
- `translation`: 4 and 16 KiB translation index timings (`--groups translation`).
- `launch`: four jobs covering 32 and 64 bits at 4 and 16 KiB pages.
- `sdl2`: the SDL2 cases in Steam Linux Runtime 4.
- `coverage`: checks Pinguin's own workflow results for the pinned engine commit.
- `components`: publishes the FEX and guest root the guest jobs ran.
- `evidence`: merges every shard and uploads the combined report.

MetalDeck's CI does not re-run the `runtime` group's guest suites or Pinguin's C unit
tests. The `coverage` job requires every selected runtime test to report `ok` in Pinguin's
Matrix workflow on the same engine commit, and Pinguin's CI workflow (unit tests at 4 and
16 KiB) to succeed on that commit. Only the `translation` job stays in MetalDeck's pass,
because no Pinguin workflow runs the translation index benchmark. Pinguin's Matrix logs
are kept for 5 days. When Pinguin's run is still in progress or its logs have expired,
`coverage` reports `INCOMPLETE` and the workflow must be re-run once fresh logs exist.

Because FEX builds are not reproducible, `tools/package.py` packages the exact FEX and
guest root the workflow tested for every IPA by default (`tests/ci.py components`, cached
in `~/.cache/pinguin/ci-components`). That keeps the tested and shipped bytes identical.
Downloading workflow artifacts requires a `gh` login (`gh` or `gh.exe` from WSL) or
`GH_TOKEN`. Pass `--local-components` to use local `PINGUIN_FEX` and `PINGUIN_ROOT`
instead when debugging.

To build a release, update the submodule, commit and push the pin to `main` or `ci/**`,
wait for the Compatibility workflow to pass, then package with `--ci-compatibility`. The
package command uses `--mesa` for both validation and the IPA.

```sh
git submodule update --remote external/pinguin
# commit and push the pin to main or ci/**, then wait for the Compatibility workflow
python3 -B tools/package.py --ci-compatibility --mesa "$PINGUIN_MESA_ARCHIVE"
```

With `--ci-compatibility`, `tools/package.py` runs no tests locally. It accepts a
successful Compatibility workflow run with the same engine commit and committed sources
(`tests/`, the Swift files compiled by `tests/swift.py`, and `external/pinguin`), and
fetches that run's published FEX and guest root. Pass `--ci-run ID` to require a specific
workflow run instead of the latest match. Failed, incomplete or mismatched runs block
packaging.

For local debugging, the local compatibility options remain available:

```sh
python3 -B tests/compatibility.py --engine ../Pinguin --workers 2 --fail-fast
python3 -B tools/package.py --compatibility --local-components --mesa "$PINGUIN_MESA_ARCHIVE" -j 2
```

With `--fail-fast`, a failed or incomplete check stops new graphical cases and runtime
suites from starting while active tests finish and keep their logs. Only the standalone
runner accepts a clean, committed candidate checkout via `--engine` or reuses previous
local results with `--reuse`.

In `tools/package.py`, `--compatibility` runs the Swift checks locally and reuses a
previous local pass of all three guest groups when the engine revision, test sources,
guest files, FEX, Mesa, QEMU, build tools and evidence match. Use `--fresh-compatibility`
to force a full local pass. Packaging chooses the local test worker count automatically;
use `--test-workers N` to override it, or `-j 1` for a serial build and local tests.
Focused checks never qualify for a release. `tools/package.py --check` compiles and links
the app without downloading CI components.

## Evidence

The CI workflow publishes two artifacts:

- `compatibility-evidence`: uploaded by the `evidence` job after `tests/ci.py merge`
  combines all job shards. It contains `results.md` (also printed to the workflow step
  summary), `results.json`, `evidence.json`, merged graphical results
  (`launch/results.json`, `sdl2/results.json`) and each job's logs under `shards/`.
  `evidence.json` records the engine revision, git object IDs of the checked sources,
  hashes of QEMU 10.0.13, FEX, the guest root and Steam Linux Runtime 4, workflow run
  metadata, Pinguin coverage links and test results, and the published components
  manifest. When `tools/package.py --ci-compatibility` accepts a run, `tests/ci.py accept`
  saves a copy of `evidence.json`, `ci-results.md`, `results.md` and `results.json` under
  `build/compatibility/<timestamp>/`.
- `components-<engine12>-<fex16>-<root16>`: uploaded by the `components` job and kept for
  90 days (reused without re-uploading when an identical artifact has at least 30 days
  left). It holds `fex.tar.zst`, `root.tar.zst` and `manifest.json` with the engine
  revision, tree fingerprints and component hashes. `tests/ci.py components` and
  `tests/ci.py accept` verify the unpacked trees against `manifest.json` and cache them in
  `~/.cache/pinguin/ci-components`.

The local runner prints the path to `build/compatibility/<timestamp>/results.md`. The same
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
