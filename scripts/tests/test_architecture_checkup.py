"""Tests for scripts/architecture_checkup.py trigger and report logic."""
import importlib.util
import json
import sys
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest import mock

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

    def test_fresh_review_due_issue_passes(self):
        issue = {
            "number": 432,
            "createdAt": "2027-01-01T00:00:00Z",
            "comments": [
                {"body": f"{checkup.REVIEW_DUE_MARKER}\n@Jiaze-Li ...", "createdAt": "2027-01-10T00:00:00Z"},
            ],
        }
        now = datetime(2027, 1, 17, 0, 0, tzinfo=timezone.utc)
        self.assertEqual(checkup.overdue([issue], now, kind="review-due"), [])

    def test_overdue_review_due_issue_fails(self):
        issue = {
            "number": 432,
            "createdAt": "2027-01-01T00:00:00Z",
            "comments": [
                {"body": f"{checkup.REVIEW_DUE_MARKER}\n@Jiaze-Li ...", "createdAt": "2027-01-10T00:00:00Z"},
            ],
        }
        now = datetime(2027, 1, 17, 0, 1, tzinfo=timezone.utc)
        problems = checkup.overdue([issue], now, kind="review-due")
        self.assertEqual(len(problems), 1)
        self.assertIn("#432", problems[0])


class ReviewAfterMergesTests(unittest.TestCase):
    def test_marker_parsing(self):
        self.assertIsNone(checkup.parse_review_after_merges(None))
        self.assertIsNone(checkup.parse_review_after_merges("no marker here"))
        self.assertIsNone(checkup.parse_review_after_merges("<!-- review-after-merges: abc -->"))
        self.assertIsNone(checkup.parse_review_after_merges("<!-- review-after-merges: -2 -->"))
        self.assertIsNone(checkup.parse_review_after_merges("<!-- review-after-merges: 0 -->"))
        self.assertEqual(checkup.parse_review_after_merges("<!-- review-after-merges: 5 -->"), 5)
        self.assertEqual(checkup.parse_review_after_merges("prefix\n<!--review-after-merges:12-->\nsuffix"), 12)

    def test_not_due_below_n(self):
        issues = [{
            "number": 432,
            "state": "OPEN",
            "createdAt": "2027-01-05T00:00:00Z",
            "body": "<!-- review-after-merges: 3 -->",
            "labels": [],
        }]
        prs = [
            {"number": 431, "mergedAt": "2027-01-04T00:00:00Z"},
            {"number": 433, "mergedAt": "2027-01-06T00:00:00Z"},
            {"number": 434, "mergedAt": "2027-01-07T00:00:00Z"},
        ]
        res = checkup.evaluate_review_issues(issues, prs)
        self.assertEqual(len(res), 1)
        self.assertFalse(res[0]["due"])
        self.assertEqual(res[0]["merged_prs"], [433, 434])

    def test_due_at_n_and_comment_format(self):
        issues = [{
            "number": 432,
            "state": "OPEN",
            "createdAt": "2027-01-05T00:00:00Z",
            "body": "<!-- review-after-merges: 2 -->",
            "labels": [],
        }]
        prs = [
            {"number": 433, "mergedAt": "2027-01-06T00:00:00Z"},
            {"number": 434, "mergedAt": "2027-01-07T00:00:00Z"},
        ]
        res = checkup.evaluate_review_issues(issues, prs)
        self.assertEqual(len(res), 1)
        self.assertTrue(res[0]["due"])
        comment = checkup.review_due_comment(res[0]["merged_prs"])
        self.assertIn(checkup.REVIEW_DUE_MARKER, comment)
        self.assertIn("@Jiaze-Li", comment)
        self.assertIn("2 PRs merged since this issue was opened: #433, #434", comment)

    def test_already_labelled_issue_gets_no_second_comment(self):
        issues = [{
            "number": 432,
            "state": "OPEN",
            "createdAt": "2027-01-05T00:00:00Z",
            "body": "<!-- review-after-merges: 1 -->",
            "labels": [{"name": checkup.REVIEW_DUE_LABEL}],
        }]
        prs = [{"number": 433, "mergedAt": "2027-01-06T00:00:00Z"}]
        self.assertEqual(checkup.evaluate_review_issues(issues, prs), [])

    def test_closed_issues_ignored(self):
        issues = [{
            "number": 432,
            "state": "CLOSED",
            "createdAt": "2027-01-05T00:00:00Z",
            "body": "<!-- review-after-merges: 1 -->",
            "labels": [],
        }]
        prs = [{"number": 433, "mergedAt": "2027-01-06T00:00:00Z"}]
        self.assertEqual(checkup.evaluate_review_issues(issues, prs), [])

    def test_process_review_reminders_posts_comment_and_label_once(self):
        issues = [
            {
                "number": 432,
                "state": "OPEN",
                "createdAt": "2027-01-05T00:00:00Z",
                "body": "<!-- review-after-merges: 2 -->",
                "labels": [],
            },
            {
                "number": 435,
                "state": "OPEN",
                "createdAt": "2027-01-05T00:00:00Z",
                "body": "<!-- review-after-merges: 1 -->",
                "labels": [{"name": checkup.REVIEW_DUE_LABEL}],
            },
        ]
        prs = [
            {"number": 433, "mergedAt": "2027-01-06T00:00:00Z"},
            {"number": 434, "mergedAt": "2027-01-07T00:00:00Z"},
        ]
        calls = []

        def fake_gh(*args):
            calls.append(args)
            if args[:2] == ("issue", "list"):
                return json.dumps(issues)
            if args[:2] == ("pr", "list"):
                return json.dumps(prs)
            return ""

        with mock.patch.object(checkup, "gh", side_effect=fake_gh):
            checkup.process_review_reminders(dry=False)

        comment_calls = [c for c in calls if c[:2] == ("issue", "comment")]
        edit_calls = [c for c in calls if c[:2] == ("issue", "edit")]
        self.assertEqual(len(comment_calls), 1)
        self.assertEqual(comment_calls[0][2], "432")
        self.assertEqual(len(edit_calls), 1)
        self.assertEqual(edit_calls[0], ("issue", "edit", "432", "--add-label", checkup.REVIEW_DUE_LABEL))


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
