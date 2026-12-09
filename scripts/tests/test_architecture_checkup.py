"""Tests for scripts/architecture_checkup.py trigger and report logic."""
import importlib.util
import sys
import unittest
from datetime import datetime, timezone
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "architecture_checkup.py"
_spec = importlib.util.spec_from_file_location("architecture_checkup", SCRIPT)
checkup = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(checkup)

LAST = {"number": 400, "createdAt": "2027-01-01T00:00:00Z", "state": "CLOSED"}
OPEN = {**LAST, "state": "OPEN"}


class TriggerTests(unittest.TestCase):
    def test_first_run_opens_a_checkup(self):
        self.assertTrue(checkup.should_open(None, 0))

    def test_opens_after_every_fifteen_merged_prs(self):
        self.assertFalse(checkup.should_open(LAST, checkup.EVERY - 1))
        self.assertTrue(checkup.should_open(LAST, checkup.EVERY))
        self.assertEqual(checkup.EVERY, 15)

    def test_no_second_checkup_while_one_is_open(self):
        self.assertFalse(checkup.should_open(OPEN, 25))


class OverdueTests(unittest.TestCase):
    def test_open_checkup_within_the_deadline_passes(self):
        now = datetime(2027, 1, 8, tzinfo=timezone.utc)
        self.assertEqual(checkup.overdue([OPEN], now), [])

    def test_open_checkup_past_the_deadline_fails(self):
        now = datetime(2027, 1, 8, 0, 1, tzinfo=timezone.utc)
        problems = checkup.overdue([OPEN], now)
        self.assertEqual(len(problems), 1)
        self.assertIn("#400", problems[0])


class ReportTests(unittest.TestCase):
    def test_numbers_come_from_the_real_repository(self):
        numbers = checkup.baseline_numbers(SCRIPT.parents[1])
        self.assertGreater(numbers["Swift 文件数"], 0)
        rows = sum(v for k, v in numbers.items() if k.startswith("规矩行"))
        self.assertGreaterEqual(rows, 7)
        labels = "\n".join(numbers)
        owners = sys.modules["check_docs"].BASELINE_OWNERS  # imported by baseline_numbers
        for number in filter(None, owners.values()):
            self.assertIn(f"负责 #{number}", labels)

    def test_body_names_the_previous_checkup(self):
        body = checkup.issue_body({"Swift 文件数": 3}, LAST, 10)
        self.assertIn("#400", body)
        self.assertIn("| Swift 文件数 | 3 |", body)
        self.assertIn("第一次体检", checkup.issue_body({}, None, 0))
        self.assertIn(f"{checkup.DEADLINE_DAYS} 天", body)


if __name__ == "__main__":
    unittest.main()
