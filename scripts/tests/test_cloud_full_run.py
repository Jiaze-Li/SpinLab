"""scripts/cloud_full_run.py: a full Swift run on a GitHub Mac, Jack's Mac as backup, no test lost."""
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


class ChooseTests(unittest.TestCase):
    def test_github_unless_only_jacks_mac_can_test_it(self):
        self.assertEqual(mod.choose(["Sources/SpinLabApp/Library/Rows.swift", "docs/AFM.md"], 0)[0], "github")
        for path in ("Sources/SpinLabCore/AFM/IBWReader.swift", "Tests/SpinLabAppTests/Workbench/HeatmapTests.swift"):
            self.assertEqual(mod.choose([path], 0)[0], "mac")

    def test_waiting_changes_do_not_pile_up(self):
        self.assertEqual(mod.choose([], mod.MAX_WAITING - 1)[0], "github")
        self.assertEqual(mod.choose([], mod.MAX_WAITING)[0], "mac")

    def test_every_file_with_a_marked_test_goes_to_jacks_mac(self):
        files = subprocess.run(["git", "grep", "-l", r"\.onJacksMac(", "--", "Tests"], cwd=ROOT,
                               capture_output=True, text=True, check=True).stdout.split()
        self.assertGreater(len(files), 1)
        for path in files:
            if not path.endswith("JacksMacTrait.swift"):
                self.assertEqual(mod.choose([path], 0)[0], "mac", path)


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

    def __init__(self, jobs, existing=0, labelled=(), pulls=None, compared="diverged"):
        self.compared = compared
        self.jobs, self.runs, self.labelled, self.pulls = jobs, existing, list(labelled), pulls or {}
        self.sent, self.comments = [], []

    def __call__(self, path, *args):
        method = args[args.index("-X") + 1] if "-X" in args else "GET"
        fields = dict(a.split("=", 1) for a in args if "=" in a)
        if method != "GET":
            self.sent.append((method, path, fields))
        if path.endswith("/dispatches"):
            self.runs += 1
        elif path.endswith("/comments") and method == "POST":
            self.comments.append({"body": fields["body"]})
        elif path.startswith(mod.WORKFLOW):
            assert f"head_sha={HEAD}" in path
            return {"workflow_runs": [{"id": i, "display_title": title, "html_url": f"run/{i}"}
                                      for i in range(1, self.runs + 1) for title in (mod.TITLE + " (github)",)]
                    + [{"id": 99, "display_title": "Cloud Test", "html_url": "other"}]}
        elif path.endswith("/jobs"):
            return {"jobs": [self.jobs[int(path.split("/")[2]) - 1]]}
        elif path.startswith("issues?"):
            return self.labelled
        elif path.endswith("/pulls"):
            return [{"number": 5, "state": "open", "head": {"ref": "claude/x"}}]
        elif path.startswith("compare/"):
            assert path.startswith(f"compare/{'d' * 40}...{HEAD}")
            return {"status": self.compared}
        elif path.startswith("pulls/"):
            return self.pulls[int(path.split("/")[1])]
        elif path.endswith("comments?per_page=100"):
            return self.comments
        return None

    def did(self, method, end):
        return [fields for m, path, fields in self.sent if m == method and path.endswith(end)]


class RunTests(unittest.TestCase):
    def run_it(self, github, log=LOG, paths="Sources/App.swift"):
        def git(*args):
            return {"branch": "claude/x", "merge-base": "b" * 40}.get(args[0], paths)

        def run(command, **_):
            return subprocess.CompletedProcess(command, 0, log)

        out = io.StringIO()
        with mock.patch.object(ci_mac, "api", github), mock.patch.object(mod, "git", git), \
             mock.patch.object(mod.time, "sleep"), mock.patch.object(mod.subprocess, "run", run), \
             contextlib.redirect_stdout(out):
            status = mod.run(HEAD)
        return status, out.getvalue()

    def test_pass_on_github_names_the_tests_that_wait(self):
        github = FakeGitHub([job()])
        status, out = self.run_it(github)
        self.assertEqual(status, 0)
        self.assertEqual([f["inputs[runner]"] for f in github.did("POST", "/dispatches")], ["github"])
        self.assertEqual(github.did("POST", "issues/5/labels"), [{"labels[]": mod.LABEL}])
        self.assertIn("- real IBW (needs Jack's Mac: his files)", github.comments[0]["body"])
        self.assertIn("4680 tests ran", out)

    def test_started_again_it_uses_the_same_run_and_comments_once(self):
        github = FakeGitHub([job()], existing=1)
        self.run_it(github)
        self.assertEqual(self.run_it(github)[0], 0)
        self.assertEqual((github.did("POST", "/dispatches"), len(github.comments)), ([], 1))

    def test_no_github_mac_moves_to_jacks_mac(self):
        github = FakeGitHub([job("queued", None, 0, waited=ci_mac.WAIT), job(label="spinlab-mac")])
        self.assertEqual(self.run_it(github, log="")[0], 0)
        self.assertEqual([f["inputs[runner]"] for f in github.did("POST", "/dispatches")], ["github", "mac"])
        self.assertEqual(len(github.did("POST", "runs/1/cancel")), 1)
        self.assertEqual(github.comments, [])

    def test_failure_fails_and_does_not_start_another(self):
        github = FakeGitHub([job(conclusion="failure")])
        self.assertEqual(self.run_it(github)[0], 1)
        self.assertEqual((len(github.did("POST", "/dispatches")), github.comments), (1, []))

    def test_run_on_jacks_mac_settles_the_merged_changes_it_contains(self):
        merged = {"head": {"sha": "c" * 40}, "merged_at": "2026-12-24", "merge_commit_sha": "d" * 40}
        for log, compared, settled in (("", "ahead", 1), ("", "identical", 1), ("", "diverged", 0), ("", "behind", 0),
                                       (LOG, "ahead", 1)):
            github = FakeGitHub([job(label="spinlab-mac")], labelled=[{"number": 3}], pulls={3: merged}, compared=compared)
            self.run_it(github, log, paths="Sources/AFM.swift")
            self.assertEqual(len(github.did("DELETE", f"issues/3/labels/{mod.LABEL}")), settled, (log, compared))
            self.assertEqual(len(github.comments), settled)
        # A test that his Mac skipped too does not keep the label for good, but it is named.
        self.assertIn("did not run on his Mac either", github.comments[0]["body"])
        self.assertIn("- real IBW (", github.comments[0]["body"])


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
