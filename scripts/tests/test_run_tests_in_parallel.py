"""Tests for scripts/run_tests_in_parallel.py: every test type lands in exactly one chunk, and a
run that executes fewer tests than `swift test list` lists counts as failed. After a failed run,
unchanged code reruns only what has not passed, and changed code runs what failed first."""
import collections
import contextlib
import importlib.util
import io
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

SPEC = importlib.util.spec_from_file_location(
    "run_tests_in_parallel", Path(__file__).resolve().parents[1] / "run_tests_in_parallel.py"
)
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)


class MakeChunksTests(unittest.TestCase):
    def test_every_type_once_and_gated_types_spread(self):
        per_type = collections.Counter({f"T{i}": (i % 7) + 1 for i in range(40)})
        gated = {f"T{i}" for i in range(0, 40, 5)}
        with mock.patch.object(mod, "rules_gated_types", return_value=gated):
            chunks = mod.make_chunks(per_type, 6)
        flat = [t for c in chunks for t in c]
        self.assertEqual(sorted(flat), sorted(per_type))
        gated_per_chunk = [sum(1 for t in c if t in gated) for c in chunks]
        self.assertLessEqual(max(gated_per_chunk) - min(gated_per_chunk), 1)

    def test_fewer_types_than_chunks(self):
        with mock.patch.object(mod, "rules_gated_types", return_value=set()):
            chunks = mod.make_chunks(collections.Counter({"A": 3, "B": 1}), 9)
        self.assertEqual(sorted(t for c in chunks for t in c), ["A", "B"])


class CountCheckTests(unittest.TestCase):
    def setUp(self):
        self.dir = self.enterContext(tempfile.TemporaryDirectory())

    def run_main(self, ran_per_chunk):
        per_type = collections.Counter({"A": 2, "B": 2})
        calls = iter(ran_per_chunk)

        def fake_run_chunk(k, types, logdir):
            log = Path(logdir) / f"chunk{k}.log"
            log.write_text("")
            return 0, next(calls), 0, 0.0, log

        with mock.patch.object(mod, "listed_tests", return_value=per_type), \
             mock.patch.object(mod, "rules_gated_types", return_value=set()), \
             mock.patch.object(mod, "run_chunk", side_effect=fake_run_chunk), \
             mock.patch.object(mod, "LOG_DIR", Path(self.dir) / "logs"), \
             mock.patch.object(mod, "STATE_FILE", Path(self.dir) / "state.json"), \
             mock.patch.object(mod, "TIMES_FILE", Path(self.dir) / "times.json"), \
             mock.patch.object(sys, "argv", ["x", "--workers", "1"]), \
             mock.patch("builtins.print"):
            return mod.main()

    def test_all_tests_ran_passes(self):
        self.assertEqual(self.run_main([2, 2]), 0)

    def test_missing_tests_fail_the_run(self):
        self.assertNotEqual(self.run_main([2, 1]), 0)


class RerunTests(unittest.TestCase):
    """Twelve types of one test each in three chunks per worker; `fail` names the failing types."""

    def setUp(self):
        self.dir = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.per_type = collections.Counter({f"T{i:02d}": 1 for i in range(12)})
        self.log_text = ""

    def run_main(self, fail=(), before="code1", start=None, end=None, workers=1, passing_waits_for=None, **env):
        """Returns (exit status, chunks in the order they ran, output). A chunk that passes ends only
        after the run has printed `passing_waits_for`."""
        ran = []
        now = [start or before, end or start or before]

        def fake_run_chunk(k, types, logdir):
            ran.append(types)
            log = Path(logdir) / f"chunk{k}.log"
            log.write_text(self.log_text)
            for _ in range(2000):
                if not passing_waits_for or set(fail) & set(types) or passing_waits_for in out.getvalue():
                    break
                time.sleep(0.005)
            return int(bool(set(fail) & set(types))), len(types), 0, 1.0, log

        out = io.StringIO()
        with mock.patch.object(mod, "listed_tests", return_value=self.per_type), \
             mock.patch.object(mod, "rules_gated_types", return_value=set()), \
             mock.patch.object(mod, "run_chunk", side_effect=fake_run_chunk), \
             mock.patch.object(mod, "code_fingerprint", side_effect=lambda: now.pop(0)), \
             mock.patch.object(mod, "LOG_DIR", self.dir / "logs"), \
             mock.patch.object(mod, "STATE_FILE", self.dir / "state.json"), \
             mock.patch.object(mod, "TIMES_FILE", self.dir / "times.json"), \
             mock.patch.dict(os.environ, env), \
             mock.patch.object(sys, "argv", ["x", "--workers", str(workers), "--code", before]), \
             contextlib.redirect_stdout(out):
            return mod.main(), ran, out.getvalue()

    def types(self, chunks):
        return sorted(t for c in chunks for t in c)

    def test_same_code_reruns_only_the_failed_chunk_and_names_it_intermittent(self):
        status, first, _ = self.run_main(fail=["T00"])
        self.assertNotEqual(status, 0)
        self.assertEqual(self.types(first), sorted(self.per_type))
        status, second, out = self.run_main()
        self.assertEqual(status, 0)
        self.assertEqual(second, [c for c in first if "T00" in c])
        self.assertIn("INTERMITTENT", out)
        self.assertIn("without naming a test: " + ", ".join(second[0]), out)
        self.assertIn("8 of them passed in the earlier run", out)
        self.assertIn("✔ Test run with 12 tests", out)
        # A pass clears the record: the next run is complete again.
        self.assertEqual(self.types(self.run_main()[1]), sorted(self.per_type))

    def test_intermittent_names_each_failure_not_the_whole_chunk(self):
        self.log_text = "✘ Test one() recorded an issue at A.swift:4:46: Expectation failed: x\n✘ Test one() failed after 1 seconds with 1 issue.\n"
        self.run_main(fail=["T00"])
        self.log_text = "✘ Test two() recorded an issue at B.swift:7:1: Expectation failed: y\n"
        self.run_main(fail=["T00"])
        out = self.run_main()[2]
        self.assertIn("[tests]   ✘ Test one() recorded an issue at A.swift:4:46", out)
        self.assertIn("[tests]   ✘ Test two() recorded an issue at B.swift:7:1", out)
        self.assertNotIn("failed after", out)
        self.assertNotIn("without naming a test", out)

    def test_same_code_failing_again_stays_failed(self):
        self.run_main(fail=["T00"])
        status, _, out = self.run_main(fail=["T00"])
        self.assertNotEqual(status, 0)
        self.assertIn("find the cause", out)
        self.assertEqual(len(self.run_main()[1]), 1)

    def test_changed_code_runs_everything_with_the_failed_chunk_first(self):
        _, first, _ = self.run_main(fail=["T05"])
        status, second, out = self.run_main(before="code2")
        self.assertEqual(status, 0)
        self.assertEqual(second[0], next(c for c in first if "T05" in c))
        self.assertEqual(self.types(second), sorted(self.per_type))
        self.assertNotIn("passed in the earlier run", out)

    def test_changed_code_stops_when_the_failed_chunk_fails_again(self):
        self.run_main(fail=["T05"], workers=2)
        status, second, _ = self.run_main(fail=["T05"], before="code2", passing_waits_for="no further chunk starts")
        self.assertNotEqual(status, 0)
        self.assertLess(len(second), 3)
        # The chunks that never started run in the next attempt on that code.
        status, third, _ = self.run_main(before="code2")
        self.assertEqual(status, 0)
        self.assertEqual(self.types(third + [c for c in second if "T05" not in c]), sorted(self.per_type))

    def assert_next_run_is_complete(self, **kwargs):
        self.assertEqual(self.types(self.run_main(**kwargs)[1]), sorted(self.per_type))

    def test_nothing_is_reused_when_the_code_moved_between_build_and_start(self):
        self.run_main(fail=["T00"], before="code1", start="code2")
        self.assert_next_run_is_complete(before="code1")

    def test_nothing_is_reused_when_the_code_moved_during_the_run(self):
        self.run_main(fail=["T00"], before="code1", end="code2")
        self.assert_next_run_is_complete(before="code1")

    def test_nothing_is_reused_on_request(self):
        self.run_main(fail=["T00"])
        self.assert_next_run_is_complete(SPINLAB_TEST_ALL_CHUNKS="1")

    def test_nothing_is_reused_when_the_failed_run_is_too_old(self):
        self.run_main(fail=["T00"])
        with mock.patch.object(mod, "RESUME_MAX_SEC", -1):
            self.assert_next_run_is_complete()

    def test_nothing_is_reused_when_the_test_list_changed(self):
        self.run_main(fail=["T00"])
        self.per_type["T99"] = 1
        self.assert_next_run_is_complete()

    def test_slowest_chunk_first(self):
        self.assertEqual(mod.slowest_first([["a"], ["b", "c"], ["d"]], {"a": 1, "b": 2, "c": 3, "d": 9}),
                         [["d"], ["b", "c"], ["a"]])
        self.assertEqual(mod.slowest_first([["a"], ["b"]], {}), [["a"], ["b"]])


class CodeFingerprintTests(unittest.TestCase):
    def test_changes_with_content_untracked_files_settings_and_commit_but_not_ignored_files(self):
        with tempfile.TemporaryDirectory() as td:
            repo, tools = Path(td) / "repo", Path(td) / "bin"
            repo.mkdir()
            tools.mkdir()
            (tools / "swift").write_text("#!/bin/sh\necho Swift 1\n")
            (tools / "swift").chmod(0o755)

            def git(*args):
                return subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=test@example.org", *args],
                                      cwd=repo, check=True, capture_output=True, text=True).stdout

            git("init", "-q")
            (repo / ".gitignore").write_text("ignored\n")
            (repo / "a").write_text("1")
            git("add", "-A")
            git("commit", "-qm", "base")
            with mock.patch.object(mod, "REPO", repo), \
                 mock.patch.dict(os.environ, {"PATH": f"{tools}:{os.environ['PATH']}"}):
                base = mod.code_fingerprint()
                self.assertTrue(base)
                (repo / "ignored").write_text("x")
                with mock.patch.dict(os.environ, {"SPINLAB_TEST_WORKERS": "2"}):
                    self.assertEqual(mod.code_fingerprint(), base)
                with mock.patch.dict(os.environ, {"SPINLAB_AFM_SAMPLE_ROOT": "/x"}):
                    self.assertNotEqual(mod.code_fingerprint(), base)
                (repo / "a").write_text("2")
                changed = mod.code_fingerprint()
                (repo / "new").write_text("x")
                seen = {base, changed, mod.code_fingerprint()}
                self.assertEqual(len(seen), 3)
                self.assertEqual(git("status", "--short"), " M a\n?? new\n")
                git("add", "-A")
                git("commit", "-qm", "change")
                self.assertNotIn(mod.code_fingerprint(), seen)


if __name__ == "__main__":
    unittest.main()
