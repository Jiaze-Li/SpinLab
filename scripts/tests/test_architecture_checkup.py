"""Tests for scripts/architecture_checkup.py trigger and report logic."""
import importlib.util
import json
import subprocess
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
                {"body": "<!-- review-due: 2027-01-10T00:00:00Z -->\n@Jiaze-Li ...", "createdAt": "2027-01-11T00:00:00Z"},
            ],
        }
        now = datetime(2027, 1, 17, 0, 0, tzinfo=timezone.utc)
        self.assertEqual(checkup.marked_due_at(issue), "2027-01-10T00:00:00Z")
        self.assertEqual(checkup.overdue([issue], now, kind="review-due"), [])

    def test_overdue_review_due_issue_fails(self):
        issue = {
            "number": 432,
            "createdAt": "2027-01-01T00:00:00Z",
            "comments": [
                {"body": "<!-- review-due: 2027-01-10T00:00:00Z -->\n@Jiaze-Li ...", "createdAt": "2027-01-11T00:00:00Z"},
            ],
        }
        now = datetime(2027, 1, 17, 0, 1, tzinfo=timezone.utc)
        problems = checkup.overdue([issue], now, kind="review-due")
        self.assertEqual(len(problems), 1)
        self.assertIn("#432", problems[0])

    def test_review_due_without_marker_comment_does_not_fallback_to_created_at(self):
        issue = {
            "number": 432,
            "createdAt": "2026-01-01T00:00:00Z",
            "comments": [{"body": "<!-- review-due: not-a-timestamp -->"}],
        }
        now = datetime(2027, 1, 17, 0, 0, tzinfo=timezone.utc)
        self.assertIsNone(checkup.marked_due_at(issue))
        self.assertEqual(checkup.overdue([issue], now, kind="review-due"), [])

    def test_check_overdue_reads_paginated_comments_only(self):
        list_reviews = [{"number": 432, "createdAt": "2026-01-01T00:00:00Z"}]
        paginated_comments = [[
            {"body": "unrelated", "created_at": "2026-06-01T00:00:00Z"},
            {"body": "<!-- review-due: 2027-01-10T00:00:00Z -->\n@Jiaze-Li ...", "created_at": "2027-01-10T00:00:00Z"},
        ]]

        def fake_gh(*args):
            if args[:3] == ("issue", "list", "--label") and checkup.LABEL in args:
                return json.dumps([])
            if args[:3] == ("issue", "list", "--label") and checkup.REVIEW_DUE_LABEL in args:
                return json.dumps(list_reviews)
            if args[:3] == ("api", "--paginate", "--slurp") and "issues/432/comments" in args[3]:
                return json.dumps(paginated_comments)
            raise AssertionError(f"Unexpected gh call: {args}")

        now = datetime(2027, 1, 17, 0, 1, tzinfo=timezone.utc)
        with mock.patch.object(checkup, "gh", side_effect=fake_gh), \
             mock.patch.object(checkup, "datetime") as mock_dt:
            mock_dt.now.return_value = now
            mock_dt.fromisoformat.side_effect = datetime.fromisoformat
            rc = checkup.check_overdue()
        self.assertEqual(rc, 1)

    def test_docs_guard_workflow_has_issues_read_for_check_overdue(self):
        wf = (SCRIPT.parents[1] / ".github/workflows/docs-guard.yml").read_text(encoding="utf-8")
        self.assertIn("architecture_checkup.py --check-overdue", wf)
        self.assertIn("issues: read", wf)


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
        marked_at = datetime(2027, 1, 8, 12, 0, tzinfo=timezone.utc)
        comment = checkup.review_due_comment(res[0]["merged_prs"], marked_at=marked_at)
        self.assertIn("<!-- review-due: 2027-01-08T12:00:00Z -->", comment)
        self.assertEqual(checkup.marked_due_at({"comments": [{"body": comment}]}), "2027-01-08T12:00:00Z")
        self.assertIn("@Jiaze-Li", comment)
        self.assertIn("2 PRs merged since this issue was opened: #433, #434", comment)

    def test_reminded_issue_skipped_and_label_alone_not_skipped(self):
        reminded = [{
            "number": 432,
            "state": "OPEN",
            "createdAt": "2027-01-05T00:00:00Z",
            "body": "<!-- review-after-merges: 1 -->",
            "labels": [{"name": checkup.REVIEW_DUE_LABEL}],
            "comments": [{"body": "<!-- review-due: 2027-01-06T00:00:00Z -->\n@Jiaze-Li ..."}],
        }]
        label_only = [{
            "number": 436,
            "state": "OPEN",
            "createdAt": "2027-01-05T00:00:00Z",
            "body": "<!-- review-after-merges: 1 -->",
            "labels": [{"name": checkup.REVIEW_DUE_LABEL}],
            "comments": [],
        }]
        prs = [{"number": 433, "mergedAt": "2027-01-06T00:00:00Z"}]
        self.assertEqual(checkup.evaluate_review_issues(reminded, prs), [])
        res = checkup.evaluate_review_issues(label_only, prs)
        self.assertEqual(len(res), 1)
        self.assertTrue(res[0]["due"])
        self.assertTrue(res[0]["has_label"])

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

    def test_process_review_reminders_posts_comment_first_then_label_once(self):
        issues = [
            {
                "number": 432,
                "state": "open",
                "created_at": "2027-01-05T00:00:00Z",
                "body": "<!-- review-after-merges: 2 -->",
                "labels": [],
                "comments": 0,
            },
            {
                "number": 435,
                "state": "open",
                "created_at": "2027-01-05T00:00:00Z",
                "body": "<!-- review-after-merges: 1 -->",
                "labels": [{"name": checkup.REVIEW_DUE_LABEL}],
                "comments": 1,
            },
        ]
        comments_by_issue = {
            435: [{"body": "<!-- review-due: 2027-01-07T00:00:00Z -->\n@Jiaze-Li ..."}],
        }
        prs = [
            {"number": 433, "merged_at": "2027-01-06T00:00:00Z", "updated_at": "2027-01-06T00:00:00Z"},
            {"number": 434, "merged_at": "2027-01-07T00:00:00Z", "updated_at": "2027-01-07T00:00:00Z"},
        ]
        calls = []

        def fake_gh(*args):
            calls.append(args)
            if args[:3] == ("api", "--paginate", "--slurp") and "issues?state=open" in args[3]:
                return json.dumps([issues])
            if args[:3] == ("api", "--paginate", "--slurp") and "issues/435/comments" in args[3]:
                return json.dumps([comments_by_issue[435]])
            if args[0] == "api" and "pulls?" in args[1]:
                return json.dumps(prs)
            return ""

        with mock.patch.object(checkup, "gh", side_effect=fake_gh):
            checkup.process_review_reminders(dry=False)

        write_calls = [c for c in calls if c[:2] in (("issue", "edit"), ("issue", "comment"))]
        self.assertEqual(len(write_calls), 2)
        self.assertEqual(write_calls[0][:3], ("issue", "comment", "432"))
        self.assertEqual(write_calls[1], ("issue", "edit", "432", "--add-label", checkup.REVIEW_DUE_LABEL))

    def test_fetch_merged_prs_since_paginates_and_stops_at_since(self):
        page1 = [
            {"number": 300 - i, "merged_at": "2027-01-10T00:00:00Z", "updated_at": "2027-01-10T00:00:00Z"}
            for i in range(100)
        ]
        page2 = [
            {"number": 200 - i, "merged_at": "2027-01-08T00:00:00Z", "updated_at": "2027-01-08T00:00:00Z"}
            for i in range(99)
        ] + [
            {"number": 101, "merged_at": None, "updated_at": "2027-01-01T00:00:00Z"},
        ]
        pages_requested = []

        def fake_gh(*args):
            pages_requested.append(args[1])
            if args[1].endswith("&page=1"):
                return json.dumps(page1)
            if args[1].endswith("&page=2"):
                return json.dumps(page2)
            raise AssertionError("Should stop after page 2 when updated_at < since")

        with mock.patch.object(checkup, "gh", side_effect=fake_gh):
            merged = checkup.fetch_merged_prs_since("2027-01-05T00:00:00Z")

        self.assertEqual(len(pages_requested), 2)
        self.assertEqual(len(merged), 199)

    def test_fetch_merged_prs_since_does_not_miss_merged_pr_behind_commented_old_pr(self):
        since = "2027-01-05T00:00:00Z"
        # Old PR merged before `since`, commented after `since` -> updated_at >= since, sorts onto page 1.
        page1 = [
            {"number": 10 + i, "merged_at": "2026-12-01T00:00:00Z", "updated_at": "2027-01-09T00:00:00Z"}
            for i in range(100)
        ]
        # PR #433 merged after `since` (updated_at >= merged_at >= since) is pushed to page 2,
        # followed by an old PR with updated_at < since which triggers the early stop.
        page2 = [
            {"number": 433, "merged_at": "2027-01-06T00:00:00Z", "updated_at": "2027-01-06T00:00:00Z"},
            {"number": 5, "merged_at": "2026-11-01T00:00:00Z", "updated_at": "2026-11-01T00:00:00Z"},
        ]

        def fake_gh(*args):
            if args[1].endswith("&page=1"):
                return json.dumps(page1)
            if args[1].endswith("&page=2"):
                return json.dumps(page2)
            raise AssertionError("Should stop after page 2")

        with mock.patch.object(checkup, "gh", side_effect=fake_gh):
            merged = checkup.fetch_merged_prs_since(since)

        issues = [{
            "number": 432,
            "state": "open",
            "created_at": since,
            "body": "<!-- review-after-merges: 1 -->",
            "labels": [],
        }]
        res = checkup.evaluate_review_issues(issues, merged)
        self.assertEqual(res[0]["merged_prs"], [433])
        self.assertTrue(res[0]["due"])

    def test_comment_write_failure_retries_on_next_run(self):
        def make_issue():
            return {
                "number": 432,
                "state": "open",
                "created_at": "2027-01-05T00:00:00Z",
                "body": "<!-- review-after-merges: 1 -->",
                "labels": [],
                "comments": 0,
            }

        prs = [{"number": 433, "merged_at": "2027-01-06T00:00:00Z", "updated_at": "2027-01-06T00:00:00Z"}]
        stored_comments = []
        stored_labels = []
        comment_attempts = 0

        def fake_gh(*args):
            nonlocal comment_attempts
            if args[:3] == ("api", "--paginate", "--slurp") and "issues?state=open" in args[3]:
                issue = make_issue()
                issue["labels"] = [{"name": lbl} for lbl in stored_labels]
                issue["comments"] = len(stored_comments)
                return json.dumps([[issue]])
            if args[:3] == ("api", "--paginate", "--slurp") and "issues/432/comments" in args[3]:
                return json.dumps([stored_comments])
            if args[0] == "api" and "pulls?" in args[1]:
                return json.dumps(prs)
            if args[:2] == ("issue", "comment"):
                comment_attempts += 1
                if comment_attempts == 1:
                    raise subprocess.CalledProcessError(1, ["gh", *args])
                stored_comments.append({"body": args[args.index("--body") + 1]})
                return ""
            if args[:2] == ("issue", "edit") and "--add-label" in args:
                stored_labels.append(checkup.REVIEW_DUE_LABEL)
                return ""
            return ""

        with mock.patch.object(checkup, "gh", side_effect=fake_gh):
            with self.assertRaises(subprocess.CalledProcessError):
                checkup.process_review_reminders(dry=False)
            self.assertEqual(stored_labels, [])
            checkup.process_review_reminders(dry=False)

        self.assertEqual(comment_attempts, 2)
        self.assertEqual(len(stored_comments), 1)
        self.assertEqual(stored_labels, [checkup.REVIEW_DUE_LABEL])

    def test_label_write_failure_adds_label_on_next_run_without_double_comment(self):
        prs = [{"number": 433, "merged_at": "2027-01-06T00:00:00Z", "updated_at": "2027-01-06T00:00:00Z"}]
        stored_comments = []
        stored_labels = []
        edit_attempts = 0

        def fake_gh(*args):
            nonlocal edit_attempts
            if args[:3] == ("api", "--paginate", "--slurp") and "issues?state=open" in args[3]:
                return json.dumps([[{
                    "number": 432,
                    "state": "open",
                    "created_at": "2027-01-05T00:00:00Z",
                    "body": "<!-- review-after-merges: 1 -->",
                    "labels": [{"name": lbl} for lbl in stored_labels],
                    "comments": len(stored_comments),
                }]])
            if args[:3] == ("api", "--paginate", "--slurp") and "issues/432/comments" in args[3]:
                return json.dumps([stored_comments])
            if args[0] == "api" and "pulls?" in args[1]:
                return json.dumps(prs)
            if args[:2] == ("issue", "comment"):
                stored_comments.append({"body": args[args.index("--body") + 1]})
                return ""
            if args[:2] == ("issue", "edit") and "--add-label" in args:
                edit_attempts += 1
                if edit_attempts == 1:
                    raise subprocess.CalledProcessError(1, ["gh", *args])
                stored_labels.append(checkup.REVIEW_DUE_LABEL)
                return ""
            return ""

        with mock.patch.object(checkup, "gh", side_effect=fake_gh):
            with self.assertRaises(subprocess.CalledProcessError):
                checkup.process_review_reminders(dry=False)
            self.assertEqual(len(stored_comments), 1)
            self.assertEqual(stored_labels, [])
            checkup.process_review_reminders(dry=False)
            # Third run is a complete no-op.
            checkup.process_review_reminders(dry=False)

        self.assertEqual(len(stored_comments), 1)
        self.assertEqual(edit_attempts, 2)
        self.assertEqual(stored_labels, [checkup.REVIEW_DUE_LABEL])

    def test_labelled_without_comment_not_skipped_and_no_double_comment(self):
        prs = [{"number": 433, "merged_at": "2027-01-06T00:00:00Z", "updated_at": "2027-01-06T00:00:00Z"}]
        stored_comments = []

        def fake_gh(*args):
            if args[:3] == ("api", "--paginate", "--slurp") and "issues?state=open" in args[3]:
                return json.dumps([[{
                    "number": 432,
                    "state": "open",
                    "created_at": "2027-01-05T00:00:00Z",
                    "body": "<!-- review-after-merges: 1 -->",
                    "labels": [{"name": checkup.REVIEW_DUE_LABEL}],
                    "comments": len(stored_comments),
                }]])
            if args[:3] == ("api", "--paginate", "--slurp") and "issues/432/comments" in args[3]:
                return json.dumps([stored_comments])
            if args[0] == "api" and "pulls?" in args[1]:
                return json.dumps(prs)
            if args[:2] == ("issue", "comment"):
                stored_comments.append({"body": args[args.index("--body") + 1]})
                return ""
            if args[:2] == ("issue", "edit"):
                raise AssertionError("Should not re-add label already present")
            return ""

        with mock.patch.object(checkup, "gh", side_effect=fake_gh):
            checkup.process_review_reminders(dry=False)
            checkup.process_review_reminders(dry=False)

        self.assertEqual(len(stored_comments), 1)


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


class StaleIssueTests(unittest.TestCase):
    NOW = datetime(2027, 2, 1, tzinfo=timezone.utc)

    def issue(self, number, updated, labels=(), **extra):
        return {"number": number, "title": f"issue {number}", "state": "open",
                "updated_at": updated, "labels": [{"name": n} for n in labels], **extra}

    def test_lists_issues_mentioned_by_merged_prs_or_idle(self):
        issues = [
            self.issue(10, "2027-01-31T00:00:00Z"),                     # fresh, no merged PR
            self.issue(11, "2027-01-31T00:00:00Z"),                     # fresh, merged PR mentions it
            self.issue(12, "2027-01-10T00:00:00Z"),                     # idle 22 days
            self.issue(13, "2027-01-19T00:00:01Z"),                     # idle 12 days
        ]
        found = checkup.stale_issue_candidates(issues, {11: [50, 40]}, self.NOW, keep=set())
        self.assertEqual([c["number"] for c in found], [11, 12])
        self.assertEqual(found[0]["reasons"], ["上次体检后合并的 PR 提到它：#40、#50"])
        self.assertEqual(found[1]["reasons"], ["22 天没有动静"])

    def test_skips_kept_checkup_closed_and_pull_requests(self):
        old = "2026-01-01T00:00:00Z"
        issues = [
            self.issue(323, old),
            self.issue(400, old, labels=[checkup.LABEL]),
            self.issue(401, old, state="closed"),
            self.issue(402, old, pull_request={}),
            self.issue(403, old),
        ]
        found = checkup.stale_issue_candidates(issues, {}, self.NOW, keep={323})
        self.assertEqual([c["number"] for c in found], [403])

    def test_kept_issues_are_the_roadmap_baseline_owners_and_planned_rules(self):
        root = Path(__file__).resolve().parents[2]
        keep = checkup.kept_open_issues(root)
        sys.path.insert(0, str(root / "scripts"))
        import check_docs
        self.assertIn(checkup.ROADMAP_ISSUE, keep)
        for number in check_docs.BASELINE_OWNERS.values():
            if number:
                self.assertIn(number, keep)
        index = (root / check_docs.RULES_INDEX).read_text(encoding="utf-8")
        for number in checkup.PLANNED_RE.findall(index):
            self.assertIn(int(number), keep)

    def test_merged_prs_mentioning_reads_cross_references(self):
        def ref(number, merged, repo="o/r", pull=True, at="2027-01-05T00:00:00Z"):
            source = {"number": number, "repository": {"full_name": repo}}
            if pull:
                source["pull_request"] = {"merged_at": "2027-01-06T00:00:00Z" if merged else None}
            return {"event": "cross-referenced", "created_at": at,
                    "source": {"type": "issue", "issue": source}}
        timeline = [ref(5, True), ref(6, False), ref(7, True, repo="x/y"), ref(8, True, pull=False),
                    ref(5, True), {"event": "commented"}]
        self.assertEqual(checkup.merged_prs_mentioning(timeline, "o/r"), [5])
        self.assertEqual(checkup.merged_prs_mentioning(timeline, None), [5, 7])

    def test_mentions_before_the_previous_checkup_were_checked_then(self):
        def ref(number, at):
            return {"event": "cross-referenced", "created_at": at, "source": {"type": "issue", "issue": {
                "number": number, "repository": {"full_name": "o/r"},
                "pull_request": {"merged_at": "2027-01-20T00:00:00Z"}}}}
        timeline = [ref(5, "2027-01-09T23:59:59Z"), ref(6, "2027-01-10T00:00:00Z")]
        since = datetime(2027, 1, 10, tzinfo=timezone.utc)
        self.assertEqual(checkup.merged_prs_mentioning(timeline, "o/r", since), [6])

    def test_body_lists_stale_candidates_and_says_what_to_do(self):
        stale = [{"number": 12, "title": "old thing", "reasons": ["22 天没有动静"]}]
        body = checkup.issue_body({"Swift 文件数": 3}, LAST, 15, stale)
        self.assertIn("可能过期的 open issue（1 个）", body)
        self.assertIn("- [ ] #12 old thing（22 天没有动静）", body)
        self.assertIn("评论一句理由", body)
        self.assertIn("没有。", checkup.issue_body({}, LAST, 15, []))
        self.assertNotIn("可能过期的 open issue（", checkup.issue_body({}, LAST, 15))
