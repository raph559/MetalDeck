from contextlib import redirect_stdout
from io import StringIO
import itertools
import json
import os
from pathlib import Path
import shutil
from threading import Barrier
from types import SimpleNamespace
import tempfile
import unittest
from unittest.mock import patch

import compatibility
from compatibility import graphical_verdict, verdict, worker_counts
from evidence import artifacts, fingerprint, restore, save, verify_mesa
from launch.run import confirmed, last_observation, run_cases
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


if __name__ == "__main__":
    unittest.main()
