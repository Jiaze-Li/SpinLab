"""scripts/cloud_full_run.py: a full Swift run on a GitHub Mac, alone or as the second queue of a busy Mac."""
import contextlib
import io
import pathlib
import re
import runpy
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


def job(status="completed", conclusion="success", runner=7, name=mod.JOB):
    return {"id": 1, "name": name, "labels": ["macos-latest"], "runner_id": runner, "status": status, "conclusion": conclusion,
            "run_attempt": 1}


QUEUED = job("queued", None, 0)
NO_MAC = job("completed", "cancelled", 0)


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
            "unneeded": [job("completed", "skipped", 0)],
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


CHECK_RUN = 500


class FakeGitHub:
    """Answers the API calls. ``jobs`` holds one job per run, in the order the runs start; a list is one run whose
    job gets the next entry each time it is asked for again. A cancelled job without a Mac ends as GitHub ends it."""

    def __init__(self, jobs, existing=0, branch_head=HEAD, fork=False, suite=mod.SWIFT, check=None):
        self.tries = [list(j) if isinstance(j, list) else [j] for j in jobs]
        self.titles, self.sent, self.check, self.check_result = [suite.title] * existing, [], check, None
        self.attempt = dict.fromkeys(range(1, len(jobs) + 2), 1)
        self.pull = {"state": "open", "head": {"ref": "claude/x", "sha": branch_head,
                                               "repo": {"full_name": "someone/fork" if fork else ci_mac.REPO}}}

    def __call__(self, path, *args):
        if "-X" in args and args[args.index("-X") + 1] != "GET":
            self.sent.append((path, dict(a.split("=", 1) for a in args if "=" in a)))
            if path.endswith("/dispatches"):
                started = next(a.split("=", 1)[1] for a in args if a.startswith("inputs[filter]="))
                self.titles.append(next(s.title for s in (mod.SWIFT, mod.RESEARCH, mod.BOTH) if s.filter == started))
            if path.endswith("/cancel") and self.job(int(path.split("/")[2]))["status"] == "queued":
                tries, attempt = self.tries_of(int(path.split("/")[2]))
                tries[attempt - 1] = {**tries[attempt - 1], "status": "completed", "conclusion": "cancelled"}
            if path.endswith("/rerun-failed-jobs"):
                self.attempt[int(path.split("/")[2])] += 1
            return None
        if path.startswith(mod.CHECK_WORKFLOW):
            assert f"head_sha={HEAD}" in path
            return {"workflow_runs": [{"id": CHECK_RUN, "html_url": "check"}] if self.check else []}
        if path.startswith(mod.WORKFLOW):
            assert f"head_sha={HEAD}" in path
            return {"workflow_runs": [{"id": 99, "display_title": "Cloud Test", "html_url": "other"}] + [
                {"id": i, "html_url": f"run/{i}",
                 "display_title": f"{title} (github)",
                 "status": self.job(i)["status"], "conclusion": self.job(i)["conclusion"]}
                for i, title in enumerate(self.titles, 1)]}
        if path.endswith("/jobs"):
            return {"jobs": [self.job(int(path.split("/")[2]))]}
        if path.startswith("actions/runs/"):
            job = self.job(int(path.split("/")[2]))
            return {"status": job["status"], "conclusion": self.check_result or job["conclusion"].replace("skipped", "success")}
        if path.endswith("/pulls"):
            return [self.pull]
        assert path.startswith("git/matching-refs/heads/"), path
        return []

    def tries_of(self, run):
        return (self.check, self.attempt.setdefault(run, 1)) if run == CHECK_RUN else (self.tries[run - 1], self.attempt[run])

    def job(self, run):
        tries, attempt = self.tries_of(run)
        return {**tries[min(attempt, len(tries)) - 1], "run_attempt": attempt}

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

    def test_without_a_mac_it_asks_again_after_a_minute(self):
        """GitHub itself looks again only after 5 minutes and gives up after 15 (#1027)."""
        github = FakeGitHub([[QUEUED, QUEUED, job()]])
        self.assertEqual(self.run_it(github), 0)
        self.assertEqual([len(github.did(e)) for e in ("/dispatches", "/cancel", "/rerun-failed-jobs")], [1, 2, 2])
        self.assertLess(self.now - 1000, 2 * 60 + 90)

    def test_a_job_that_has_a_mac_is_never_cancelled(self):
        github = FakeGitHub([])
        github.job = lambda run: {**(job() if self.now > 1000 + 3600 else job("in_progress", None)), "run_attempt": 1}
        self.assertEqual(self.run_it(github), 0)
        self.assertEqual(github.did("/cancel"), [])

    def test_no_mac_at_all_ends_without_a_pass(self):
        for never in (NO_MAC, [QUEUED] * mod.MAX_ASKS):
            github = FakeGitHub([never])
            self.assertEqual(self.run_it(github), 1)
            self.assertEqual(len(github.did("/dispatches")), 1)
            self.assertEqual(len(github.did("/rerun-failed-jobs")), mod.MAX_ASKS - 1)
            self.assertIn("NOT VERIFIED", self.out.getvalue())

    def test_a_commit_that_is_no_longer_the_branch_asks_for_nothing(self):
        """A rerun of the old commit would cancel the run of the new one: they share a concurrency group."""
        github = FakeGitHub([QUEUED], existing=1, branch_head="c" * 40)
        with self.assertRaisesRegex(ValueError, "Push aaaaaaaa"):
            self.run_it(github)
        self.assertEqual(github.sent, [])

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
        self.assertEqual(self.run_it(self.fake(NO_MAC)), 1)
        self.assertIn("NOT VERIFIED", self.out.getvalue())

    def test_a_full_swift_run_of_the_commit_does_not_count_and_the_other_way_round(self):
        github = FakeGitHub([job(), job()], existing=1)
        with self.github(github):
            self.assertEqual(mod.full_runs(HEAD, mod.RESEARCH), [])
        with self.github(self.fake(job(), existing=1)):
            self.assertEqual(mod.full_runs(HEAD), [])

    def test_afm_code_does_not_matter_here(self):
        self.assertEqual(self.run_it(self.fake(job()), paths="Sources/AFM/Reader.swift"), 0)


class AcceptanceTests(GitHubTestCase):
    """`acceptance`: what a commit needs from GitHub's Macs, asked for together."""

    def run_it(self, github, needed=(mod.SWIFT, mod.RESEARCH), log=LOG + ResearchEndToEndTests.PASSED, **kwargs):
        with self.github(github, log=log, **kwargs):
            return mod.acceptance(HEAD, needed)

    def check(self, *args):
        return job(*args, name=mod.CHECK_JOB)

    def test_both_suites_share_one_mac_beside_the_required_check(self):
        github = FakeGitHub([[QUEUED, job()]], check=[self.check("queued", None, 0), self.check()])
        self.assertEqual(self.run_it(github), 0)
        self.assertEqual([d["inputs[filter]"] for d in github.did("/dispatches")], ["ALL+RESEARCH_E2E"])
        self.assertEqual(len(github.did("/rerun-failed-jobs")), 2)
        self.assertLess(self.now - 1000, 150)
        self.assertIn("64/64 checks passed", self.out.getvalue())

    def test_one_run_of_both_needs_the_count_of_the_research_checks(self):
        self.assertEqual(self.run_it(FakeGitHub([job()], check=[self.check()]), log=LOG), 1)
        self.assertIn("NOT VERIFIED", self.out.getvalue())

    def test_a_run_of_both_is_taken_over_by_every_command(self):
        """Starting the full run alone would cancel it: they share a concurrency group."""
        for go in (lambda: mod.acceptance(HEAD, [mod.SWIFT, mod.RESEARCH]), lambda: mod.run(HEAD), lambda: mod.run(HEAD, mod.RESEARCH)):
            github = FakeGitHub([job()], existing=1, suite=mod.BOTH, check=[self.check()])
            with self.github(github, log=LOG + ResearchEndToEndTests.PASSED):
                self.assertEqual(go(), 0)
            self.assertEqual(github.sent, [])

    def test_a_suite_that_ran_alone_is_not_repeated(self):
        github = FakeGitHub([job(), job()], existing=1, check=[self.check()])
        self.assertEqual(self.run_it(github), 0)
        self.assertEqual([d["inputs[filter]"] for d in github.did("/dispatches")], ["RESEARCH_E2E"])

    def test_one_failure_fails_and_the_others_still_report(self):
        for result, check in ((job(conclusion="failure"), self.check()), (job(), self.check("completed", "failure"))):
            github = FakeGitHub([result], check=[check])
            self.assertEqual(self.run_it(github), 1)
            self.assertIn("failed: ", self.out.getvalue())
            self.assertIn(" passed: ", self.out.getvalue())

    def test_only_what_the_change_needs_is_started(self):
        github = FakeGitHub([], check=[self.check("completed", "skipped", 0)])
        self.assertEqual(self.run_it(github, needed=()), 0)
        self.assertEqual(github.sent, [])

    def test_a_mac_job_skipped_because_the_decision_failed_is_not_a_pass(self):
        for result in (self.check("completed", "skipped", 0), self.check()):
            github = FakeGitHub([], check=[result])
            github.check_result = "failure"
            self.assertEqual(self.run_it(github, needed=()), 1)

    def test_a_skipped_suite_is_not_a_pass(self):
        github = FakeGitHub([job("completed", "skipped", 0)], check=[self.check()])
        self.assertEqual(self.run_it(github, needed=[mod.SWIFT]), 1)
        self.assertIn("NOT VERIFIED", self.out.getvalue())

    def test_a_missing_required_check_is_not_a_pass(self):
        self.assertEqual(self.run_it(FakeGitHub([]), needed=()), 1)
        self.assertIn("NOT VERIFIED", self.out.getvalue())

    def test_afm_code_still_needs_the_real_files(self):
        """The rest runs, but nothing at GitHub stands in for the full run on Jack's Mac."""
        github = FakeGitHub([job()], suite=mod.RESEARCH, check=[self.check()])
        self.assertEqual(self.run_it(github, paths="Sources/AFM/Reader.swift"), 1)
        self.assertEqual([d["inputs[filter]"] for d in github.did("/dispatches")], ["RESEARCH_E2E"])
        self.assertIn("NOT VERIFIED until ./scripts/run_full_tests.sh --final", self.out.getvalue())

    def test_the_minimum_check_list_says_what_is_needed(self):
        def needed(paths):
            swift = [["./scripts/run_full_tests.sh", "--final"]] if "swift" in paths else [["python3", "x.py"]]
            return mod.needed_suites(swift + [{"id": "python-suite", "argv": [], "required": True},
                                              {"id": "research-e2e", "argv": [], "required": "research" in paths}])
        self.assertEqual(needed(["swift", "research"]), [mod.SWIFT, mod.RESEARCH])
        self.assertEqual(needed(["research"]), [mod.RESEARCH])
        self.assertEqual(needed([]), [])


class EvidenceTests(unittest.TestCase):
    """The command reuses a pass that exists and ends with the evidence of every required test."""

    def accept(self, before, after, status=0):
        import required_tests as tests

        def results(state):
            return [tests.Result(t, {**dict.fromkeys(tests.TESTS, tests.UNNEEDED), **state}[t]) for t in tests.TESTS]

        self.out = io.StringIO()
        with mock.patch.object(tests, "of_head", side_effect=[results(before), results(after)]), \
             mock.patch.object(mod, "minimum_checks", lambda _: [["./scripts/run_full_tests.sh", "--final"],
                                                                {"id": "research-e2e", "argv": [], "required": True}]), \
             mock.patch.object(mod, "acceptance", return_value=status) as started, contextlib.redirect_stdout(self.out):
            code = mod.accept(HEAD)
        return code, started.call_args.args[1]

    def test_a_pass_that_exists_asks_for_no_mac(self):
        import required_tests as tests
        passed = {tests.FULL: tests.PASSED, tests.RESEARCH: tests.PASSED}
        self.assertEqual(self.accept(passed, passed), (0, []))
        self.assertEqual(self.accept({**passed, tests.FULL: tests.MISSING}, passed), (0, [mod.SWIFT]))

    def test_the_command_uses_the_module_that_required_tests_imports(self):
        """Run as a program, the file would otherwise exist twice, and its suites would equal none of the others."""
        with mock.patch.object(mod, "main", return_value=7) as main, mock.patch.object(sys, "argv", ["x", "acceptance"]), \
             self.assertRaises(SystemExit) as end:
            runpy.run_path(str(ROOT / "scripts/cloud_full_run.py"), run_name="__main__")
        main.assert_called_once_with(["acceptance"])
        self.assertEqual(end.exception.code, 7)

    def test_any_required_test_without_a_pass_fails(self):
        import required_tests as tests
        passed = {tests.FULL: tests.PASSED, tests.RESEARCH: tests.PASSED}
        for state in (tests.MISSING, tests.NOT_RUN, tests.FAILED, tests.UNREAD):
            for test in (tests.PYTHON, tests.PYTHON_MAC, tests.TARGETED):
                self.assertEqual(self.accept(passed, {**passed, test: state})[0], 1)
                self.assertIn("NOT VERIFIED", self.out.getvalue())

    def test_a_failed_required_check_still_fails(self):
        self.assertEqual(self.accept({}, {}, status=1)[0], 1)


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
        github = FakeGitHub([QUEUED])
        with self.github(github):
            queue = mod.SecondQueue(HEAD)
            self.assertFalse(self.polls(queue, 1))
            github.tries[0][0] = job("in_progress", None)
            self.assertTrue(self.polls(queue, 1))
            github.tries[0][0] = job()
            self.assertEqual(queue.result(), 0)
        self.assertEqual([len(github.did(e)) for e in ("/dispatches", "/cancel")], [1, 0])

    def test_this_mac_first_cancels_the_run_at_github(self):
        github = FakeGitHub([job("queued", None, 0)])
        with self.github(github):
            queue = mod.SecondQueue(HEAD)
            self.assertFalse(self.polls(queue, 1))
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

    def test_a_busy_mac_also_asks_again_after_a_minute(self):
        github = FakeGitHub([[QUEUED, QUEUED, job("in_progress", None)]])
        with self.github(github):
            self.assertTrue(self.polls(mod.SecondQueue(HEAD), 5))
        self.assertEqual([len(github.did(e)) for e in ("/dispatches", "/rerun-failed-jobs")], [1, 2])

    def test_it_stops_asking_at_the_limit(self):
        github = FakeGitHub([NO_MAC])
        with self.github(github):
            self.assertFalse(self.polls(mod.SecondQueue(HEAD), 90))
        self.assertEqual([len(github.did(e)) for e in ("/dispatches", "/rerun-failed-jobs")], [1, mod.MAX_ASKS - 1])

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
        guard = (ROOT / ".github/workflows" / mod.CHECK_WORKFLOW.split("/")[2]).read_text()
        self.assertIn(f"\n    name: {mod.CHECK_JOB}\n", guard)
        self.assertRegex(text, rf"run-name: .*inputs\.filter == 'ALL' && '{mod.SWIFT.title} ")
        self.assertRegex(text, rf"run-name: .*inputs\.filter == '{mod.RESEARCH.filter}' && '{mod.RESEARCH.title} ")
        self.assertIn(f"inputs.filter == '{mod.BOTH.filter}' && '{mod.BOTH.title} (github)'", text)
        for suite in (mod.RESEARCH, mod.BOTH):
            self.assertIn(f'"$INPUT_FILTER" == "{suite.filter}"', text)
        self.assertIn("-research-e2e' || ''", text.split("\nconcurrency:", 1)[1].split("cancel-in-progress", 1)[0])
        self.assertIn('if [[ -z "$INPUT_FILTER" && "$filter" == *RESEARCH_E2E* ]]; then', text)  # a pushed file cannot pick it
        # Synthetic data only: the job gets no secret, and the test may not leave out the app.
        self.assertNotIn("secrets.", text)
        self.assertNotIn("--no-app", text)
        self.assertIn("SPINLAB_ON_GITHUB_MAC=1", text)
        self.assertIn(f"\n    name: {mod.JOB}\n", text)
        trait = (ROOT / "Tests/SpinLabAppTests/Support/JacksMacTrait.swift").read_text()
        self.assertTrue(re.search(r'\["SPINLAB_ON_GITHUB_MAC"\] == "1", "needs Jack\'s Mac: ', trait))


if __name__ == "__main__":
    unittest.main()
