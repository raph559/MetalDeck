import itertools
import json
from pathlib import Path
import tempfile
import unittest

from compatibility import graphical_verdict, verdict
from launch.run import confirmed, last_observation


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


if __name__ == "__main__":
    unittest.main()
