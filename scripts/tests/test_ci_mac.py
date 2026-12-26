"""scripts/ci_mac.py: the first free Mac does the checks of a pull request and of the daily run."""
import pathlib
import re
import subprocess
import sys
import types
import unittest
from unittest import mock

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import ci_mac  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[2]


def github(runner=0, status="queued", conclusion=None):
    return {"labels": ["macos-latest"], "runner_id": runner, "status": status, "conclusion": conclusion, "steps": []}


def own(free=None, runner=0, status="queued", conclusion=None):
    """Jack's Mac: ``free`` is the conclusion of the step that waits until no other heavy task holds it."""
    steps = [{"name": "Checkout", "conclusion": "success"}, {"name": ci_mac.FREE, "conclusion": free}] if runner else []
    return {"labels": ["self-hosted", "spinlab-mac"], "runner_id": runner, "status": status, "conclusion": conclusion, "steps": steps}


class FirstTests(unittest.TestCase):
    def test_nothing_is_decided_while_both_wait(self):
        self.assertIsNone(ci_mac.first([]))
        self.assertIsNone(ci_mac.first([github()]))
        self.assertIsNone(ci_mac.first([github(), own()]))

    def test_a_github_mac_wins_with_a_machine(self):
        self.assertEqual(ci_mac.first([github(7, "in_progress"), own()]), "github")

    def test_jacks_mac_wins_only_when_no_other_task_holds_it(self):
        self.assertIsNone(ci_mac.first([github(), own(None, 3, "in_progress")]))
        self.assertEqual(ci_mac.first([github(), own("success", 3, "in_progress")]), "own")
        self.assertEqual(ci_mac.first([github(7, "in_progress"), own(None, 3, "in_progress")]), "github")

    def test_both_at_once_leaves_jacks_mac_free(self):
        self.assertEqual(ci_mac.first([own("success", 3, "in_progress"), github(7, "in_progress")]), "github")

    def test_a_job_that_ended_without_a_start_leaves_the_other(self):
        self.assertEqual(ci_mac.first([github(0, "completed", "cancelled"), own()]), "own")
        self.assertEqual(ci_mac.first([github(), own("failure", 3, "completed", "failure")]), "github")
        self.assertEqual(ci_mac.first([github(0, "completed", "cancelled"), own(None, 0, "completed", "cancelled")]), "github")

    def test_a_skipped_job_for_another_event_is_no_place(self):
        daily = github(0, "completed", "skipped")
        self.assertIsNone(ci_mac.first([github(), own(), daily]))
        self.assertEqual(ci_mac.first([github(7, "in_progress"), own(), daily]), "github")

    def test_the_wait_survives_a_github_problem(self):
        answers = [subprocess.CalledProcessError(1, "gh"), {"jobs": [github(), own()]}, {"jobs": [github(7, "in_progress"), own()]}]
        with mock.patch.object(ci_mac, "api", side_effect=answers) as api, mock.patch.object(ci_mac.time, "sleep"):
            self.assertEqual(ci_mac.wait_for_first("12", "2"), "github")
        self.assertEqual(api.call_args.args[0].split("?")[0], "actions/runs/12/attempts/2/jobs")


class WorkflowTests(unittest.TestCase):
    """What controls-contract-guard.yml has to keep so that one Mac does the work and a fork never reaches his."""

    def setUp(self):
        jobs = (ROOT / ".github/workflows/controls-contract-guard.yml").read_text().split("\njobs:\n", 1)[1]
        parts = re.split(r"(?m)^  ([\w-]+):\n", jobs)
        self.jobs = dict(zip(parts[1::2], parts[2::2]))

    def test_both_macs_get_the_same_steps(self):
        self.assertIn("\n    steps: &checks\n", self.jobs["checks"])
        self.assertTrue(self.jobs["checks-own"].rstrip().split("\n\n")[0].endswith("\n    steps: *checks"))
        self.assertIn(f"\n    runs-on: {ci_mac.GITHUB}\n", self.jobs["checks"])
        self.assertIn("\n    runs-on: [self-hosted, spinlab-mac]\n", self.jobs["checks-own"])

    def test_the_wait_comes_before_every_heavy_step(self):
        steps = self.jobs["checks"].split("      - name: ")[1:]
        heavy = [step.splitlines()[0] for step in steps if re.search(r"run: .*(swift |test_|check_)", step)]
        self.assertEqual(heavy[0], ci_mac.FREE)
        self.assertEqual(sum(step.startswith(ci_mac.FREE + "\n") for step in steps), 1)
        self.assertGreater(len(heavy), 3)

    def test_only_this_repository_and_the_daily_run_ask_for_jacks_mac(self):
        """Never a fork, and not every push to main: those stay with GitHub's Macs."""
        for name, job in self.jobs.items():
            code = re.sub("(?m)#.*$", "", job)
            if name in ("first", "checks-own"):
                asks = " ".join(re.search(r"(?m)^    if: >-\n((?:      .*\n)+)", code).group(1).split())
                self.assertEqual(asks, "needs.changes.outputs.needs_build == 'true' && !github.event.pull_request.draft && "
                                 "(github.event_name == 'schedule' || github.event_name == 'workflow_dispatch' || "
                                 "github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name == github.repository)")
            else:
                self.assertNotIn("spinlab-mac", code, name)

    def test_the_daily_run_needs_one_mac_and_no_job_beside_it(self):
        """Two jobs asked for two Macs at once, and the one that got none ended the daily run red (#820)."""
        asking = [name for name, job in self.jobs.items() if f"runs-on: {ci_mac.GITHUB}" in job]
        self.assertEqual(asking, ["checks"])
        steps = {step.splitlines()[0]: step for step in self.jobs["checks"].split("      - name: ")[1:]}
        for name in ("Research Contract v1 golden (daily and by hand)", "D1 migration and Swift test watchdog (daily and by hand)"):
            self.assertIn("if: ${{ !cancelled() && (github.event_name == 'schedule' || github.event_name == 'workflow_dispatch') }}\n", steps[name])

    def test_the_daily_run_starts_without_an_old_build_on_both_macs(self):
        checks = self.jobs["checks"]
        self.assertIn("run: git clean -ffdxq ${{ github.event_name != 'schedule' && '-e /.build' || '' }}\n", checks)
        self.assertIn("if: github.event_name != 'schedule' && runner.environment == 'github-hosted'\n        uses: actions/cache@v4", checks)

    def test_the_other_job_is_cancelled_through_its_group(self):
        for name, place in (("checks", "github"), ("checks-own", "own"),
                            ("drop", "${{ needs.first.outputs.mac == 'own' && 'github' || 'own' }}")):
            self.assertIn("    concurrency:\n      group: controls-contract-%s-${{ github.run_id }}\n" % place, self.jobs[name])
        self.assertIn("\n      cancel-in-progress: true\n", self.jobs["drop"])

    def test_the_required_check_reads_the_job_of_the_first_mac(self):
        last = self.jobs["controls-contract"]
        self.assertIn("needs: [changes, first, checks, checks-own]", last)
        self.assertIn("CHECKS: ${{ needs.first.outputs.mac == 'own' && needs.checks-own.result || needs.checks.result }}\n", last)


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
