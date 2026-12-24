"""scripts/cloud_full_run.py: a full Swift run on a GitHub Mac, alone or as the second queue of a busy Mac."""
import contextlib
import datetime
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
NOW = datetime.datetime.now(datetime.timezone.utc)
HEAD = "a" * 40
LOG = """\
2026-12-24T01:00:00.0000000Z Test noise
2026-12-24T01:00:01.0000000Z [tests] did not run: real IBW (needs Jack's Mac: his files)
2026-12-24T01:00:02.0000000Z [tests] 4680 tests ran
"""


def job(status="completed", conclusion="success", runner=7, label="macos-latest", waited=0):
    return {"id": 1, "labels": [label], "runner_id": runner, "status": status, "conclusion": conclusion,
            "created_at": (NOW - datetime.timedelta(seconds=waited)).isoformat()}


class AreaTests(unittest.TestCase):
    def needs(self, *paths):
        with mock.patch.object(mod, "git", lambda *args: "\n".join(paths)):
            return mod.needs_jacks_mac(HEAD)

    def test_only_afm_code_needs_the_real_files(self):
        self.assertFalse(self.needs("Sources/SpinLabApp/Library/Rows.swift", "docs/AFM.md", "Tests/SpinLabAppTests/HeatmapTests.swift"))
        self.assertTrue(self.needs("docs/x.md", "Sources/SpinLabApp/Library/Assets/AFM/IBWReader.swift"))

    def test_every_file_with_a_marked_test_goes_to_jacks_mac(self):
        files = subprocess.run(["git", "grep", "-l", r"\.onJacksMac(", "--", "Tests"], cwd=ROOT,
                               capture_output=True, text=True, check=True).stdout.split()
        self.assertGreater(len(files), 1)
        for path in files:
            if not path.endswith("JacksMacTrait.swift"):
                self.assertTrue(self.needs(path), path)


class NextStepTests(unittest.TestCase):
    def test_steps(self):
        for expected, given in {
            "wait": [None, job("queued", None, 0), job("in_progress", None), job("queued", None, 0, "spinlab-mac", 9999)],
            "move": [job("queued", None, 0, waited=ci_mac.WAIT), job("completed", "cancelled", 0)],
            "passed": [job(), job(label="spinlab-mac")],
            "failed": [job(conclusion="failure"), job(conclusion="cancelled")],
        }.items():
            for one in given:
                with self.subTest(expected=expected, job=one):
                    self.assertEqual(mod.next_step(one, NOW), expected)


class FakeGitHub:
    """Answers the API calls; ``jobs`` holds the job of each run in the order the runs start."""

    def __init__(self, jobs, existing=0, branch_head=HEAD, fork=False):
        self.jobs, self.runs, self.sent = jobs, existing, []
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
                 "display_title": f"{mod.TITLE} ({'github' if 'macos-latest' in self.jobs[i - 1]['labels'] else 'mac'})",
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
            return subprocess.CompletedProcess(command, 0, log)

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
        self.assertEqual(github.did("/dispatches"), [{"ref": "claude/x", "inputs[filter]": "ALL", "inputs[runner]": "github"}])
        self.assertIn("did not run: real IBW (needs Jack's Mac: his files)", self.out.getvalue())
        self.assertIn("4680 tests ran", self.out.getvalue())

    def test_started_again_it_uses_the_same_run(self):
        github = FakeGitHub([job()], existing=1)
        self.assertEqual(self.run_it(github), 0)
        self.assertEqual(github.sent, [])

    def test_no_github_mac_moves_to_jacks_mac(self):
        github = FakeGitHub([job("queued", None, 0, waited=ci_mac.WAIT), job(label="spinlab-mac")])
        self.assertEqual(self.run_it(github, log=""), 0)
        self.assertEqual([f["inputs[runner]"] for f in github.did("/dispatches")], ["github", "mac"])
        self.assertEqual(len(github.did("runs/1/cancel")), 1)

    def test_a_change_to_afm_code_goes_to_jacks_mac(self):
        github = FakeGitHub([job(label="spinlab-mac")])
        self.assertEqual(self.run_it(github, paths="Sources/AFM/Reader.swift"), 0)
        self.assertEqual([f["inputs[runner]"] for f in github.did("/dispatches")], ["mac"])

    def test_a_pass_at_github_does_not_count_for_afm_code(self):
        github = FakeGitHub([job(), job(label="spinlab-mac")], existing=1)
        self.assertEqual(self.run_it(github, paths="Sources/AFM/Reader.swift"), 0)
        self.assertEqual([f["inputs[runner]"] for f in github.did("/dispatches")], ["mac"])
        with self.github(FakeGitHub([job()], existing=1), paths="Sources/AFM/Reader.swift"):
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

    def test_a_failed_run_or_one_on_jacks_mac_is_not_taken_over(self):
        for earlier in (job(conclusion="failure"), job("in_progress", None, label="spinlab-mac")):
            with self.github(FakeGitHub([earlier], existing=1)):
                self.assertFalse(mod.SecondQueue(HEAD).look(start=False))

    def test_a_run_that_github_gave_up_is_started_again_a_few_times(self):
        github = FakeGitHub([job("completed", "cancelled", 0)] * 9)
        with self.github(github):
            self.assertFalse(self.polls(mod.SecondQueue(HEAD), 90))
        self.assertEqual(len(github.did("/dispatches")), mod.SecondQueue.MAX_STARTS)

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
        self.assertRegex(text, rf"run-name: .*inputs\.filter == 'ALL' && format\('{mod.TITLE} ")
        self.assertRegex(text, r"options: \[github, mac\]")
        self.assertIn("SPINLAB_ON_GITHUB_MAC=1", text)
        trait = (ROOT / "Tests/SpinLabAppTests/Support/JacksMacTrait.swift").read_text()
        self.assertTrue(re.search(r'\["SPINLAB_ON_GITHUB_MAC"\] == "1", "needs Jack\'s Mac: ', trait))


if __name__ == "__main__":
    unittest.main()
