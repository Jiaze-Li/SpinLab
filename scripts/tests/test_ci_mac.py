"""scripts/ci_mac.py, and that only GitHub's machines run this repository's workflows."""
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
WORKFLOWS = ROOT / ".github/workflows"


class WorkflowTests(unittest.TestCase):
    def setUp(self):
        jobs = (WORKFLOWS / "controls-contract-guard.yml").read_text().split("\njobs:\n", 1)[1]
        parts = re.split(r"(?m)^  ([\w-]+):\n", jobs)
        self.jobs = dict(zip(parts[1::2], parts[2::2]))

    def test_no_workflow_asks_for_a_machine_of_our_own(self):
        """A branch or a pull request must never run its code on a personal computer."""
        files = sorted([*WORKFLOWS.glob("*.yml"), *WORKFLOWS.glob("*.yaml")])
        self.assertGreater(len(files), 5)
        for path in files:
            code = re.sub(r"(?m)(^|\s)#.*$", "", path.read_text())
            asked = re.findall(r"(?m)^\s*runs-on:[ \t]*(.*)$", code)
            self.assertEqual(len(asked), code.count("runs-on"), path.name)
            for label in asked:
                self.assertRegex(label, r"^(ubuntu|macos)-[\w.-]+$", path.name)
            self.assertNotIn("self-hosted", code, path.name)

    def test_the_daily_run_needs_one_mac_and_no_job_beside_it(self):
        """Two jobs asked for two Macs at once, and the one that got none ended the daily run red (#820)."""
        asking = [name for name, job in self.jobs.items() if f"runs-on: {ci_mac.GITHUB}" in job]
        self.assertEqual(asking, ["checks"])
        steps = {step.splitlines()[0]: step for step in self.jobs["checks"].split("      - name: ")[1:]}
        for name in ("Research Contract v1 golden (daily and by hand)", "Machine guard and Swift test watchdog (daily and by hand)"):
            self.assertIn("if: ${{ !cancelled() && (github.event_name == 'schedule' || github.event_name == 'workflow_dispatch') }}\n", steps[name])

    def test_the_daily_run_starts_without_an_old_build(self):
        self.assertIn("if: github.event_name != 'schedule'\n        uses: actions/cache@v4", self.jobs["checks"])

    def test_the_required_check_reads_the_mac_job(self):
        last = self.jobs["controls-contract"]
        self.assertIn("needs: [changes, checks]", last)
        self.assertIn("CHECKS: ${{ needs.checks.result }}\n", last)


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
