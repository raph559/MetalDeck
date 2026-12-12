"""Exercise app logic, the pinned runtime and graphical launches without a game or device."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import itertools
import json
import os
import re
import subprocess
import sys
from threading import Lock
import time

from launch.run import ENGINE, MODES, REPO, verify_fex
from runtime import runtime
from swift import SUITES


def verdict(code, output, pattern, required=0):
    if code != 0:
        return "FAIL"
    if not re.search(pattern, output) or (required and not output.rstrip().endswith("\nOK")):
        return "INCOMPLETE"
    return "PASS"


def graphical_verdict(path, modes, revision):
    expected = set(itertools.product(("native", 4096, 16384), (32, 64), modes))
    if not path.is_file():
        return "INCOMPLETE"
    data = json.loads(path.read_text())
    if f"Pinguin {revision}" not in data["versions"]:
        return "INCOMPLETE"
    cases = data["cases"]
    keys = {(row["target"], row["bits"], row["mode"]) for row in cases}
    if keys != expected or len(cases) != len(expected):
        return "INCOMPLETE"
    if any(row["result"] == "INCONCLUSIVE" for row in cases):
        return "INCOMPLETE"
    if any((row["result"], row["frames"], row["inputs"], row["exit"]) != ("PASS", 3, 3, "0")
           for row in cases):
        return "FAIL"
    return "PASS"


def engine_revision():
    return subprocess.check_output(["git", "-C", ENGINE, "rev-parse", "HEAD"], text=True).strip()


def engine_modified():
    # Windows checkouts mounted by WSL can report every file as executable.
    return bool(subprocess.check_output(["git", "-C", ENGINE, "-c", "core.filemode=false",
                                         "status", "--porcelain", "--untracked-files=normal"]))


class Report:
    def __init__(self, groups, revision):
        self.out = REPO / "build/compatibility" / datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
        self.out.mkdir(parents=True)
        self.groups = groups
        self.revision = revision
        self.rows = []
        self.lock = Lock()
        print(self.out / "results.md", flush=True)

    def record(self, name, result, detail="", elapsed=0):
        with self.lock:
            self.rows.append(dict(name=name, result=result, detail=detail, seconds=round(elapsed, 2)))
            print(result, name, detail, flush=True)
            self.write("RUNNING")

    def run(self, name, cmd, *, pattern, required=0, cwd=REPO, env=None):
        start = time.monotonic()
        log = self.out / f"{name}.log"
        with log.open("w") as stream:
            result = subprocess.run(cmd, stdout=stream, stderr=subprocess.STDOUT, cwd=cwd, env=env)
        text = log.read_text(errors="replace")
        status = verdict(result.returncode, text, pattern, required)
        if name in ("launch", "sdl2"):
            modes = MODES if name == "launch" else ["sdl2"]
            graphical = graphical_verdict(self.out / name / "results.json", modes, self.revision)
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
        data = dict(status=status, pinguin=self.revision, groups=self.groups, rows=self.rows)
        (self.out / "results.json").write_text(json.dumps(data, indent=2) + "\n")
        lines = ["# Compatibility checks", "", f"**{status}** for {', '.join(self.groups)}", "",
                 f"Pinguin {self.revision}", "",
                 "Linux only. CPU times under QEMU do not predict frame rates or memory limits on iOS.", ""]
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    groups = ["app", "runtime", "launch", "sdl2"]
    parser.add_argument("--groups", nargs="+", choices=groups, default=groups)
    parser.add_argument("--parallel", action="store_true", help="run the two isolated guest roots concurrently")
    args = parser.parse_args()
    selected = list(dict.fromkeys(args.groups))
    for key in list(os.environ):
        if key.startswith(("PINGUIN_NATIVE_", "PINGUIN_TEST_")) and key != "PINGUIN_NATIVE_CACHE":
            del os.environ[key]
    for key in ("T", "MAKEFLAGS", "MAKEOVERRIDES", "PYTHONOPTIMIZE",
                "PINGUIN_GL_FRAME", "PINGUIN_VK_FRAME", "PINGUIN_VK_OUTPUT"):
        os.environ.pop(key, None)
    revision = engine_revision()
    report = Report(selected, revision)
    if engine_modified():
        report.record("revision", "INCOMPLETE", "Pinguin includes changes outside the selected commit")
        report.write("NOT PASSED")
        return 1
    if any(group != "app" for group in selected):
        try:
            verify_fex()
        except (OSError, subprocess.CalledProcessError):
            report.record("fex", "INCOMPLETE", "Check PINGUIN_FEX against the pinned engine build recipe")
            report.write("NOT PASSED")
            return 1
    def run_group(group):
        try:
            if group == "app":
                for suite in SUITES:
                    report.run(suite, [sys.executable, "-B", "tests/swift.py", suite],
                               pattern=r"PASS [1-9]\d* checks")
            elif group == "runtime":
                runtime(report, revision)
            else:
                cmd = [sys.executable, "-B", "tests/launch/run.py", "--output", report.out / group]
                if group == "sdl2":
                    cmd.extend(["--modes", "sdl2"])
                total = 6 if group == "sdl2" else 6 * len(MODES)
                profile = dict(os.environ, PINGUIN_NATIVE_PROFILE="1") if group == "sdl2" else None
                report.run(group, cmd, pattern=rf"\b{total} of {total} passed\.", env=profile)
        except (OSError, ValueError, subprocess.CalledProcessError) as error:
            report.record(group, "INCOMPLETE", str(error))

    if "app" in selected:
        run_group("app")
    with ThreadPoolExecutor(max_workers=2 if args.parallel else 1) as pool:
        tasks = [pool.submit(run_group, group) for group in selected if group != "app"]
        for task in tasks:
            task.result()
    if engine_revision() != revision or engine_modified():
        report.record("revision", "INCOMPLETE", "Pinguin changed during the run")
    failed = any(row["result"] != "PASS" for row in report.rows)
    report.write("NOT PASSED" if failed else "PASS")
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
