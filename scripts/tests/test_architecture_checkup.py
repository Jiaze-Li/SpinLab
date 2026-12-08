"""Tests for scripts/architecture_checkup.py trigger and report logic."""
import importlib.util
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "architecture_checkup.py"
_spec = importlib.util.spec_from_file_location("architecture_checkup", SCRIPT)
checkup = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(checkup)

LAST = {"number": 400, "createdAt": "2027-01-01T00:00:00Z"}


class TriggerTests(unittest.TestCase):
    def test_first_run_opens_a_checkup(self):
        self.assertTrue(checkup.should_open(None, 0))

    def test_opens_after_every_ten_merged_prs(self):
        self.assertFalse(checkup.should_open(LAST, 9))
        self.assertTrue(checkup.should_open(LAST, 10))


class ReportTests(unittest.TestCase):
    def test_numbers_come_from_the_real_repository(self):
        numbers = checkup.baseline_numbers(SCRIPT.parents[1])
        self.assertGreater(numbers["Swift 文件数"], 0)
        rows = sum(v for k, v in numbers.items() if k.startswith("规矩行"))
        self.assertGreaterEqual(rows, 7)

    def test_body_names_the_previous_checkup(self):
        body = checkup.issue_body({"Swift 文件数": 3}, LAST, 10)
        self.assertIn("#400", body)
        self.assertIn("| Swift 文件数 | 3 |", body)
        self.assertIn("第一次体检", checkup.issue_body({}, None, 0))


if __name__ == "__main__":
    unittest.main()
