"""Exercise app logic, the pinned runtime and graphical launches without a game or device."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import itertools
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from threading import Lock
import time

from launch.run import ARCH, ENGINE, MODES, PAGES, REPO, verify_fex
from evidence import components, guest_inputs, restore, save, source_ids, verify_mesa
from runtime import runtime, translation
from swift import SUITES

GROUPS = ["app", "runtime", "launch", "sdl2"]


def verdict(code, output, pattern, required=0):
    if code != 0:
        return "FAIL"
    if not re.search(pattern, output) or (required and not output.rstrip().endswith("\nOK")):
        return "INCOMPLETE"
    return "PASS"


def graphical_verdict(path, modes, revision, bits=tuple(ARCH), pages=tuple(PAGES)):
    expected = set(itertools.product(("native", *pages), bits, modes))
    if not path.is_file():
        return "INCOMPLETE"
    data = json.loads(path.read_text())
    if f"Pinguin {revision}" not in data["versions"]:
        return "INCOMPLETE"
    cases = data["cases"]
    if any(row["result"] == "FAIL" for row in cases):
        return "FAIL"
    keys = {(row["target"], row["bits"], row["mode"]) for row in cases}
    if keys != expected or len(cases) != len(expected):
        return "INCOMPLETE"
    if any(row["result"] == "INCONCLUSIVE" for row in cases):
        return "INCOMPLETE"
    if any((row["result"], row["frames"], row["inputs"], row["exit"]) != ("PASS", 3, 3, "0")
           for row in cases):
        return "FAIL"
    return "PASS"


def engine_revision(engine):
    return subprocess.check_output(["git", "-C", engine, "rev-parse", "HEAD"], text=True).strip()


def engine_modified(engine):
    # Windows checkouts mounted by WSL can report every file as executable.
    return bool(subprocess.check_output(["git", "-C", engine, "-c", "core.filemode=false",
                                         "status", "--porcelain", "--untracked-files=normal"]))


def worker_counts(groups, budget):
    graphics = any(group in groups for group in ("launch", "sdl2"))
    runtime_slots = min(3, max(1, budget // 2 if graphics else budget)) if "runtime" in groups else 0
    return runtime_slots, max(1, budget - runtime_slots) if graphics else 0


def available_workers():
    memory = Path("/proc/meminfo")
    free = re.search(r"^MemAvailable:\s+(\d+)", memory.read_text(), re.M) if memory.exists() else None
    return max(1, min(4, len(os.sched_getaffinity(0)) // 2, int(free[1]) // (900 * 1024) if free else 2))


class Report:
    def __init__(self, groups, revision, fail_fast=False, bits=tuple(ARCH), pages=tuple(PAGES)):
        self.out = REPO / "build/compatibility" / datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
        self.out.mkdir(parents=True)
        self.groups = groups
        self.revision = revision
        self.bits, self.pages = list(bits), list(pages)
        self.rows = []
        self.started = time.monotonic()
        self.reused = None
        self.lock = Lock()
        self.stop_file = self.out / "stop" if fail_fast else None
        print(self.out / "results.md", flush=True)

    def record(self, name, result, detail="", elapsed=0):
        with self.lock:
            if self.stop_file and result != "PASS":
                self.stop_file.touch()
            self.rows.append(dict(name=name, result=result, detail=detail, seconds=round(elapsed, 2)))
            print(result, name, detail, flush=True)
            self.write("RUNNING")

    def run(self, name, cmd, *, pattern, required=0, cwd=REPO, env=None):
        if self.stop_file and self.stop_file.exists():
            return
        start = time.monotonic()
        log = self.out / f"{name}.log"
        with log.open("w") as stream:
            result = subprocess.run(cmd, stdout=stream, stderr=subprocess.STDOUT, cwd=cwd, env=env)
        text = log.read_text(errors="replace")
        status = verdict(result.returncode, text, pattern, required)
        if name in ("launch", "sdl2"):
            modes = MODES if name == "launch" else ["sdl2"]
            graphical = graphical_verdict(self.out / name / "results.json", modes, self.revision,
                                          self.bits, self.pages)
            if graphical != "PASS":
                status = graphical
        elif name in SUITES and not re.search(r"^(?:PASS|FAIL \d+ of) \d+ checks$", text, re.M):
            status = "INCOMPLETE"
        if status != "PASS":
            detail = f"exit {result.returncode}" if result.returncode else "missing evidence or skipped tests"
        elif required:
            detail = "1 test" if required == 1 else f"{required} tests"
        else:
            detail = re.search(pattern, text)[0].removeprefix("PASS ")
        self.record(name, status, detail, time.monotonic() - start)

    def write(self, status):
        seconds = round(time.monotonic() - self.started, 2)
        data = dict(status=status, pinguin=self.revision, groups=self.groups, rows=self.rows,
                    wall_seconds=seconds, reused_guests=self.reused, bits=self.bits, pages=self.pages)
        (self.out / "results.json").write_text(json.dumps(data, indent=2) + "\n")
        scope = "" if (self.bits, self.pages) == (list(ARCH), list(PAGES)) else \
            f" ({'/'.join(map(str, self.bits))} bits, pages {'/'.join(map(str, self.pages))})"
        lines = ["# Compatibility checks", "", f"**{status}** for {', '.join(self.groups)}{scope}", "",
                 f"Pinguin {self.revision}", "",
                 "Linux only. CPU times under QEMU do not predict frame rates or memory limits on iOS.", ""]
        lines += [f"Elapsed time {seconds} s", ""]
        if self.reused:
            lines += [f"Guest checks reused from [{self.reused}](../{self.reused}/results.md). "
                      "Their row timings refer to the original run.", ""]
        if (self.out / "runtime-build.log").exists():
            lines += ["[Runtime build and Mesa hashes](runtime-build.log)", ""]
        for group in ("launch", "sdl2"):
            if (self.out / group / "results.md").exists():
                lines += [f"[{group} details]({group}/results.md)", ""]
        lines += ["| Check | Result | Evidence | Seconds |", "| --- | --- | --- | ---: |"]
        for row in self.rows:
            name = row["name"]
            if (self.out / f"{name}.log").exists():
                name = f"[{name}]({name}.log)"
            lines.append(f"| {name} | {row['result']} | {row['detail']} | {row['seconds']} |")
        (self.out / "results.md").write_text("\n".join(lines) + "\n")


def ci_inputs(revision, groups, guests):
    return dict(engine=revision, sources=source_ids(REPO),
                components=components(qemu=bool(guests) or "translation" in groups, guests=bool(guests)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    groups = GROUPS
    parser.add_argument("--groups", nargs="+", choices=[*groups, "translation"], default=groups,
                        help="translation: only the runtime group's translation index timings")
    parser.add_argument("--bits", type=int, nargs="+", choices=ARCH, default=list(ARCH),
                        help="word sizes of the launch and sdl2 cases (both by default)")
    parser.add_argument("--pages", type=int, nargs="+", choices=PAGES, default=list(PAGES),
                        help="translated page sizes of the launch and sdl2 cases (both by default)")
    parser.add_argument("--ci", action="store_true", help="record the inputs as bytes and git ids for another machine")
    parallel = parser.add_mutually_exclusive_group()
    parallel.add_argument("--parallel", action="store_true", help="use up to four isolated guest roots based on free RAM")
    parallel.add_argument("--workers", type=int, help="maximum concurrent guest roots (default 1)")
    parser.add_argument("--engine", type=Path, default=ENGINE, help="clean candidate checkout for tests only")
    parser.add_argument("--reuse", action="store_true", help="reuse a verified complete guest run with identical inputs")
    parser.add_argument("--fail-fast", action="store_true", help="stop starting new tests after a failure")
    args = parser.parse_args()
    if args.workers is not None and args.workers < 1:
        parser.error("--workers must be positive")
    selected = list(dict.fromkeys(args.groups))
    if "runtime" in selected and "translation" in selected:
        selected.remove("translation")
    bits, pages = sorted(set(args.bits)), sorted(set(args.pages), reverse=True)
    budget = available_workers() if args.parallel else args.workers or 1
    runtime_slots, graphics_slots = worker_counts(selected, budget)
    for key in list(os.environ):
        if key.startswith(("PINGUIN_NATIVE_", "PINGUIN_TEST_")) and key != "PINGUIN_NATIVE_CACHE":
            del os.environ[key]
    for key in ("T", "MAKEFLAGS", "MAKEOVERRIDES", "PYTHONOPTIMIZE",
                "PINGUIN_GL_FRAME", "PINGUIN_VK_FRAME", "PINGUIN_VK_OUTPUT"):
        os.environ.pop(key, None)
    engine = args.engine.resolve()
    revision = engine_revision(engine)
    report = Report(selected, revision, args.fail_fast, bits, pages)
    if engine_modified(engine):
        report.record("revision", "INCOMPLETE", "Pinguin includes changes outside the selected commit")
        report.write("NOT PASSED")
        return 1
    full_guests = set(groups[1:]).issubset(selected) and (bits, pages) == (list(ARCH), list(PAGES))
    if runtime_slots or graphics_slots:
        try:
            verify_fex(engine)
        except (OSError, subprocess.CalledProcessError):
            report.record("fex", "INCOMPLETE", "Check PINGUIN_FEX against the pinned engine build recipe")
            report.write("NOT PASSED")
            return 1
    if runtime_slots:
        try:
            verify_mesa(engine)
        except (OSError, ValueError) as error:
            report.record("mesa", "INCOMPLETE", str(error))
            report.write("NOT PASSED")
            return 1
    inputs = None
    if full_guests:
        try:
            inputs = guest_inputs(revision)
            if args.reuse:
                restore(report, inputs)
            if not report.reused:
                (report.out.parent / "last-guest-pass.json").unlink(missing_ok=True)
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            report.record("inputs", "INCOMPLETE", str(error))
            report.write("NOT PASSED")
            return 1

    portable = None
    if args.ci:
        try:
            portable = ci_inputs(revision, selected, runtime_slots or graphics_slots)
            (report.out / "inputs.json").write_text(json.dumps(portable, indent=2) + "\n")
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            report.record("inputs", "INCOMPLETE", str(error))
            report.write("NOT PASSED")
            return 1

    def run_group(group):
        try:
            if group == "app":
                for suite in SUITES:
                    report.run(suite, [sys.executable, "-B", "tests/swift.py", suite],
                               pattern=r"PASS [1-9]\d* checks")
            elif group == "runtime":
                runtime(report, revision, workers=runtime_slots, engine=engine)
            elif group == "translation":
                translation(report, revision, engine=engine)
            else:
                cmd = [sys.executable, "-B", "tests/launch/run.py", "--output", report.out / group,
                       "--workers", str(graphics_slots), "--engine", engine,
                       "--bits", *map(str, bits), "--pages", *map(str, pages)]
                if report.stop_file:
                    cmd.extend(["--stop-file", report.stop_file])
                if group == "sdl2":
                    cmd.extend(["--modes", "sdl2"])
                total = (1 + len(pages)) * len(bits) * (1 if group == "sdl2" else len(MODES))
                profile = dict(os.environ, PINGUIN_NATIVE_PROFILE="1") if group == "sdl2" else None
                report.run(group, cmd, pattern=rf"\b{total} of {total} passed\.", env=profile)
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            report.record(group, "INCOMPLETE", str(error))

    def graphics():
        for group in selected:
            if group in ("launch", "sdl2"):
                run_group(group)

    with ThreadPoolExecutor(max_workers=min(2, budget)) as pool:
        tasks = []
        if "app" in selected:
            run_group("app")
        if "translation" in selected:
            run_group("translation")
        if not report.reused and all(row["result"] == "PASS" for row in report.rows):
            if runtime_slots or graphics_slots:
                print(f"Up to {budget} concurrent guests (runtime {runtime_slots}, graphics {graphics_slots})", flush=True)
            if runtime_slots:
                tasks.append(pool.submit(run_group, "runtime"))
            if graphics_slots:
                tasks.append(pool.submit(graphics))
        for task in tasks:
            task.result()
    if inputs:
        try:
            if inputs != guest_inputs(revision):
                report.record("inputs", "INCOMPLETE", "Guest inputs changed during the run")
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            report.record("inputs", "INCOMPLETE", str(error))
    if portable:
        try:
            if portable != ci_inputs(revision, selected, runtime_slots or graphics_slots):
                report.record("inputs", "INCOMPLETE", "Inputs changed during the run")
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            report.record("inputs", "INCOMPLETE", str(error))
    if engine_revision(engine) != revision or engine_modified(engine):
        report.record("revision", "INCOMPLETE", "Pinguin changed during the run")
    failed = any(row["result"] != "PASS" for row in report.rows)
    if report.stop_file and report.stop_file.exists():
        failed = True
    report.write("NOT PASSED" if failed else "PASS")
    if not failed and inputs and not report.reused:
        save(report, inputs)
    if failed and not report.reused and (runtime_slots or graphics_slots):
        (report.out.parent / "last-guest-pass.json").unlink(missing_ok=True)
    print(f"Elapsed {time.monotonic() - report.started:.1f} s", flush=True)
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
