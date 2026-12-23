"""scripts/ci_mac.py: GitHub's Macs first, Jack's Mac as backup."""
import datetime
import pathlib
import sys
import types
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import ci_mac  # noqa: E402

NOW = datetime.datetime(2026, 12, 23, 1, 0, tzinfo=datetime.timezone.utc)
OURS = "Jiaze-Li/SpinLab"


def job(waited=0, runner=0, status="queued", label="macos-latest"):
    created = NOW - datetime.timedelta(seconds=waited)
    return {"labels": [label], "runner_id": runner, "status": status, "created_at": created.strftime("%Y-%m-%dT%H:%M:%SZ")}


class ChooseTests(unittest.TestCase):
    def test_first_attempt_runs_on_github(self):
        self.assertEqual(ci_mac.choose("pull_request", OURS, []), ci_mac.GITHUB)

    def test_own_mac_only_after_github_had_none(self):
        self.assertEqual(ci_mac.choose("pull_request", OURS, [job(runner=7), job(status="completed")]), ci_mac.OWN)
        self.assertEqual(ci_mac.choose("pull_request", OURS, [job(runner=7, status="completed")]), ci_mac.GITHUB)

    def test_rerun_after_own_mac_goes_back_to_github(self):
        self.assertEqual(ci_mac.choose("pull_request", OURS, [job(label="spinlab-mac")]), ci_mac.GITHUB)

    def test_forks_and_other_events_never_reach_own_mac(self):
        for event, repo in (("pull_request", "someone/SpinLab"), ("pull_request", ""), ("push", OURS),
                            ("schedule", OURS), ("workflow_dispatch", OURS), ("pull_request_target", OURS)):
            with self.subTest(event=event, repo=repo):
                self.assertEqual(ci_mac.choose(event, repo, [job()]), ci_mac.GITHUB)


class NextStepTests(unittest.TestCase):
    def step(self, *jobs, status="in_progress"):
        return ci_mac.next_step({"status": status}, jobs, NOW)

    def test_moves_only_when_a_job_waited_long_enough(self):
        self.assertEqual(ci_mac.WAIT, 8 * 60)
        self.assertEqual(self.step(job(ci_mac.WAIT - 1)), "wait")
        self.assertEqual(self.step(job(ci_mac.WAIT)), "move")
        self.assertEqual(self.step(job(ci_mac.WAIT, runner=7, status="in_progress"), job(ci_mac.WAIT)), "move")

    def test_waits_until_the_mac_jobs_exist(self):
        self.assertEqual(self.step(job(500, runner=3, status="in_progress", label="ubuntu-latest")), "wait")

    def test_done_when_every_mac_job_has_a_machine_or_the_run_is_over(self):
        self.assertEqual(self.step(job(500, runner=7, status="in_progress")), "done")
        self.assertEqual(self.step(job(500), status="completed"), "done")


class ApiTests(unittest.TestCase):
    def call(self, *answers):
        results = [types.SimpleNamespace(returncode=code, stdout=out, stderr=err,
                                         check_returncode=mock.Mock(side_effect=RuntimeError(err)))
                   for code, out, err in answers]
        with mock.patch.object(ci_mac.subprocess, "run", side_effect=results) as run, mock.patch.object(ci_mac.time, "sleep"):
            try:
                return ci_mac.api("x"), run.call_count
            except RuntimeError as error:
                return str(error), run.call_count

    def test_server_errors_are_retried_and_others_are_not(self):
        busy = (1, "", "gh: No server is currently available (HTTP 503)")
        self.assertEqual(self.call(busy, busy, (0, '{"a": 1}', "")), ({"a": 1}, 3))
        self.assertEqual(self.call(*[busy] * 5), (busy[2], 5))
        self.assertEqual(self.call((1, "", "gh: Not Found (HTTP 404)")), ("gh: Not Found (HTTP 404)", 1))
        self.assertEqual(self.call((1, "", "gh: Cannot cancel a completed run (HTTP 409)")), (None, 1))


if __name__ == "__main__":
    unittest.main()
