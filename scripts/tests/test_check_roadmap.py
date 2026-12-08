"""Tests for scripts/check_roadmap.py planning logic."""
import importlib.util
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "check_roadmap.py"
_spec = importlib.util.spec_from_file_location("check_roadmap", SCRIPT)
guard = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(guard)

R = guard.ROADMAP_ISSUE
U = guard.UNSCHEDULED


def issue(number, *labels):
    return {"number": number, "labels": list(labels)}


class PlanTests(unittest.TestCase):
    def test_listed_issue_is_left_alone(self):
        self.assertEqual(guard.plan("1. #10 task", [issue(10, "enhancement")]), ([], []))

    def test_unlisted_issue_is_flagged(self):
        self.assertEqual(guard.plan("1. #10 task", [issue(11)]), ([11], []))

    def test_tech_debt_is_exempt(self):
        self.assertEqual(guard.plan("", [issue(12, "tech-debt")]), ([], []))

    def test_architecture_checkup_is_exempt(self):
        self.assertEqual(guard.plan("", [issue(15, "architecture-checkup")]), ([], []))

    def test_roadmap_itself_is_exempt(self):
        self.assertEqual(guard.plan("", [issue(R)]), ([], []))

    def test_already_flagged_is_not_flagged_again(self):
        self.assertEqual(guard.plan("", [issue(13, U)]), ([], []))

    def test_flag_removed_once_listed(self):
        self.assertEqual(guard.plan("- #13", [issue(13, U)]), ([], [13]))

    def test_flag_removed_once_tech_debt(self):
        self.assertEqual(guard.plan("", [issue(14, U, "tech-debt")]), ([], [14]))

    def test_number_prefix_does_not_count(self):
        # "#3240" must not count as a reference to #324.
        self.assertEqual(guard.plan("#3240", [issue(324)]), ([324], []))


if __name__ == "__main__":
    unittest.main()
