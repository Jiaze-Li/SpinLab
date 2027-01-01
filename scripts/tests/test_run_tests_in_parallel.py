"""Tests for scripts/run_tests_in_parallel.py: every test type lands in exactly one chunk, and a
run that executes fewer tests than `swift test list` lists counts as failed. After a failed run,
unchanged code reruns only what has not passed, and changed code runs what failed first."""
import collections
import contextlib
import fcntl
import importlib.util
import io
import os
import re
import shutil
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

sys.path.insert(0, str(Path(__file__).resolve().parent))
import fake_review  # noqa: E402

PROGRAMS = {"xctest": lambda names: ["xctest", names], "swift-testing": lambda regex: ["helper", regex]}


class ChunkCommandTests(unittest.TestCase):
    def test_each_type_goes_to_the_program_of_its_library_once(self):
        types = ["Suite", "Case", "Other", "Case2"]
        xctest, helper = mod.chunk_commands(types, {"Case", "Case2", "Elsewhere"}, PROGRAMS)
        self.assertEqual(xctest, ["xctest", "SpinLabAppTests.Case,SpinLabAppTests.Case2"])
        self.assertEqual(helper, ["helper", r"^SpinLabAppTests\.(Suite|Other)(/|\.|$)"])
        self.assertEqual([c[0] for c in mod.chunk_commands(["Case"], {"Case"}, PROGRAMS)], ["xctest"])
        self.assertEqual([c[0] for c in mod.chunk_commands(["Suite"], {"Case"}, PROGRAMS)], ["helper"])

    def test_the_list_is_complete_when_swiftpm_waited_for_its_lock_first(self):
        # SwiftPM ends its message without a newline, so the first test follows on the same line.
        listed = ("Another instance of SwiftPM (PID: 7) is already running using '/x/.build', waiting until that "
                  "process has finished execution...SpinLabAppTests.Suite/first()\n"
                  "SpinLabAppTests.Suite/second(a:b:)\nSpinLabAppTests.freeTest()\n"
                  "SpinLabAppTests.Case/testOne\nSpinLabAppTests.Skipped/x()\n")
        with mock.patch.object(mod.subprocess, "run", return_value=mock.Mock(stdout=listed)):
            per_type, xctest = mod.listed_tests({"Skipped"})
        self.assertEqual(per_type, {"Suite": 2, "freeTest()": 1, "Case": 1})
        self.assertEqual(xctest, {"Case"})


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

        def fake_run_chunk(k, commands, logdir):
            log = Path(logdir) / f"chunk{k}.log"
            log.write_text("")
            return 0, next(calls), 0, 0.0, log

        with mock.patch.object(mod, "listed_tests", return_value=(per_type, set())), \
             mock.patch.object(mod, "test_programs", return_value=PROGRAMS), \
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


class SkippedTests(unittest.TestCase):
    """A test that did not run is named; on a GitHub Mac only SPINLAB_ opt-in skips are allowed."""
    LOG = """\
➜  Test "real IBW" skipped: "SPINLAB_REAL_AFM_FILES=1 not set (manual real-AFM check)"
➜  Test noFixture() skipped.
➜  Test optIn(value:) skipped: "SPINLAB_REAL_VAULT not set"
✔  Test skippedNothing() passed after 0.001 seconds.
"""

    def report(self, skipped, on_github):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            return mod.report_skipped(skipped, on_github), out.getvalue()

    def test_named_with_their_reason(self):
        skipped = mod.skipped_tests(self.LOG)
        self.assertEqual(skipped, [["real IBW", "SPINLAB_REAL_AFM_FILES=1 not set (manual real-AFM check)"],
                                   ["noFixture()", "no reason given"],
                                   ["optIn(value:)", "SPINLAB_REAL_VAULT not set"]])
        status, out = self.report(skipped, on_github=False)
        self.assertEqual(status, 0)
        self.assertIn(f"[tests] {mod.NOT_RUN}noFixture() (no reason given)\n", out)
        self.assertIn("2 opt-in tests skipped", out)

    def test_only_opt_in_tests_may_skip_on_github(self):
        real_afm, unmarked, opt_in = mod.skipped_tests(self.LOG)
        self.assertEqual(self.report([real_afm, opt_in], on_github=True)[0], 0)
        status, out = self.report([real_afm, unmarked], on_github=True)
        self.assertEqual(status, 1)
        self.assertIn("without a SPINLAB_ opt-in gate: noFixture()", out)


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

        def fake_run_chunk(k, commands, logdir):
            types = re.search(r"\\\.\((.*?)\)", commands[0][-1]).group(1).split("|")
            ran.append(types)
            log = Path(logdir) / f"chunk{k}.log"
            log.write_text(self.log_text)
            for _ in range(2000):
                if not passing_waits_for or set(fail) & set(types) or passing_waits_for in out.getvalue():
                    break
                time.sleep(0.005)
            return int(bool(set(fail) & set(types))), len(types), 0, 1.0, log

        out = io.StringIO()
        with mock.patch.object(mod, "listed_tests", return_value=(self.per_type, set())), \
             mock.patch.object(mod, "test_programs", return_value=PROGRAMS), \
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


class GuardedRunTests(unittest.TestCase):
    """Two separate invocations of the public command, with a Swift stand-in."""

    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.repo = root / "repo"
        scripts = self.repo / "scripts"
        scripts.mkdir(parents=True)
        for name in ("run_full_tests.sh", "run_tests_in_parallel.py", "swift_test_watchdog.py",
                     "test_machine_guard.py", "delivery_evidence.py", "test_files.py", "test_files_reaper.sh",
                     "cloud_full_run.py", "ci_mac.py", "run_python_tests.py",
                     "test_failure_record.py"):
            shutil.copy2(Path(mod.__file__).parent / name, scripts / name)
        (self.repo / ".gitignore").write_text(".build/\n__pycache__/\n")
        (root / "swift").write_text("""#!/bin/bash
case "$1" in
  --version) echo 'Swift fixture' ;;
  build) echo "build in $SPINLAB_TEST_FILES" ;;
  test)
    if [[ $2 == list ]]; then
      # macOS /bin/bash can drop leading zeros in brace expansions. Keep the T01 failure target.
      printf 'SpinLabAppTests.T%02d/test()\\n' {1..12}
    elif [[ "$*" == *T01* && -f "$HOME/fail" ]]; then
      echo 'Test run with 1 test in 1 suite failed'
      exit 1
    else
      echo 'Test run with 1 test in 1 suite passed'
    fi ;;
  *) exit 2 ;;
esac
""")
        (root / "swift").chmod(0o755)
        # The programs `swift test` starts, and the built test bundle.
        tools, self.bundle = root / "toolchain" / "usr", self.repo / ".build/arm64/debug/SpinLabPackageTests.xctest"
        self.helper = tools / "libexec/swift/pm/swiftpm-testing-helper"
        for path, text in (
            (root / "xcrun", f'case "$*" in *platform-path) echo {root} ;; *) echo {tools}/bin/$2 ;; esac'),
            (tools / "bin/xctest", "exit 3"),
            # macOS SIP strips DYLD_* before /bin/bash starts, so record the env arg in the watchdog wrapper below.
            (self.helper, 'exec swift test "$@"'),
            (self.bundle / "Contents/MacOS/SpinLabPackageTests", ""),
        ):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(f"#!/bin/bash\n{text}\n")
            path.chmod(0o755)
        real_watchdog = scripts / "swift_test_watchdog.py"
        saved_watchdog = scripts / "real_swift_test_watchdog.py"
        real_watchdog.rename(saved_watchdog)
        real_watchdog.write_text(f"""#!/usr/bin/env python3
import os, sys
from pathlib import Path
args = sys.argv[1:]
if any(a.endswith("swiftpm-testing-helper") for a in args):
    dyld = next((a.split("=", 1)[1] for a in args if a.startswith("DYLD_FRAMEWORK_PATH=")), "")
    with open(Path(os.environ["HOME"]) / "helper-calls", "a") as fh:
        fh.write(dyld + "\\n")
os.execv(sys.executable, [sys.executable, {str(saved_watchdog)!r}, *args])
""")
        real_watchdog.chmod(0o755)
        (self.repo / ".build/debug").symlink_to("arm64/debug")
        fake_review.install(root)
        self.review = root / "review"
        self.fail_marker = root / "fail"
        self.env = {k: v for k, v in os.environ.items()
                    if not k.startswith(("SPINLAB_", "GIT_")) and k != "DIRHELPER_USER_DIR_SUFFIX"}
        self.env.update(HOME=str(root), TMPDIR=str(root), PATH=f"{root}:{os.environ['PATH']}",
                        SPINLAB_TEST_WORKERS="4", SPINLAB_TEST_LOCK_FILE=str(root / "test.lock"),
                        SPINLAB_GAME_MODE_CMD="echo off")
        for args in (["init", "-q"], ["add", "."], ["commit", "-qm", "fixture"],
                     ["update-ref", "refs/remotes/origin/main", "HEAD"]):
            subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=test@example.org", *args],
                           cwd=self.repo, env=self.env, check=True)

    def launch(self, *args):
        return subprocess.run(["./scripts/run_full_tests.sh", *args], cwd=self.repo, env=self.env,
                              capture_output=True, text=True, timeout=60)

    def test_preflight_stops_before_queue_or_build(self):
        for args in [(), ("--diagnostic",), ("--diagnostic", "--reason", " "),
                     ("--final", "--filter", "T01")]:
            result = self.launch(*args)
            self.assertEqual(result.returncode, 2, result)
            self.assertIn("--filter", result.stderr)
            self.assertNotIn("[machine-guard]", result.stdout)
        (self.repo / "unfinished").touch()
        final = self.launch("--final")
        self.assertEqual(final.returncode, 2, final)
        self.assertIn("Uncommitted changes", final.stderr)
        self.assertNotIn("build in", final.stdout)
        filtered = self.launch("--filter", "T01")
        self.assertEqual(filtered.returncode, 0, filtered)
        self.assertNotIn("chunks on", filtered.stdout)

    def test_final_waits_for_a_passed_review_of_this_commit(self):
        def refused(reason, *args):
            result = self.launch("--final", *args)
            self.assertEqual(result.returncode, 2, result)
            self.assertIn(reason, result.stderr)
            self.assertNotIn("[machine-guard]", result.stdout)
            self.assertNotIn("build in", result.stdout)
            return result.stderr

        why = ("--without-review", "no result can exist")
        for state, reason in (("draft", "still a Draft"), ("CHANGES_REQUESTED", "not READY (CHANGES_REQUESTED)")):
            with self.subTest(state=state):
                self.review.write_text(state)
                self.assertNotIn("--without-review", refused(reason))
                refused(reason, *why)  # a stated reason does not replace the review
        for state, reason in (("none", "no open PR"), ("old", "no result yet"),
                              ("offline", "could not be read (error connecting")):
            with self.subTest(state=state):
                self.review.write_text(state)
                self.assertIn("--without-review", refused(reason))
                allowed = self.launch("--final", *why)
                self.assertEqual(allowed.returncode, 0, allowed)
                self.assertIn(reason, allowed.stdout)
                self.assertIn("record this in the PR: no result can exist", allowed.stdout)
        # Work before the review stays possible, and the way out has to name its reason.
        self.assertEqual(self.launch("--filter", "T01").returncode, 0)
        self.assertEqual(self.launch("--final", "--without-review", " ").returncode, 2)
        self.review.write_text("READY")
        passed = self.launch("--final")
        self.assertEqual(passed.returncode, 0, passed)
        self.assertIn("review of #7 is READY", passed.stdout)

    def test_a_busy_mac_also_waits_at_github_and_the_first_free_mac_does_the_run(self):
        home = Path(self.env["HOME"])
        self.env["SPINLAB_LOCK_POLL_SEC"] = "0.1"
        for github_first in (True, False):
            with self.subTest(github_first=github_first), open(self.env["SPINLAB_TEST_LOCK_FILE"], "w") as busy:
                (home / "github-writes").unlink(missing_ok=True)
                fcntl.flock(busy, fcntl.LOCK_EX)
                final = subprocess.Popen(["./scripts/run_full_tests.sh", "--final"], cwd=self.repo, env=self.env,
                                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
                deadline = time.monotonic() + 30
                while not (home / "github-writes").exists() and time.monotonic() < deadline:
                    time.sleep(0.1)
                if github_first:
                    (home / "github-mac").touch()
                    final.kill()  # a cut-off command, started again, finds its run at GitHub
                    final.communicate()
                    result = self.launch("--final")
                    out, status = result.stdout, result.returncode
                    (home / "github-mac").unlink()
                else:
                    fcntl.flock(busy, fcntl.LOCK_UN)
                    out, status = final.communicate(timeout=60)[0], final.returncode
                self.assertEqual(status, 0, out)
                self.assertIn("12 of 12 tests ran, passed", out)
                self.assertEqual("build in" in out, not github_first, out)
                self.assertEqual((home / "github-writes").read_text().split(),
                                 ["dispatches"] if github_first else ["dispatches", "cancel"])

    def test_groups_run_without_swiftpm_and_one_by_one_when_that_is_impossible(self):
        # `swift test` keeps SwiftPM's lock until its tests end, so groups that use it cannot run side by side.
        first = self.launch("--final")
        self.assertEqual(first.returncode, 0, first)
        self.assertIn("12 chunks on 4 workers", first.stdout)
        calls = (Path(self.env["HOME"]) / "helper-calls").read_text().splitlines()
        self.assertEqual(len(calls), 12)
        self.assertIn("/Developer/Library/Frameworks:", calls[0])
        # SwiftPM's newer build system names the bundle after the test target.
        old = self.bundle / "Contents/MacOS/SpinLabPackageTests"
        old.rename(old.with_name("SpinLabAppTests"))
        self.bundle.rename(self.bundle.with_name("SpinLabAppTests.xctest"))
        newer = self.launch("--final")
        self.assertEqual(newer.returncode, 0, newer)
        self.assertIn("12 chunks on 4 workers", newer.stdout)
        self.helper.unlink()
        second = self.launch("--final")
        self.assertEqual(second.returncode, 0, second)
        self.assertIn("swiftpm-testing-helper", second.stdout)
        self.assertIn("12 chunks on 1 workers", second.stdout)
        self.assertIn("12 of 12 tests ran, passed", second.stdout)

    def test_diagnostics_preserve_the_failed_final_run(self):
        self.fail_marker.touch()
        self.assertEqual(self.launch("--final").returncode, 1)
        record = self.repo / ".build/spinlab-full-run.json"
        saved = record.read_bytes()
        self.fail_marker.unlink()
        probe = self.launch("--diagnostic", "--reason", "reproduce under load")
        self.assertEqual(probe.returncode, 0, probe)
        self.assertIn("12 chunks on 4 workers", probe.stdout)
        self.assertIn("reproduce under load", probe.stdout)
        self.assertEqual(record.read_bytes(), saved)
        self.assertTrue(list((self.repo / ".build/spinlab-test-logs").glob("*/chunk*.log")))

    def test_new_main_only_blocks_on_a_conflict(self):
        def commit(name, content):
            (self.repo / name).write_text(content)
            for args in (["add", name], ["commit", "-qm", "change"]):
                git(*args)

        def git(*args):
            subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=test@example.org", *args],
                           cwd=self.repo, env=self.env, check=True)

        git("checkout", "-qb", "topic")
        commit("shared", "topic")
        git("checkout", "-qb", "other", "origin/main")
        commit("other", "independent")
        git("update-ref", "refs/remotes/origin/main", "HEAD")
        git("checkout", "-q", "topic")
        self.assertEqual(self.launch("--final").returncode, 0)
        git("checkout", "-q", "other")
        commit("shared", "conflicting")
        git("update-ref", "refs/remotes/origin/main", "HEAD")
        git("checkout", "-q", "topic")
        result = self.launch("--final")
        self.assertEqual(result.returncode, 2, result)
        self.assertIn("conflicts", result.stderr)
        self.assertNotIn("build in", result.stdout)

    def test_new_private_folder_reuses_only_passed_groups(self):
        self.fail_marker.touch()
        first = self.launch("--final")
        self.assertEqual(first.returncode, 1, first)
        self.assertIn("12 chunks on 4 workers", first.stdout)
        self.fail_marker.unlink()
        second = self.launch("--final")
        self.assertEqual(second.returncode, 0, second)
        self.assertNotEqual(next(s for s in first.stdout.splitlines() if s.startswith("build in ")),
                            next(s for s in second.stdout.splitlines() if s.startswith("build in ")))
        self.assertIn("11 of them passed in the earlier run", second.stdout)
        self.assertIn("INTERMITTENT", second.stdout)

    def test_change_of_input_still_runs_every_group(self):
        self.fail_marker.touch()
        self.assertEqual(self.launch("--final").returncode, 1)
        self.fail_marker.unlink()
        self.env["SPINLAB_AFM_SAMPLE_ROOT"] = "/changed"
        second = self.launch("--final")
        self.assertEqual(second.returncode, 0, second)
        self.assertIn("12 chunks on 4 workers", second.stdout)
        self.assertNotIn("earlier run", second.stdout)


if __name__ == "__main__":
    unittest.main()
