from contextlib import redirect_stdout
from datetime import datetime, timedelta, timezone
import importlib.util
from io import BytesIO, StringIO
import itertools
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
from threading import Barrier
from types import SimpleNamespace
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import ci
import compatibility
from compatibility import graphical_verdict, verdict, worker_counts
from evidence import artifacts, fingerprint, restore, save, verify_mesa
from launch.run import MODES, REPO, confirmed, last_observation, run_cases
from runtime import CASES, partitions


class ParallelTests(unittest.TestCase):
    def test_graphical_failure_stops_new_cases_and_runtime_suites(self):
        args = SimpleNamespace(pages=[16384, 4096], bits=[32], modes=["direct", "relay-thread"], workers=1, timeout=1)

        def execute(root, bit, mode, page, timeout, log):
            log.write_text("fixture relay thread created\n")
            if page and mode == "relay-thread":
                raise RuntimeError("timeout")

        with (tempfile.TemporaryDirectory() as work, patch("compatibility.REPO", Path(work)),
              patch("launch.run.run", execute), redirect_stdout(StringIO())):
            report = compatibility.Report(["launch", "runtime"], "abc", fail_fast=True)
            runs = report.out / "launch"
            runs.mkdir()
            results = list(run_cases(Path(work) / "root", args, runs, report.stop_file))
            self.assertEqual([row[2] for row in results], ["PASS", "PASS", "PASS", "FAIL"])
            self.assertIn("timeout", results[-1][1].read_text())
            with patch("compatibility.subprocess.run") as run:
                report.run("units-4k", ["make", "check"], pattern="ok")
                run.assert_not_called()
            full = report.out / "full"
            full.mkdir()
            self.assertEqual(len(list(run_cases(Path(work) / "root", args, full))), 6)

    def test_runtime_failure_stops_graphical_cases_only_when_requested(self):
        with (tempfile.TemporaryDirectory() as work, patch("compatibility.REPO", Path(work)),
              patch("launch.run.run") as run, redirect_stdout(StringIO())):
            report = compatibility.Report(["launch", "runtime"], "abc", fail_fast=True)
            report.record("units-4k", "FAIL")
            args = SimpleNamespace(pages=[16384], bits=[32], modes=["direct"], workers=1, timeout=1)
            self.assertEqual(list(run_cases(Path(work) / "root", args, report.out, report.stop_file)), [])
            run.assert_not_called()
            full = compatibility.Report(["launch", "runtime"], "abc")
            full.record("units-4k", "FAIL")
            self.assertIsNone(full.stop_file)

    def test_native_reference_precedes_isolated_translations(self):
        args = SimpleNamespace(pages=[4096, 16384], bits=[32], modes=["direct"], workers=2, timeout=1)
        together = Barrier(2, timeout=5)
        observed = {}

        def clone(command, check):
            shutil.copytree(*command[-2:])

        def execute(root, bit, mode, page, timeout, log):
            if page:
                self.assertIn(0, observed)
                together.wait()
            observed[page] = root
            log.write_text(f"{page}")

        with (tempfile.TemporaryDirectory() as work, patch("launch.run.subprocess.run", clone),
              patch("launch.run.run", execute)):
            root, runs = Path(work) / "root", Path(work) / "reports"
            root.mkdir()
            runs.mkdir()
            results = list(run_cases(root, args, runs))
            self.assertNotEqual(observed[4096], observed[16384])
            self.assertEqual([row[1].read_text() for row in results], ["0", "4096", "16384"])

    def test_guest_budget(self):
        for slots in range(2, 9):
            runtime, graphics = worker_counts(["runtime", "launch", "sdl2"], slots)
            self.assertEqual(runtime + graphics, slots)
            self.assertTrue(1 <= runtime <= 3)
            self.assertGreater(graphics, 0)
        self.assertEqual(worker_counts(["app"], 2), (0, 0))
        self.assertEqual(worker_counts(["launch", "sdl2"], 3), (0, 3))
        self.assertEqual(worker_counts(["runtime"], 4), (3, 0))

    def test_all_partitions_cover_every_suite_and_page_size_once(self):
        for slots in (1, 2, 3):
            checks = [item for batch in partitions(slots) for item in batch]
            self.assertCountEqual([size for size, base, _ in checks if base], [4, 16])
            self.assertCountEqual([(size, suite) for size, _, suites in checks for suite in suites],
                                  itertools.product([4, 16], CASES))


class ReuseTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.repo = Path(work.name)
        self.base = self.repo / "build/compatibility"
        source = self.base / "20261212T154102.000123Z"
        source.mkdir(parents=True)
        rows = []
        for path in artifacts(source):
            if path.suffix == ".log":
                path.write_text("test results\n")
                if path.name != "runtime-build.log":
                    rows.append(dict(name=path.stem, result="PASS"))
            else:
                path.mkdir()
                (path / "results.json").write_text("frames")
        self.source = SimpleNamespace(out=source)
        self.inputs = dict(engine="abc", Mesa="123", FEX="xyz")
        self.data = dict(pinguin="abc", status="PASS", rows=rows, reused_guests=None)
        self.publish()

    def publish(self):
        (self.source.out / "results.json").write_text(json.dumps(self.data))
        save(self.source, self.inputs)

    def reuse(self, **changes):
        out = Path(tempfile.mkdtemp(dir=self.base))
        report = SimpleNamespace(out=out, rows=[], reused=None, revision="abc")
        with redirect_stdout(StringIO()):
            restore(report, dict(self.inputs, **changes))
        return report

    def test_only_matching_complete_guest_results_are_restored(self):
        for field in self.inputs:
            self.assertIsNone(self.reuse(**{field: "changed"}).reused)
        report = self.reuse()
        self.assertEqual(report.reused, self.source.out.name)
        self.assertEqual(report.rows, self.data["rows"])
        self.assertEqual((report.out / "launch/results.json").read_text(), "frames")
        self.data["rows"][0]["result"] = "FAIL"
        self.publish()
        self.assertIsNone(self.reuse().reused)
        self.data["rows"].pop(0)
        self.publish()
        self.assertIsNone(self.reuse().reused)

    def test_changed_evidence_is_never_reused(self):
        log = self.source.out / "vk-16k.log"
        old = log.stat()
        log.write_text("test failure\n")
        os.utime(log, ns=(old.st_atime_ns, old.st_mtime_ns))
        self.assertIsNone(self.reuse().reused)
        self.publish()
        (self.source.out / "sdl2/results.json").unlink()
        self.assertIsNone(self.reuse().reused)
        (self.base / "last-guest-pass.json").write_text("{")
        self.assertIsNone(self.reuse().reused)

    def test_failed_fresh_run_invalidates_previous_pass(self):
        with (patch.dict(os.environ), redirect_stdout(StringIO()),
              patch("sys.argv", ["compatibility.py", "--groups", "runtime", "launch", "sdl2"]),
              patch.object(compatibility, "engine_revision", return_value="abc"),
              patch.object(compatibility, "engine_modified", return_value=False),
              patch.object(compatibility, "REPO", self.repo),
              patch.object(compatibility.Report, "run"),
              patch.object(compatibility, "verify_fex"), patch.object(compatibility, "verify_mesa"),
              patch.object(compatibility, "guest_inputs", return_value=self.inputs),
              patch.object(compatibility, "runtime", side_effect=ValueError("incomplete run"))):
            self.assertEqual(compatibility.main(), 1)
        self.assertIsNone(self.reuse().reused)

    def test_changed_inputs_with_identical_size_and_date(self):
        path = self.base / "FEX"
        path.write_bytes(b"old")
        before = fingerprint(self.base)
        stamp = path.stat().st_mtime_ns
        path.write_bytes(b"new")
        os.utime(path, ns=(stamp, stamp))
        self.assertNotEqual(fingerprint(self.base), before)

    def test_outdated_mesa_fails_before_launch(self):
        patches = self.base / "tools/mesa/patches"
        patches.mkdir(parents=True)
        (patches / "0019.patch").touch()
        with patch("evidence.tarfile.open") as archive:
            tar = archive.return_value.__enter__.return_value
            tar.extractfile.return_value.read.return_value = b"Zink patch: tools/mesa/patches/0019.patch\n"
            verify_mesa(self.base)
            (patches / "0020.patch").touch()
            with self.assertRaisesRegex(ValueError, "Mesa patch list differs"):
                verify_mesa(self.base)


class EvidenceTests(unittest.TestCase):
    def test_graphical_coverage(self):
        with tempfile.TemporaryDirectory() as work:
            path = Path(work) / "results.json"
            cases = [dict(target=target, bits=bits, mode="sdl2", frames=3, inputs=3, exit="0", result="PASS")
                     for target, bits in itertools.product(("native", 4096, 16384), (32, 64))]

            def check(rows, expected):
                path.write_text(json.dumps(dict(versions=["Pinguin abc"], cases=rows)))
                self.assertEqual(graphical_verdict(path, ["sdl2"], "abc"), expected)

            check(cases, "PASS")
            self.assertEqual(graphical_verdict(path, ["sdl2"], "def"), "INCOMPLETE")
            check(cases[:-1], "INCOMPLETE")
            check([cases[0], dict(cases[1], result="FAIL")], "FAIL")
            check(cases[:-1] + [cases[0]], "INCOMPLETE")
            check([*cases, cases[0]], "INCOMPLETE")
            check([*cases[:-1], dict(cases[-1], exit="141")], "FAIL")
            check([*cases[:-1], dict(cases[-1], inputs=2)], "FAIL")
            check([*cases[:-1], dict(cases[-1], result="INCONCLUSIVE")], "INCOMPLETE")

    def test_incomplete_engine_runs(self):
        pattern = r"Ran 2 tests? in "
        summary = "Ran 2 tests in 0.1s\n\nOK"
        self.assertEqual(verdict(0, summary, pattern, 2), "PASS")
        for output in ("", summary + " (skipped=1)", summary.replace("2 tests", "1 test"),
                       summary.replace("2 tests", "0 tests"), summary[:-2]):
            self.assertEqual(verdict(0, output, pattern, 2), "INCOMPLETE")
        self.assertEqual(verdict(1, summary, pattern, 2), "FAIL")

    def test_frame_and_input_order(self):
        trace = b"".join(b"viewer confirmed %d\nfixture input %d\n" % (i, i) for i in (1, 2, 3))
        self.assertFalse(confirmed(trace))
        trace += b"fixture complete\n"
        self.assertTrue(confirmed(trace))
        released = b"fixture relay unmap complete\n"
        intact = b"fixture worker mapping intact\n"
        self.assertTrue(confirmed(intact + trace, "relay-retain"))
        self.assertFalse(confirmed(trace, "relay-retain"))
        self.assertFalse(confirmed(intact + trace, "relay-unmap"))
        self.assertFalse(confirmed(intact + released + trace, "relay-unmap"))
        self.assertTrue(confirmed(released + intact + trace, "relay-unmap"))
        for marker in (b"fixture input ", b"viewer confirmed "):
            self.assertFalse(confirmed(trace.replace(marker + b"2", b"")))
            self.assertFalse(confirmed(trace.replace(marker + b"2", marker + b"1")))
            self.assertFalse(confirmed(trace + marker + b"3\n"))

    def test_partial_launch_keeps_the_last_known_step(self):
        path = "fixture executable target resolved\nfixture executable path failed with errno 2\n"
        self.assertEqual(last_observation(path), "executable path resolution failed with errno 2")
        x11 = "fixture input 1\nPINGUIN fork deadlock: pid 4 waits while pid 3 is frozen\n"
        self.assertEqual(last_observation(x11), "input 1, fork deadlock")
        sdl = ("fixture started\nfixture window created\n"
               "spent the most in ppoll 370 x, 400 ms\nspent the most in shmat 2000 x, 100 ms\n")
        self.assertEqual(last_observation(sdl), "window created, 2000 shmat calls in one sample")
        self.assertEqual(last_observation(sdl + "fixture complete\n"), "complete")

    def test_relay_wait_belongs_to_the_new_display(self):
        opened = "PINGUIN x11 connect: pid 107 fd 10 socket 5\n"
        started = "fixture input 1\nfixture relay started\n"
        wait = ("PINGUIN ipc wait: pid 107 tid 107 frozen syscall 73 nfds 1 watch 10 mask 1 "
                "socket 5/0 stream ready 1 queued 2596 rx 0 tx 12 peer rx 12@100 tx 2596@100;\n")
        trace = started + opened + wait
        self.assertEqual(last_observation(trace), "relay started, suspended X11 client with 2596 bytes queued")
        later = wait.replace("queued 2596 rx 0 tx 12", "queued 32 rx 2596 tx 32")
        self.assertEqual(last_observation(started + opened + later), "relay started, suspended X11 client with 32 bytes queued")
        self.assertEqual(last_observation(opened + started + wait), "relay started")
        for old, new in (("5/0", "6/0"), ("watch 10", "watch 9"), ("pid 107", "pid 108"),
                         ("frozen", "running"), ("queued 2596", "queued 0")):
            self.assertEqual(last_observation(started + opened + wait.replace(old, new)), "relay started")
        self.assertEqual(last_observation(trace + "fixture relay display ready\n"), "relay display ready")

    def test_wait_before_unmap_has_to_follow_the_marker(self):
        wait = "PINGUIN fork: pid 107 waits for child before syscall 215\n"
        started = "fixture relay display ready\nfixture relay unmap started\n"
        self.assertEqual(last_observation(started + wait), "parent waiting for child before munmap")
        self.assertEqual(last_observation(wait + started), "relay unmap started")
        self.assertEqual(last_observation(started + wait.replace("215", "222")), "relay unmap started")
        self.assertEqual(last_observation(started + wait + "fixture relay unmap complete\n"), "relay unmap complete")

    def test_parent_thread_and_worker_must_both_finish(self):
        frames = b"".join(b"viewer confirmed %d\nfixture input %d\n" % (i, i) for i in (1, 2, 3))
        released = b"fixture relay unmap complete\n"
        requested = b"fixture relay thread requested\n"
        created = b"fixture relay thread created\n"
        running = b"fixture relay thread running\n"
        intact = b"fixture worker mapping intact\n"
        joined = b"fixture relay thread joined\n"
        complete = frames + b"fixture complete\n"
        # A thread can run before pthread_create returns to the caller.
        early = released + requested + running + intact + created + joined + complete
        late = released + requested + created + intact + running + joined + complete
        self.assertTrue(confirmed(early, "relay-thread"))
        self.assertFalse(confirmed(early, "relay-spawn"))
        self.assertTrue(confirmed(late, "relay-spawn"))
        self.assertFalse(confirmed(late, "relay-thread"))
        for marker in (released, requested, created, running, intact, joined):
            self.assertFalse(confirmed(early.replace(marker, b""), "relay-thread"))
            self.assertFalse(confirmed(late.replace(marker, b""), "relay-spawn"))

    def test_wait_before_parent_thread_creation(self):
        wait = "PINGUIN fork: pid 111 waits for child before shared clone (flags 0x3d0f00)\n"
        start = "fixture relay thread requested\n"
        self.assertEqual(last_observation(start + wait), "parent waiting for child before thread creation")
        self.assertEqual(last_observation(start + wait.replace("shared ", "")),
                         "parent waiting for child before thread creation")
        self.assertEqual(last_observation(wait + start), "relay thread requested")
        self.assertEqual(last_observation(start + wait.replace("0x3d0f00", "0x100")), "relay thread requested")
        created = "fixture relay thread created\n"
        self.assertEqual(last_observation(start + wait + created), "thread created, no start reported")
        self.assertEqual(last_observation(start + "fixture relay thread running\n" + created), "relay thread created")

    def test_renderer_must_remain_alive_for_input(self):
        for kind in ("direct", "fork"):
            mode = "relay-gl-" + kind
            steps = ["input 1", "GL verified 1", "GL verified 2", "chain command", "renderer " + kind,
                     "chain request a", "chain request b", "chain request c", "chain launched",
                     "chain request d", "chain window received d", "input 2",
                     "chain request e", "chain window received e", "input 3",
                     "renderer complete", "chain collected", "complete"]
            trace = []
            for step in steps:
                if step.startswith("input"):
                    trace.append(f"viewer confirmed {step[-1]}\n")
                trace.append(f"fixture {step}\n")
            log = "".join(trace).encode()
            self.assertTrue(confirmed(log, mode))
            for step in steps:
                self.assertFalse(confirmed(log.replace(f"fixture {step}\n".encode(), b""), mode))
            finished = b"fixture renderer complete\n"
            self.assertFalse(confirmed(finished + log.replace(finished, b""), mode))
            self.assertFalse(confirmed(log + b"fork deadlock: pid 4\n", mode))
        stalled = "fixture chain request c\nfork deadlock: pid 4 waits\n"
        self.assertEqual(last_observation(stalled), "chain request c, fork deadlock")
        failed = "fixture renderer failed at start companion (11)\nfixture chain launched\n"
        self.assertEqual(last_observation(failed), "renderer failed at start companion (11)")

    def test_graphics_before_and_after_the_relay_command(self):
        begin = (b"viewer confirmed 1\nfixture input 1\nfixture GL verified 1\nfixture relay started\n"
                 b"fixture relay unmap complete\nfixture relay thread requested\nfixture relay thread created\n")
        command = (b"fixture relay command\nfixture relay thread running\n"
                   b"fixture worker mapping intact\nfixture relay thread joined\n")
        draw = b"fixture GL draw 2\nfixture GL verified 2\n"
        end = b"viewer confirmed 2\nfixture input 2\nviewer confirmed 3\nfixture input 3\nfixture complete\n"
        before = begin + draw + command + end
        after = begin + command + draw + end
        self.assertTrue(confirmed(before, "relay-gl"))
        self.assertTrue(confirmed(after, "relay-gl-after"))
        self.assertFalse(confirmed(before, "relay-gl-after"))
        self.assertFalse(confirmed(after, "relay-gl"))
        for marker in (b"fixture GL verified 1\n", draw, b"fixture GL verified 2\n", b"fixture relay command\n"):
            self.assertFalse(confirmed(before.replace(marker, b""), "relay-gl"))
            self.assertFalse(confirmed(after.replace(marker, b""), "relay-gl-after"))
        wait = "fork: pid 107 waits for child before syscall 19780\n"
        started = "fixture GL draw 2\n"
        self.assertEqual(last_observation(started + wait), "waiting for child before graphics host call")
        self.assertEqual(last_observation(wait + started), "second GL draw started")
        self.assertEqual(last_observation(started + wait.replace("19780", "215")), "second GL draw started")


def archive(files):
    data = BytesIO()
    with zipfile.ZipFile(data, "w") as out:
        for name, text in files.items():
            out.writestr(name, text)
    return data.getvalue()


def fetcher(responses):
    def fetch(url, key=None, raw=False, save=None):
        if save:
            Path(save).write_bytes(responses[url])
            return save
        return responses[url]
    return fetch


class ShardTests(unittest.TestCase):
    def test_a_shard_expects_only_its_word_size_and_page_size(self):
        with tempfile.TemporaryDirectory() as work:
            path = Path(work) / "results.json"
            cases = [dict(target=target, bits=32, mode="sdl2", frames=3, inputs=3, exit="0", result="PASS")
                     for target in ("native", 4096)]
            path.write_text(json.dumps(dict(versions=["Pinguin abc"], cases=cases)))
            self.assertEqual(graphical_verdict(path, ["sdl2"], "abc", (32,), (4096,)), "PASS")
            self.assertEqual(graphical_verdict(path, ["sdl2"], "abc"), "INCOMPLETE")
            self.assertEqual(graphical_verdict(path, ["sdl2"], "abc", (32, 64), (4096,)), "INCOMPLETE")

    def test_launch_shard_runs_its_cases_and_saves_no_receipt(self):
        with (tempfile.TemporaryDirectory() as work, redirect_stdout(StringIO()),
              patch("sys.argv", ["compatibility.py", "--groups", "launch", "--bits", "32", "--pages", "4096"]),
              patch.object(compatibility, "REPO", Path(work)),
              patch.object(compatibility, "engine_revision", return_value="abc"),
              patch.object(compatibility, "engine_modified", return_value=False),
              patch.object(compatibility, "verify_fex"), patch.object(compatibility, "guest_inputs") as inputs,
              patch.object(compatibility, "save") as receipt, patch.object(compatibility.Report, "run") as run):
            self.assertEqual(compatibility.main(), 0)
        command = [str(part) for part in run.call_args.args[1]]
        self.assertEqual(command[command.index("--bits") + 1:command.index("--bits") + 2], ["32"])
        self.assertEqual(command[command.index("--pages") + 1:], ["4096"])
        self.assertEqual(run.call_args.kwargs["pattern"], rf"\b{2 * len(MODES)} of {2 * len(MODES)} passed\.")
        inputs.assert_not_called()
        receipt.assert_not_called()

    def test_translation_alone_needs_no_guest_component(self):
        with (tempfile.TemporaryDirectory() as work, redirect_stdout(StringIO()),
              patch("sys.argv", ["compatibility.py", "--groups", "translation"]),
              patch.object(compatibility, "REPO", Path(work)),
              patch.object(compatibility, "engine_revision", return_value="abc"),
              patch.object(compatibility, "engine_modified", return_value=False),
              patch.object(compatibility, "verify_fex") as fex, patch.object(compatibility, "verify_mesa") as mesa,
              patch.object(compatibility, "translation") as translation):
            self.assertEqual(compatibility.main(), 0)
        translation.assert_called_once()
        fex.assert_not_called()
        mesa.assert_not_called()


class CoverageTests(unittest.TestCase):
    ENGINE = "owner/engine"

    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.work = Path(work.name)
        self.logs = {}
        for mode, test in ci.required_tests():
            name = f"{mode}-{test.split('.')[0].removeprefix('test_native_')}.log"
            self.logs[name] = self.logs.get(name, "") + f"{test.rsplit('.', 1)[1]} ({test}) ... ok\n"
        self.units = [dict(status="completed", conclusion="success", html_url="https://units")]
        self.artifacts = [dict(name="matrix-all", expired=False, archive_download_url="https://zip")]

    def cover(self):
        base = f"/repos/{self.ENGINE}/actions"
        responses = {
            f"{base}/workflows/ci.yml/runs?head_sha=abc&per_page=20": dict(workflow_runs=self.units),
            f"{base}/workflows/matrix.yml/runs?head_sha=abc&per_page=20": dict(workflow_runs=[
                dict(id=5, status="completed", conclusion="failure", html_url="https://matrix")]),
            f"{base}/runs/5/artifacts?per_page=100": dict(artifacts=self.artifacts),
            "https://zip": archive(self.logs)}
        with (patch("compatibility.REPO", self.work), patch.object(ci, "engine_repository", return_value=self.ENGINE),
              redirect_stdout(StringIO())):
            report = compatibility.Report(["coverage"], "abc")
            ci.coverage(report, "abc", "token", fetcher(responses))
        return {row["name"]: row["result"] for row in report.rows}

    def test_every_selected_result_comes_from_the_same_commit(self):
        self.assertEqual(self.cover(), {"pinguin-units": "PASS", "pinguin-matrix": "PASS"})

    def test_a_missing_or_failed_result_is_not_covered(self):
        name = next(iter(self.logs))
        first = self.logs[name].splitlines()[0]
        self.logs[name] = self.logs[name].replace(first + "\n", "")
        self.assertEqual(self.cover()["pinguin-matrix"], "INCOMPLETE")
        self.logs[name] += first.replace("... ok", "... FAIL") + "\n"
        self.assertEqual(self.cover()["pinguin-matrix"], "FAIL")
        self.logs[name] = self.logs[name].replace("... FAIL", "... skipped 'no runtime'")
        self.assertEqual(self.cover()["pinguin-matrix"], "INCOMPLETE")

    def test_expired_logs_and_failed_unit_tests_are_not_covered(self):
        self.artifacts[0]["expired"] = True
        self.units[0]["conclusion"] = "failure"
        self.assertEqual(self.cover(), {"pinguin-units": "INCOMPLETE", "pinguin-matrix": "INCOMPLETE"})

    def test_results_after_a_tests_own_output(self):
        log = ("test_a (test_native_x.X.test_a) ... ok\n"
               "test_b (test_native_x.X.test_b) ... /usr/lib/python3.12/unittest/case.py:589: ResourceWarning\n"
               "  if method() is not None:\nok\n"
               "test_c (test_native_x.X.test_c) ... skipped 'no Steam runtime'\n"
               "test_d (test_native_x.X.test_d) ... FAIL\n"
               "test_e (test_native_x.X.test_e) ... \n"
               "test_f (test_native_x.X.test_f) ... ok\n"
               "ERROR: test_f (test_native_x.X.test_f)\n")
        results = ci.test_results(log)
        self.assertEqual({name.rsplit(".", 1)[1]: value for name, value in results.items()},
                         dict(test_a="ok", test_b="ok", test_c="skipped", test_d="FAIL", test_e=None, test_f="FAIL"))


def passed(name):
    return dict(name=name, result="PASS", detail="", seconds=1)


SOURCES = {"tests/compatibility.py": "1" * 40, "App/VDF.swift": "2" * 40, "external/pinguin": "abc"}
SHIPPED = dict(FEX=dict(commit="33dd", FEX="f" * 64, FEXServer="e" * 64), root=dict(packages="p", usr="u"))
PUBLISHED = dict(name="components-abc-f-r", engine="abc", trees=dict(fex="f" * 64, root="r" * 64), **SHIPPED)
QEMU = dict(version="qemu-aarch64 version 10.0.13", sha256=ci.QEMU_SHA256)


class MergeTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.work = Path(work.name)
        self.shards = self.work / "shards"
        self.shards.mkdir()
        guests = dict(QEMU=QEMU, runtime="r", **SHIPPED)
        self.shard("app", [passed(name) for name in ci.SUITES], {})
        self.shard("translation", [passed(f"translation-{size}k") for size in (4, 16)],
                   dict(QEMU=QEMU))
        for bits, page in itertools.product((32, 64), (16384, 4096)):
            self.shard(f"launch-{bits}-{page}", [passed("launch")], guests,
                       ("launch", self.cases(bits, page, MODES)))
        for bits, page in itertools.product((32, 64), (16384, 4096)):
            self.extend("sdl2", ("sdl2", self.cases(bits, page, ["sdl2"])))
        self.shard("coverage", [passed("pinguin-units"), passed("pinguin-matrix")],
                   None)
        (self.shards / "coverage/coverage.json").write_text("{}")
        self.shard("components", [passed("components")], dict(SHIPPED))
        (self.shards / "components/manifest.json").write_text(json.dumps(PUBLISHED))

    @staticmethod
    def cases(bits, page, modes):
        return [dict(target=target, bits=bits, mode=mode, frames=3, inputs=3, exit="0", result="PASS",
                     log=f"{target}-{bits}-{mode}.log") for target in ("native", page) for mode in modes]

    def shard(self, name, rows, found, cases=None):
        path = self.shards / name
        path.mkdir()
        groups = ["coverage"] if found is None else [name.split("-")[0]]
        (path / "results.json").write_text(json.dumps(dict(status="PASS", pinguin="abc", groups=groups, rows=rows)))
        if found is not None:
            (path / "inputs.json").write_text(json.dumps(dict(engine="abc", sources=SOURCES, components=found)))
        if cases:
            self.extend(name, cases)

    def extend(self, name, cases):
        group, rows = cases
        path = self.shards / name
        if not path.exists():
            self.shard(name, [passed(group)], dict(QEMU=QEMU, runtime="r", **SHIPPED))
        results = path / group / "results.json"
        results.parent.mkdir(exist_ok=True)
        old = json.loads(results.read_text())["cases"] if results.exists() else []
        results.write_text(json.dumps(dict(versions=["Pinguin abc", "FEX 33dd"], cases=old + rows)))

    def merge(self):
        with patch("compatibility.REPO", self.work), redirect_stdout(StringIO()):
            report = compatibility.Report(["app", "translation", "launch", "sdl2", "coverage"], "abc")
            passed = ci.merge(report, sorted(self.shards.iterdir()))
        return passed, json.loads((report.out / "evidence.json").read_text())

    def edit(self, name, change, file="inputs.json"):
        path = self.shards / name / file
        data = json.loads(path.read_text())
        change(data)
        path.write_text(json.dumps(data))

    def test_complete_jobs_make_one_evidence(self):
        passed, evidence = self.merge()
        self.assertTrue(passed)
        self.assertEqual(evidence["status"], "PASS")
        self.assertEqual(evidence["sources"], SOURCES)
        self.assertEqual(evidence["components"], dict(QEMU=QEMU, runtime="r", **SHIPPED))
        self.assertEqual(evidence["published"], PUBLISHED)
        rows = {row["name"]: row for row in evidence["rows"]}
        self.assertEqual(set(rows), set(ci.ROWS))
        self.assertEqual(rows["launch"]["detail"], f"{6 * len(MODES)} of {6 * len(MODES)} passed")

    def test_a_missing_job_fails_the_merge(self):
        shutil.rmtree(self.shards / "launch-64-4096")
        self.assertEqual(self.merge()[1]["status"], "NOT PASSED")
        shutil.rmtree(self.shards / "translation")
        evidence = self.merge()[1]
        self.assertIn("translation-4k did not run", [row["detail"] for row in evidence["rows"]])

    def test_a_job_on_other_inputs_fails_the_merge(self):
        self.edit("launch-32-4096", lambda data: data["components"]["FEX"].update(FEX="0" * 64))
        self.assertFalse(self.merge()[0])

    def test_other_sources_or_engine_fail_the_merge(self):
        self.edit("app", lambda data: data["sources"].update({"App/VDF.swift": "3" * 40}))
        self.assertFalse(self.merge()[0])

    def test_a_failed_native_copy_fails_the_word_size(self):
        self.edit("launch-32-16384", lambda data: data["cases"][0].update(result="FAIL"), "launch/results.json")
        self.assertFalse(self.merge()[0])

    def test_another_qemu_fails_the_merge(self):
        for name in [path.name for path in self.shards.iterdir() if (path / "inputs.json").exists()]:
            self.edit(name, lambda data: data["components"].get("QEMU", {}).update(sha256="0" * 64))
        self.assertFalse(self.merge()[0])

    def test_publishing_other_bytes_fails_the_merge(self):
        self.edit("components", lambda data: data["components"]["root"].update(usr="v"))
        self.assertFalse(self.merge()[0])
        self.edit("components", lambda data: data["components"]["root"].update(usr="u"))
        (self.shards / "components/manifest.json").unlink()
        self.assertFalse(self.merge()[0])

    def test_a_failed_job_fails_the_merge(self):
        self.edit("sdl2", lambda data: data.update(status="NOT PASSED"), "results.json")
        self.assertFalse(self.merge()[0])


class AcceptTests(unittest.TestCase):
    REPOSITORY = "owner/metaldeck"

    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.work = Path(work.name)
        self.evidence = dict(schema=1, status="PASS", engine="abc", sources=dict(SOURCES),
                             components=json.loads(json.dumps(dict(QEMU=QEMU, runtime="r", **SHIPPED))),
                             rows=[passed(name) for name in ci.ROWS], run=dict(run_id="7"),
                             published=json.loads(json.dumps(PUBLISHED)))
        self.local = dict(engine="abc", sources=dict(SOURCES), components=json.loads(json.dumps(SHIPPED)))
        self.run = dict(id=7, path=ci.WORKFLOW, conclusion="success", html_url="https://run/7", head_sha="f" * 40)
        self.artifacts = [dict(expired=False, archive_download_url="https://evidence")]

    def accept(self, run_id=None, take=None):
        base = f"/repos/{self.REPOSITORY}/actions"
        responses = {
            f"{base}/workflows/compatibility.yml/runs?status=success&per_page=50": dict(workflow_runs=[self.run]),
            f"{base}/runs/7": self.run,
            f"{base}/runs/7/artifacts?name={ci.EVIDENCE}": dict(artifacts=self.artifacts),
            "https://evidence": archive({"evidence.json": json.dumps(self.evidence), "results.md": "# CI"})}
        with patch("compatibility.REPO", self.work), redirect_stdout(StringIO()):
            report = compatibility.Report(["ci"], "abc")
            accepted = ci.accept(report, self.local, self.REPOSITORY, "token", run_id, fetcher(responses), take)
        return accepted, report

    def test_a_run_with_the_same_inputs_is_kept(self):
        accepted, report = self.accept()
        self.assertTrue(accepted)
        self.assertEqual(json.loads((report.out / "evidence.json").read_text()), self.evidence)
        self.assertEqual((report.out / "ci-results.md").read_text(), "# CI")
        self.assertTrue(self.accept("7")[0])
        self.evidence["run"]["run_attempt"] = "2"
        accepted, report = self.accept()
        self.assertTrue(accepted)
        self.assertIn("attempt 2", report.rows[0]["detail"])

    def test_each_changed_input_is_refused(self):
        changes = [
            lambda: self.local.update(engine="abd"),
            lambda: self.local["sources"].update({"App/VDF.swift": "3" * 40}),
            lambda: self.local["sources"].update({"tests/new.py": "4" * 40}),
            lambda: self.local["components"]["FEX"].update(FEX="0" * 64),
            lambda: self.local["components"]["FEX"].update(FEXServer="0" * 64),
            lambda: self.local["components"]["root"].update(usr="v"),
            lambda: self.local["components"]["root"].update(packages="q"),
            lambda: self.evidence["components"]["QEMU"].update(sha256="0" * 64),
            lambda: self.evidence["rows"][0].update(result="FAIL"),
            lambda: self.evidence["rows"].pop(),
            lambda: self.evidence.update(status="NOT PASSED"),
            lambda: self.evidence["run"].update(run_id="8"),
            lambda: self.run.update(conclusion="failure"),
            lambda: self.run.update(path=".github/workflows/other.yml"),
            lambda: self.artifacts[0].update(expired=True),
            lambda: self.evidence["published"]["FEX"].update(FEX="0" * 64),
            lambda: self.evidence.pop("published"),
        ]
        for change in changes:
            self.setUp()
            change()
            self.assertFalse(self.accept()[0], change)

    def test_the_tested_components_are_taken_instead_of_local_ones(self):
        del self.local["components"]
        paths = dict(fex=Path("/c/fex"), root=Path("/c/root"))
        taken = []

        def take(name):
            taken.append(name)
            return json.loads(json.dumps(PUBLISHED)), paths

        self.assertEqual(self.accept(take=take)[0], paths)
        self.assertEqual(taken, [PUBLISHED["name"]])

        def other(name):
            data = json.loads(json.dumps(PUBLISHED))
            data["root"]["usr"] = "v"
            return data, paths

        self.assertFalse(self.accept(take=other)[0])

        def missing(name):
            raise ValueError("No artifact")

        self.assertFalse(self.accept(take=missing)[0])

    def test_package_commands(self):
        spec = importlib.util.spec_from_file_location("metaldeck_package", REPO / "tools/package.py")
        package = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(package)
        options = SimpleNamespace(ci_compatibility=False, ci_run=None, compatibility=False, fresh_compatibility=True,
                                  test_workers=None, jobs=None)
        name = [str(part) for part in package.compatibility_command(options)][2:]
        self.assertEqual(name, [str(REPO / "tests/compatibility.py"), "--parallel"])
        options.test_workers = 2
        self.assertEqual([str(part) for part in package.compatibility_command(options)][-2:], ["--workers", "2"])
        options.fresh_compatibility, options.compatibility = False, True
        self.assertIn("--reuse", package.compatibility_command(options))
        self.assertEqual([str(part) for part in package.components_command(options, "out.json")][2:],
                         [str(REPO / "tests/ci.py"), "components", "--output", "out.json"])
        options.ci_compatibility, options.ci_run = True, "9"
        self.assertEqual([str(part) for part in package.compatibility_command(options)][2:],
                         [str(REPO / "tests/ci.py"), "accept", "--run", "9"])
        self.assertEqual([str(part) for part in package.components_command(options, "out.json")][2:],
                         [str(REPO / "tests/ci.py"), "accept", "--output", "out.json", "--run", "9"])


@unittest.skipUnless(shutil.which("zstd"), "needs zstd")
class ComponentTests(unittest.TestCase):
    REPOSITORY = "owner/metaldeck"

    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.work = Path(work.name)
        self.fex, self.root = self.work / "fex", self.work / "root"
        (self.fex / "usr").mkdir(parents=True)
        (self.fex / "FEX").write_bytes(b"fex")
        (self.root / "usr/bin").mkdir(parents=True)
        (self.root / "usr/bin/tool").write_bytes(b"tool")
        (self.root / "usr/bin/tool").chmod(0o755)
        (self.root / "bin").symlink_to("usr/bin")
        self.later = (datetime.now(timezone.utc) + timedelta(days=60)).isoformat()

    def artifact(self, name="components-abc", **changes):
        return dict(dict(name=name, expired=False, expires_at=self.later, size_in_bytes=1 << 20,
                         archive_download_url=f"https://{name}"), **changes)

    def test_publish_packs_the_tested_bytes_once(self):
        data = dict(name="components-abc", engine="abc", trees=dict(fex=fingerprint(self.fex),
                    root=fingerprint(self.root)), **SHIPPED)
        out = self.work / "out"
        with (patch("compatibility.REPO", self.work), patch.object(ci, "manifest", return_value=data),
              patch.object(ci, "source_ids", return_value=SOURCES), patch.object(ci, "FEX", self.fex),
              patch.object(ci, "ROOT", self.root), patch.dict(os.environ, GITHUB_REPOSITORY=self.REPOSITORY),
              redirect_stdout(StringIO())):
            report = compatibility.Report(["components"], "abc")
            listing = f"/repos/{self.REPOSITORY}/actions/artifacts?name=components-abc&per_page=20"
            soon = self.artifact(expires_at=(datetime.now(timezone.utc) + timedelta(days=3)).isoformat())
            self.assertEqual(ci.publish(report, out, "t", fetcher({listing: dict(artifacts=[soon])})),
                             ("components-abc", True))
            self.assertEqual(sorted(path.name for path in out.iterdir()),
                             ["fex.tar.zst", "manifest.json", "root.tar.zst"])
            self.assertEqual(json.loads((report.out / "inputs.json").read_text())["components"], SHIPPED)
            shutil.rmtree(out)
            self.assertEqual(ci.publish(report, out, "t", fetcher({listing: dict(artifacts=[self.artifact()])})),
                             ("components-abc", False))
            self.assertFalse(out.exists())

    def published_zip(self, trees=None):
        out = self.work / "artifact"
        out.mkdir()
        data = dict(name="components-abc", engine="abc",
                    trees=trees or dict(fex=fingerprint(self.fex), root=fingerprint(self.root)), **SHIPPED)
        (out / "manifest.json").write_text(json.dumps(data))
        for name, path in (("fex", self.fex), ("root", self.root)):
            subprocess.run(["tar", "-I", "zstd", "-cf", out / f"{name}.tar.zst", "-C", path, "."], check=True)
        return archive({path.name: path.read_bytes() for path in out.iterdir()}), data

    def test_downloaded_components_are_verified_and_cached(self):
        payload, data = self.published_zip()
        listing = f"/repos/{self.REPOSITORY}/actions/artifacts?name=components-abc&per_page=20"
        responses = {listing: dict(artifacts=[self.artifact(expired=True), self.artifact()]),
                     "https://components-abc": payload}
        cache = self.work / "cache"
        with redirect_stdout(StringIO()):
            found, paths = ci.obtain(self.REPOSITORY, "components-abc", "t", fetcher(responses), cache)
            self.assertEqual(found, data)
            self.assertEqual(fingerprint(paths["root"]), fingerprint(self.root))
            self.assertEqual((paths["fex"] / "FEX").read_bytes(), b"fex")
            self.assertEqual(ci.obtain(self.REPOSITORY, "components-abc", "t", fetcher({}), cache)[1], paths)
            (paths["root"] / "usr/bin/tool").write_bytes(b"changed")
            self.assertEqual(ci.obtain(self.REPOSITORY, "components-abc", "t", fetcher(responses), cache)[1], paths)
            self.assertEqual((paths["root"] / "usr/bin/tool").read_bytes(), b"tool")

    def test_a_download_that_differs_from_its_manifest_is_refused(self):
        payload, _ = self.published_zip(trees=dict(fex=fingerprint(self.fex), root="0" * 64))
        listing = f"/repos/{self.REPOSITORY}/actions/artifacts?name=components-abc&per_page=20"
        responses = {listing: dict(artifacts=[self.artifact()]), "https://components-abc": payload}
        with redirect_stdout(StringIO()), self.assertRaisesRegex(ValueError, "root"):
            ci.obtain(self.REPOSITORY, "components-abc", "t", fetcher(responses), self.work / "cache")
        with redirect_stdout(StringIO()), self.assertRaisesRegex(ValueError, "No artifact"):
            ci.obtain(self.REPOSITORY, "components-abc", "t",
                      fetcher({listing: dict(artifacts=[self.artifact(expired=True)])}), self.work / "cache")

    def test_the_newest_components_of_the_pin(self):
        base = f"/repos/{self.REPOSITORY}/actions/artifacts?per_page=100&page=1"
        found = [self.artifact("components-abcdef123456-new", expired=True), self.artifact("shard-app"),
                 self.artifact("components-abcdef123456-old"), self.artifact("components-000000000000-x")]
        self.assertEqual(ci.latest(self.REPOSITORY, "abcdef1234567890", "t", fetcher({base: dict(artifacts=found)})),
                         "components-abcdef123456-old")
        with self.assertRaisesRegex(ValueError, "local-components"):
            ci.latest(self.REPOSITORY, "fedcba1234567890", "t", fetcher({base: dict(artifacts=found)}))


if __name__ == "__main__":
    unittest.main()
