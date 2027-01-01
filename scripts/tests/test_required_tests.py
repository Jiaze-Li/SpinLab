"""scripts/required_tests.py: every required test needs a pass that can be checked."""
import contextlib
import io
import subprocess
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ci_mac  # noqa: E402
import cloud_full_run as cloud  # noqa: E402
import delivery_evidence  # noqa: E402
import required_tests as mod  # noqa: E402

BASE, HEAD, BOTH_PRS, OTHER = "b" * 40, "a" * 40, "c" * 40, "d" * 40
SWIFT = ["./scripts/run_full_tests.sh", "--final"]
GREEN = "2026-12-24T01:00:01Z [tests] 64/64 checks passed\n"


def checks(*lists, python=False, research=False):
    return [*lists, {"id": "python-suite", "argv": [], "required": python}, {"id": "research-e2e", "argv": [], "required": research}]


def job(status="completed", conclusion="success", runner=7):
    return {"id": 1, "name": cloud.JOB, "labels": ["macos-latest"], "runner_id": runner, "status": status, "conclusion": conclusion}


def note(test, commit=HEAD, env="local-macos", result="passed", who="OWNER"):
    line = f"<!-- agent-delivery:test-evidence test={test} commit={commit} env={env} result={result} -->"
    return {"author_association": who, "body": f"map\n{line}\n"}


class RequiredTestsCase(unittest.TestCase):
    def look(self, needed, comments=(), runs=None, linux=None, paths="Sources/App.swift", log=GREEN, body="", missing=()):
        """The states for a change with ``needed`` checks. runs: commit -> [(title, job)], newest first."""
        runs, linux, self.asked = runs or {}, linux or {}, []

        def api(path, *args):
            self.assertNotIn("-X", args, "looking for evidence must start nothing")
            self.asked.append(path)
            if path.startswith("compare/"):
                old, new = path.split("/")[1].split("?")[0].split("...")
                if new in missing:
                    raise subprocess.CalledProcessError(1, "gh", stderr="gh: Not Found (HTTP 404)")
                return {"status": "ahead" if (old, new) == (HEAD, BOTH_PRS) else "diverged"}
            if path.startswith(cloud.WORKFLOW):
                commit = path.split("head_sha=")[1][:40]
                listed = runs.get(commit, [])
                return {"workflow_runs": [{"id": len(listed) - i, "html_url": f"run/{commit[0]}{i}", "display_title": f"{title} (github)",
                                           "job": one} for i, (title, one) in enumerate(listed)]}
            raise AssertionError(path)

        with mock.patch.object(ci_mac, "api", api), mock.patch.object(cloud, "minimum_checks", lambda *_: needed), \
             mock.patch.object(cloud, "job_of", lambda run: run["job"]), \
             mock.patch.object(cloud, "test_lines", lambda _: [l.split(" ", 1)[1] for l in log.splitlines()]), \
             mock.patch.object(cloud, "changed_files", lambda *_: paths.split()), \
             mock.patch.object(delivery_evidence, "linux_python_states", lambda commit: set(linux.get(commit, ()))):
            results = mod.evidence(BASE, HEAD, {"author_association": "OWNER", "body": body}, list(comments))
        self.assertEqual([r.test for r in results], list(mod.TESTS))
        self.details = {r.test: r.detail for r in results}
        return {r.test: r.state for r in results}


class StateTests(RequiredTestsCase):
    def test_nothing_required_is_unneeded_and_asks_nothing(self):
        self.assertEqual(set(self.look(checks()).values()), {mod.UNNEEDED})
        self.assertEqual(self.asked, [])

    def test_full_run_at_github(self):
        full = "Full Swift run"
        for expected, listed in {
            mod.PASSED: [(full, job())],
            mod.FAILED: [(full, job(conclusion="failure"))],
            mod.NOT_RUN: [(full, job("in_progress", None))],
            mod.MISSING: [(full, job(conclusion="cancelled", runner=0))],
        }.items():
            with self.subTest(expected):
                self.assertEqual(self.look(checks(SWIFT), runs={HEAD: listed})[mod.FULL], expected)
        self.assertEqual(self.look(checks(SWIFT), runs={HEAD: [("Research end-to-end", job())]})[mod.FULL], mod.MISSING)

    def test_a_run_cancelled_on_its_mac_is_no_failure(self):
        """Jack's Mac was first, and its pass was not recorded."""
        self.assertEqual(self.look(checks(SWIFT), runs={HEAD: [("Full Swift run", job(conclusion="cancelled"))]})[mod.FULL], mod.MISSING)

    def test_a_filtered_run_in_words_only_is_missing_evidence(self):
        """#987: the map named `swift test --filter`, and nothing said that the full run was missing."""
        words = {"author_association": "OWNER", "body": f"<!-- agent-delivery:acceptance-map head={HEAD} --> swift test --filter X: PASS"}
        self.assertEqual(self.look(checks(SWIFT), [words])[mod.FULL], mod.MISSING)

    def test_written_down_as_not_run(self):
        self.assertEqual(self.look(checks(SWIFT), [note(mod.FULL, result="not-run")])[mod.FULL], mod.NOT_RUN)

    def test_a_pass_after_a_failure_names_the_failure(self):
        state = self.look(checks(SWIFT), [note(mod.FULL)], runs={HEAD: [("Full Swift run", job(conclusion="failure"))]})
        self.assertEqual(state[mod.FULL], mod.PASSED)
        self.assertIn("run/a0", self.details[mod.FULL])

    def test_research_needs_the_count_of_its_checks(self):
        runs = {HEAD: [("Full Swift run and research end-to-end", job())]}
        state = self.look(checks(SWIFT, research=True), runs=runs)
        self.assertEqual((state[mod.FULL], state[mod.RESEARCH]), (mod.PASSED, mod.PASSED))
        state = self.look(checks(SWIFT, research=True), runs=runs, log="x [tests] 63/64 checks passed\n")
        self.assertEqual((state[mod.FULL], state[mod.RESEARCH]), (mod.PASSED, mod.MISSING))

    def test_python_suite_on_linux(self):
        for expected, states in {mod.PASSED: ["success"], mod.FAILED: ["success", "failure"], mod.NOT_RUN: ["queued", "success"]}.items():
            self.assertEqual(self.look(checks(python=True), linux={HEAD: states})[mod.PYTHON], expected)
        self.assertEqual(self.look(checks(python=True))[mod.PYTHON], mod.NOT_RUN)

    def test_the_macs_part_of_python_is_a_test_of_its_own(self):
        phone = "Resources/WebLibraryTemplate/app.js"
        state = self.look(checks(python=True), linux={HEAD: ["success"]}, paths=phone)
        self.assertEqual((state[mod.PYTHON], state[mod.PYTHON_MAC]), (mod.PASSED, mod.UNNEEDED))
        mac_file = "scripts/test_files.py"
        state = self.look(checks(python=True), linux={HEAD: ["success"]}, paths=mac_file)
        self.assertEqual((state[mod.PYTHON], state[mod.PYTHON_MAC]), (mod.PASSED, mod.UNNEEDED))
        with mock.patch.object(mod.run_python_tests, "needed_on_mac", lambda _: ["test_example.py"]):
            state = self.look(checks(python=True), linux={HEAD: ["success"]}, paths=mac_file)
            self.assertEqual((state[mod.PYTHON], state[mod.PYTHON_MAC]), (mod.PASSED, mod.MISSING))
            for test in (mod.PYTHON_MAC, mod.PYTHON):  # the second is the whole suite, run there without a review
                state = self.look(checks(python=True), [note(test)], linux={HEAD: ["success"]}, paths=mac_file)
                self.assertEqual(state[mod.PYTHON_MAC], mod.PASSED)
        self.assertEqual(self.look(checks(python=True), linux={HEAD: ["success"]})[mod.PYTHON_MAC], mod.UNNEEDED)

    def test_targeted_tests_need_a_record_and_check_scripts_do_not(self):
        short = checks(["python3", "-m", "pytest", "x.py"], ["bash", "scripts/test_ui_rules.sh"], ["python3", "scripts/check_docs.py"],
                       ["python3", "scripts/test_machine_guard.py", "--", "swift", "test", "--filter", "A"])
        self.assertEqual(mod.targeted_commands(short), {mod.TARGETED_SWIFT: [short[3]], mod.TARGETED: short[:2]})
        state = self.look(short, [note(mod.TARGETED, env="local-linux")])
        self.assertEqual((state[mod.TARGETED], state[mod.TARGETED_SWIFT]), (mod.PASSED, mod.MISSING))
        state = self.look(short, runs={HEAD: [("Full Swift run", job())]})
        self.assertEqual((state[mod.TARGETED], state[mod.TARGETED_SWIFT]), (mod.MISSING, mod.PASSED))
        self.assertEqual(self.look(checks(["python3", "scripts/check_docs.py"]))[mod.TARGETED], mod.UNNEEDED)


class RecordTests(RequiredTestsCase):
    """The accepted ways that leave no run of this commit at GitHub."""

    def full(self, *comments, **kwargs):
        return self.look(checks(SWIFT), comments, **kwargs)[mod.FULL]

    def test_a_run_on_jacks_mac(self):
        self.assertEqual(self.full(note(mod.FULL)), mod.PASSED)
        self.assertEqual(self.full(note(mod.FULL, result="failed")), mod.FAILED)
        self.assertEqual(self.full(body=note(mod.FULL)["body"]), mod.PASSED)

    def test_one_run_of_several_pull_requests(self):
        self.assertEqual(self.full(note(mod.FULL, BOTH_PRS)), mod.PASSED)
        combined = note(mod.FULL, BOTH_PRS, "github")
        self.assertEqual(self.full(combined, runs={BOTH_PRS: [("Full Swift run", job())]}), mod.PASSED)
        self.assertEqual(self.full(combined, runs={BOTH_PRS: [("Full Swift run", job(conclusion="failure"))]}), mod.FAILED)
        self.assertEqual(self.full(combined), mod.MISSING, "GitHub's result counts, not the claim")

    def test_a_record_of_a_commit_without_this_head_proves_nothing(self):
        self.assertEqual(self.full(note(mod.FULL, OTHER)), mod.MISSING)
        self.assertEqual(self.full(note(mod.FULL, OTHER), missing=[OTHER]), mod.MISSING)

    def test_a_claim_of_a_github_run_that_does_not_exist(self):
        self.assertEqual(self.full(note(mod.FULL, env="github")), mod.MISSING)

    def test_a_record_by_a_stranger_or_from_linux(self):
        self.assertEqual(self.full(note(mod.FULL, who="NONE")), mod.MISSING)
        self.assertEqual(self.full(note(mod.FULL, env="local-linux")), mod.MISSING)

    def test_afm_code_passes_on_github_mac(self):
        afm = {"paths": "Sources/AFM/Reader.swift"}
        green = {HEAD: [("Full Swift run", job())], BOTH_PRS: [("Full Swift run", job())]}
        self.assertEqual(self.full(note(mod.FULL, BOTH_PRS, "github"), runs=green, **afm), mod.PASSED)
        self.assertEqual(self.full(note(mod.FULL, BOTH_PRS), **afm), mod.PASSED)

    def test_the_printed_record_is_the_one_that_is_read(self):
        for system, env in (("Darwin", "local-macos"), ("Linux", "local-linux")):
            with mock.patch.object(delivery_evidence.platform, "system", lambda: system):
                line = delivery_evidence.test_record(mod.FULL, HEAD, True)
            [found] = mod.records({}, [{"author_association": "OWNER", "body": line}])
            self.assertEqual(found, {"test": mod.FULL, "commit": HEAD, "env": env, "result": "passed"})


    def test_a_record_can_hold_nothing_but_its_four_fields(self):
        """It is published: a path, an output line or a machine name must not get into it."""
        for test, commit, env in ((mod.FULL, HEAD, "/Users/x/SpinLab"), (mod.FULL, "a" * 8, None), ("shot.png /tmp/a", HEAD, None),
                                  (mod.FULL, HEAD, "someones-mac.local")):
            with self.assertRaises(ValueError):
                delivery_evidence.test_record(test, commit, True, env)


class ReadingTests(unittest.TestCase):
    def test_a_failed_read_is_neither_a_gap_nor_a_pass(self):
        pull = {"number": 1, "head": {"sha": HEAD}, "merge_commit_sha": OTHER, "merged_at": "x"}
        error = subprocess.CalledProcessError(1, "gh", stderr="HTTP 502")
        with mock.patch.object(mod, "commits_of", return_value=(BASE, HEAD)), mock.patch.object(mod, "evidence", side_effect=error):
            results = mod.of_pull(pull, [])
        self.assertEqual([r.state for r in results], [mod.UNREAD])
        self.assertEqual(mod.gaps(results), results)

    def test_a_recorded_pull_request_without_its_merge_is_unread_and_asks_nobody(self):
        """The offline replay of the checkup: made-up commits must not be fetched."""
        with mock.patch.object(mod.subprocess, "run", side_effect=AssertionError("started a command")):
            for pull in ({}, {"number": 1, "head": {"sha": HEAD}}):
                self.assertEqual([r.state for r in mod.of_pull(pull, [])], [mod.UNREAD])

    def test_the_change_of_a_merged_pull_request_starts_at_main_before_it(self):
        """Against today's main the diff of a merged branch is empty, and nothing would look required."""
        asked = []
        with mock.patch.object(cloud, "git", lambda *a: asked.append(a) or BASE), \
             mock.patch.object(mod.subprocess, "run", return_value=mock.Mock(returncode=0)):
            mod.commits_of({"number": 1, "head": {"sha": HEAD}, "merge_commit_sha": OTHER, "merged_at": "x"})
            mod.commits_of({"number": 2, "head": {"sha": HEAD}, "merge_commit_sha": OTHER, "merged_at": None})
        self.assertEqual(asked, [("merge-base", f"{OTHER}^1", HEAD), ("merge-base", "origin/main", HEAD)])

    def test_section_lists_gaps_and_counts_every_state(self):
        text = mod.section([(1, [mod.Result(mod.FULL, mod.PASSED), mod.Result(mod.RESEARCH, mod.UNNEEDED)]),
                            (2, [mod.Result(mod.FULL, mod.MISSING, "没有记录")]), (3, [mod.Result(mod.FULL, mod.UNREAD)])])
        self.assertIn("2 个 PR 有缺口", text)
        self.assertIn("- [ ] #2：full-swift：证据缺失（没有记录）", text)
        self.assertIn("- [ ] #3", text)
        self.assertNotIn("#1：", text)
        self.assertIn("有效通过 1、无需运行 1、证据缺失 1、未验证 1", text)


class TargetedTests(unittest.TestCase):
    def run_it(self, code, heads=(HEAD, HEAD, HEAD)):
        import test_machine_guard
        out, needed = io.StringIO(), checks(["python3", "-m", "pytest", "x.py"], ["python3", "scripts/check_docs.py"])
        with mock.patch.object(test_machine_guard, "candidate", side_effect=list(heads)), contextlib.redirect_stdout(out), \
             mock.patch.object(cloud, "minimum_checks", lambda *_: needed), mock.patch.object(mod.subprocess, "call", return_value=code) as call:
            status = mod.run_targeted()
        call.assert_called_once_with(needed[0])
        return status, out.getvalue()

    def test_prints_what_really_happened(self):
        self.assertEqual(self.run_it(0)[0], 0)
        self.assertIn(f"test=targeted-checks commit={HEAD}", self.run_it(0)[1])
        status, out = self.run_it(1)
        self.assertEqual(status, 1)
        self.assertIn("result=failed", out)

    def test_a_commit_that_moved_gets_no_record(self):
        with self.assertRaisesRegex(ValueError, "HEAD changed"):
            self.run_it(0, heads=(HEAD, OTHER))


if __name__ == "__main__":
    unittest.main()
