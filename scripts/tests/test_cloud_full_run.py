"""scripts/cloud_full_run.py: a full Swift run on a GitHub Mac, alone or as the second queue of a busy Mac."""
import contextlib
import io
import pathlib
import re
import subprocess
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import ci_mac  # noqa: E402
import cloud_full_run as mod  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[2]
HEAD = "a" * 40
LOG = """\
2026-12-24T01:00:00.0000000Z Test noise
2026-12-24T01:00:01.0000000Z [tests] did not run: real IBW (needs Jack's Mac: his files)
2026-12-24T01:00:02.0000000Z [tests] 4680 tests ran
"""


def job(status="completed", conclusion="success", runner=7):
    return {"id": 1, "name": mod.JOB, "labels": ["macos-latest"], "runner_id": runner, "status": status, "conclusion": conclusion}


class AreaTests(unittest.TestCase):
    def needs(self, *paths):
        with mock.patch.object(mod, "git", lambda *args: "\n".join(paths)):
            return mod.needs_jacks_mac(HEAD)

    def test_only_afm_code_needs_the_real_files(self):
        self.assertFalse(self.needs("Sources/SpinLabApp/Library/Rows.swift", "docs/AFM.md", "Tests/SpinLabAppTests/HeatmapTests.swift"))
        self.assertTrue(self.needs("docs/x.md", "Sources/SpinLabApp/Library/Assets/AFM/IBWReader.swift"))

    def test_every_file_with_a_marked_test_needs_jacks_mac(self):
        files = subprocess.run(["git", "grep", "-l", r"\.onJacksMac(", "--", "Tests"], cwd=ROOT,
                               capture_output=True, text=True, check=True).stdout.split()
        self.assertGreater(len(files), 1)
        for path in files:
            if not path.endswith("JacksMacTrait.swift"):
                self.assertTrue(self.needs(path), path)


class NextStepTests(unittest.TestCase):
    def test_steps(self):
        for expected, given in {
            "wait": [None, job("queued", None, 0), job("in_progress", None)],
            "again": [job("completed", "cancelled", 0)],
            "passed": [job()],
            "failed": [job(conclusion="failure"), job(conclusion="cancelled")],
        }.items():
            for one in given:
                with self.subTest(expected=expected, job=one):
                    self.assertEqual(mod.next_step(one), expected)


class JobLogTests(unittest.TestCase):
    """A job log holds colour codes. gh 2.105 prints those only with a flag that an older gh does not know."""

    def lines(self, gh):
        with mock.patch.object(mod.subprocess, "run", gh):
            return mod.test_lines(job())

    def gh(self, knows_flag, error=""):
        def run(command, **options):
            flag = "--allow-escape-sequences" in command
            if error:
                stderr = error
            elif flag and not knows_flag:
                stderr = "unknown flag: --allow-escape-sequences\n\nUsage:  gh api <endpoint> [flags]"
            elif knows_flag and not flag:
                stderr = "the response contains terminal escape sequences; pass --allow-escape-sequences to output it anyway"
            else:
                stderr = ""
            done = subprocess.CompletedProcess(command, int(bool(stderr)), "" if stderr else "\x1b[36;1mbuild\x1b[0m\n" + LOG, stderr)
            if options.get("check"):
                done.check_returncode()
            return done
        return mock.Mock(side_effect=run)

    def test_new_and_old_gh_both_give_the_log(self):
        for knows_flag in (True, False):
            with self.subTest(knows_flag=knows_flag):
                self.assertIn("[tests] 4680 tests ran", self.lines(self.gh(knows_flag)))

    def test_another_error_is_reported_and_not_tried_again(self):
        gh = self.gh(True, error="gh: Not Found (HTTP 404)")
        with self.assertRaises(subprocess.CalledProcessError):
            self.lines(gh)
        self.assertEqual(gh.call_count, 1)


class FakeGitHub:
    """Answers the API calls; ``jobs`` holds the job of each run in the order the runs start."""

    def __init__(self, jobs, existing=0, branch_head=HEAD, fork=False, suite=mod.SWIFT):
        self.jobs, self.runs, self.sent, self.suite = jobs, existing, [], suite
        self.pull = {"state": "open", "head": {"ref": "claude/x", "sha": branch_head,
                                               "repo": {"full_name": "someone/fork" if fork else ci_mac.REPO}}}

    def __call__(self, path, *args):
        if "-X" in args and args[args.index("-X") + 1] != "GET":
            self.sent.append((path, dict(a.split("=", 1) for a in args if "=" in a)))
            self.runs += path.endswith("/dispatches")
            return None
        if path.startswith(mod.WORKFLOW):
            assert f"head_sha={HEAD}" in path
            return {"workflow_runs": [{"id": 99, "display_title": "Cloud Test", "html_url": "other"}] + [
                {"id": i, "html_url": f"run/{i}",
                 "display_title": f"{self.suite.title} (github)",
                 "status": self.jobs[i - 1]["status"], "conclusion": self.jobs[i - 1]["conclusion"]}
                for i in range(1, self.runs + 1)]}
        if path.endswith("/jobs"):
            return {"jobs": [self.jobs[int(path.split("/")[2]) - 1]]}
        if path.endswith("/pulls"):
            return [self.pull]
        assert path.startswith("git/matching-refs/heads/"), path
        return []

    def did(self, end):
        return [fields for path, fields in self.sent if path.endswith(end)]


class GitHubTestCase(unittest.TestCase):
    @contextlib.contextmanager
    def github(self, github, log=LOG, paths="Sources/App.swift"):
        def git(*args):
            return {"branch": "", "merge-base": "b" * 40}.get(args[0], paths)

        def run(command, **_):
            return subprocess.CompletedProcess(command, 0, log, "")

        self.now, self.out = 1000.0, io.StringIO()

        def sleep(seconds):
            self.now += seconds

        with mock.patch.object(ci_mac, "api", github), mock.patch.object(mod, "git", git), \
             mock.patch.object(mod.time, "sleep", sleep), mock.patch.object(mod.time, "monotonic", lambda: self.now), \
             mock.patch.object(mod.subprocess, "run", run), contextlib.redirect_stdout(self.out):
            yield


class RunTests(GitHubTestCase):
    def run_it(self, github, **kwargs):
        with self.github(github, **kwargs):
            return mod.run(HEAD)

    def test_pass_on_github_names_the_tests_that_did_not_run(self):
        github = FakeGitHub([job()])
        self.assertEqual(self.run_it(github), 0)
        self.assertEqual(github.did("/dispatches"), [{"ref": "claude/x", "inputs[filter]": "ALL"}])
        self.assertIn("did not run: real IBW (needs Jack's Mac: his files)", self.out.getvalue())
        self.assertIn("4680 tests ran", self.out.getvalue())

    def test_started_again_it_uses_the_same_run(self):
        github = FakeGitHub([job()], existing=1)
        self.assertEqual(self.run_it(github), 0)
        self.assertEqual(github.sent, [])

    def test_no_github_mac_asks_again_and_gives_up_without_a_pass(self):
        gone = job("completed", "cancelled", 0)
        github = FakeGitHub([gone, job()])
        self.assertEqual(self.run_it(github), 0)
        self.assertEqual(len(github.did("/dispatches")), 2)
        github = FakeGitHub([gone] * 9)
        self.assertEqual(self.run_it(github), 1)
        self.assertEqual(len(github.did("/dispatches")), mod.MAX_STARTS)
        self.assertIn("NOT VERIFIED", self.out.getvalue())

    def test_afm_code_is_refused_even_after_a_pass_at_github(self):
        github = FakeGitHub([job()], existing=1)
        with self.assertRaisesRegex(ValueError, "NOT VERIFIED until ./scripts/run_full_tests.sh --final"):
            self.run_it(github, paths="Sources/AFM/Reader.swift")
        self.assertEqual(github.sent, [])
        with self.github(github, paths="Sources/AFM/Reader.swift"):
            self.assertFalse(mod.SecondQueue(HEAD).look(start=False))

    def test_failure_fails_and_does_not_start_another(self):
        github = FakeGitHub([job(conclusion="failure")])
        self.assertEqual(self.run_it(github), 1)
        self.assertEqual(len(github.did("/dispatches")), 1)

    def test_a_commit_that_no_branch_ends_at_is_refused(self):
        for github in (FakeGitHub([], branch_head="c" * 40), FakeGitHub([], fork=True)):
            with self.assertRaisesRegex(ValueError, "Push aaaaaaaa"):
                self.run_it(github)
            self.assertEqual(github.sent, [])


class ResearchEndToEndTests(GitHubTestCase):
    PASSED = "2026-12-24T01:00:01.0000000Z [tests] PASS a page\n2026-12-24T01:00:02.0000000Z [tests] 64/64 checks passed; evidence in x\n"

    def run_it(self, github, log=PASSED, **kwargs):
        with self.github(github, log=log, **kwargs):
            return mod.run(HEAD, mod.RESEARCH)

    def fake(self, *jobs, **kwargs):
        return FakeGitHub(list(jobs), suite=mod.RESEARCH, **kwargs)

    def test_a_pass_needs_the_count_of_all_checks(self):
        github = self.fake(job())
        self.assertEqual(self.run_it(github), 0)
        self.assertEqual(github.did("/dispatches"), [{"ref": "claude/x", "inputs[filter]": "RESEARCH_E2E"}])
        self.assertIn("64/64 checks passed", self.out.getvalue())
        for log in ("", self.PASSED.replace("64/64", "63/64"), self.PASSED.replace("64/64", "0/0"), self.PASSED.replace("PASS a", "FAIL a")):
            with self.subTest(log=log):
                self.assertEqual(self.run_it(self.fake(job()), log=log), 1)
                self.assertIn("NOT VERIFIED", self.out.getvalue())

    def test_a_failure_shows_what_failed(self):
        log = self.PASSED.replace("PASS a page", "FAIL a page  [no Chrome]")
        self.assertEqual(self.run_it(self.fake(job(conclusion="failure")), log=log), 1)
        self.assertIn("FAIL a page  [no Chrome]", self.out.getvalue())

    def test_no_github_mac_is_not_a_pass(self):
        self.assertEqual(self.run_it(self.fake(*[job("completed", "cancelled", 0)] * 9)), 1)
        self.assertIn("NOT VERIFIED", self.out.getvalue())

    def test_a_full_swift_run_of_the_commit_does_not_count_and_the_other_way_round(self):
        github = FakeGitHub([job(), job()], existing=1)
        with self.github(github):
            self.assertEqual(mod.full_runs(HEAD, mod.RESEARCH), [])
        with self.github(self.fake(job(), existing=1)):
            self.assertEqual(mod.full_runs(HEAD), [])

    def test_afm_code_does_not_matter_here(self):
        self.assertEqual(self.run_it(self.fake(job()), paths="Sources/AFM/Reader.swift"), 0)


class SecondQueueTests(GitHubTestCase):
    def polls(self, queue, minutes):
        """What the machine guard does while the Mac is busy."""
        end = self.now + 60 * minutes
        while self.now < end:
            if queue.poll():
                return True
            self.now += 5
        return False

    def test_a_github_mac_that_comes_first_does_the_run(self):
        waiting = job("queued", None, 0)
        github = FakeGitHub([waiting])
        with self.github(github):
            queue = mod.SecondQueue(HEAD)
            self.assertFalse(self.polls(queue, 5))
            waiting.update(job("in_progress", None))
            self.assertTrue(self.polls(queue, 1))
            waiting.update(job())
            self.assertEqual(queue.result(), 0)
        self.assertEqual([len(github.did(e)) for e in ("/dispatches", "/cancel")], [1, 0])

    def test_this_mac_first_cancels_the_run_at_github(self):
        github = FakeGitHub([job("queued", None, 0)])
        with self.github(github):
            queue = mod.SecondQueue(HEAD)
            self.assertFalse(self.polls(queue, 2))
            queue.give_up()
            queue.give_up()
        self.assertEqual([len(github.did(e)) for e in ("/dispatches", "/cancel")], [1, 1])

    def test_a_mac_that_is_free_at_once_never_asks_for_another(self):
        github = FakeGitHub([])
        with self.github(github):
            queue = mod.SecondQueue(HEAD)
            self.assertFalse(queue.look(start=False))
            queue.give_up()
        self.assertEqual(github.sent, [])

    def test_a_run_that_an_earlier_command_started_is_taken_over(self):
        for earlier in (job("in_progress", None), job()):
            github = FakeGitHub([earlier], existing=1)
            with self.github(github):
                self.assertTrue(mod.SecondQueue(HEAD).look(start=False))
            self.assertEqual(github.sent, [])

    def test_a_failed_run_is_not_taken_over(self):
        with self.github(FakeGitHub([job(conclusion="failure")], existing=1)):
            self.assertFalse(mod.SecondQueue(HEAD).look(start=False))

    def test_a_run_that_github_gave_up_is_started_again_a_few_times(self):
        github = FakeGitHub([job("completed", "cancelled", 0)] * 9)
        with self.github(github):
            self.assertFalse(self.polls(mod.SecondQueue(HEAD), 90))
        self.assertEqual(len(github.did("/dispatches")), mod.MAX_STARTS)

    def test_afm_code_and_unpushed_commits_wait_for_this_mac_only(self):
        for github, paths in ((FakeGitHub([]), "Sources/AFM/Reader.swift"), (FakeGitHub([], branch_head="c" * 40), "a.swift")):
            with self.github(github, paths=paths):
                self.assertFalse(self.polls(mod.SecondQueue(HEAD), 10))
            self.assertEqual(github.sent, [])

    def test_a_github_problem_never_ends_the_wait(self):
        def broken(*_):
            raise subprocess.CalledProcessError(1, "gh")

        with self.github(broken):
            queue = mod.SecondQueue(HEAD)
            self.assertFalse(self.polls(queue, 10))
            queue.give_up()
        self.assertEqual(self.out.getvalue().count("no second queue"), 1)


class WorkflowTests(unittest.TestCase):
    def test_the_workflow_keeps_what_the_script_relies_on(self):
        text = (ROOT / ".github/workflows/cloud-test.yml").read_text()
        self.assertRegex(text, rf"run-name: .*inputs\.filter == 'ALL' && '{mod.SWIFT.title} ")
        self.assertRegex(text, rf"run-name: .*inputs\.filter == '{mod.RESEARCH.filter}' && '{mod.RESEARCH.title} ")
        self.assertIn(f'"$INPUT_FILTER" == "{mod.RESEARCH.filter}"', text)
        self.assertIn("-research-e2e' || ''", text.split("\nconcurrency:", 1)[1].split("cancel-in-progress", 1)[0])
        # Synthetic data only: the job gets no secret, and the test may not leave out the app.
        self.assertNotIn("secrets.", text)
        self.assertNotIn("--no-app", text)
        self.assertIn("SPINLAB_ON_GITHUB_MAC=1", text)
        self.assertIn(f"\n    name: {mod.JOB}\n", text)
        trait = (ROOT / "Tests/SpinLabAppTests/Support/JacksMacTrait.swift").read_text()
        self.assertTrue(re.search(r'\["SPINLAB_ON_GITHUB_MAC"\] == "1", "needs Jack\'s Mac: ', trait))


if __name__ == "__main__":
    unittest.main()
