"""Tests for scripts/architecture_checkup.py trigger and report logic."""
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "architecture_checkup.py"
_spec = importlib.util.spec_from_file_location("architecture_checkup", SCRIPT)
checkup = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(checkup)

LAST = {"number": 400, "createdAt": "2027-01-01T00:00:00Z", "state": "CLOSED"}
OPEN = {**LAST, "state": "OPEN"}
FIXTURE = Path(__file__).resolve().parent / "architecture_checkup_fixtures" / "replay_546.json"
ORIGIN_ISSUE = {"number": 524, "state": "closed", "created_at": checkup.LEDGER_ORIGIN, "body": "",
                "comments": 2, "labels": [{"name": checkup.LABEL}]}


def synthetic_merges(count, first=1001, day=20):
    """``count`` PRs merged after the origin, one minute apart."""
    return [{"number": first + i, "merged_at": f"2026-12-{day + i // 1440:02d}T{(i // 60) % 24:02d}:{i % 60:02d}:00Z",
             "updated_at": f"2026-12-{day + i // 1440:02d}T{(i // 60) % 24:02d}:{i % 60:02d}:00Z"}
            for i in range(count)]


def one_batch(count=20):
    return checkup.merge_ledger(synthetic_merges(count))


def marked(number, k, batch, state="closed", at="2026-12-20T00:00:00Z", old=False):
    """A checkup issue that covers ``batch``; ``old`` leaves the count out, as batches 2–13 do."""
    body = checkup.batch_marker(k, batch)
    if old:
        body = body.replace(f" count={len(batch)}", "")
    return {"number": number, "state": state, "created_at": at, "closed_at": at if state == "closed" else None,
            "body": body, "comments": 0, "labels": [{"name": checkup.LABEL}]}


class LedgerReplay:
    """Runs the real trigger / --status against checkup.ReplayGitHub; nothing reaches GitHub."""

    def __init__(self, pulls, issues=(ORIGIN_ISSUE,), comments=None, now="2026-12-20T00:00:00Z"):
        self.fake = checkup.ReplayGitHub({"pulls": pulls, "issues": [dict(i) for i in issues],
                                          "comments": comments or {}, "now": now})

    def _patched(self):
        return (mock.patch.object(checkup, "gh", self.fake.gh),
                mock.patch.object(checkup, "baseline_numbers", return_value={"Swift 文件数": 1}),
                mock.patch.object(checkup, "fetch_stale_candidates", return_value=[]),
                mock.patch.object(checkup, "_now", self.fake.now),
                mock.patch("sys.stdout", new_callable=__import__("io").StringIO))

    def wait(self, days=2):
        later = self.fake.now() + timedelta(days=days)
        self.fake.tick(later.strftime("%Y-%m-%dT%H:%M:%SZ"))

    def finish(self):
        """Report on the open checkup and close it."""
        number = self.checkups()[-1]["number"]
        self.fake.comment(number, checkup.REPORT_MARKER + "\n# 体检报告")
        self.fake.close(number)
        return number

    def run(self):
        a, b, c, d, out = self._patched()
        with a, b, c, d, out as stdout:
            checkup.open_due_checkup(dry=False)
            return stdout.getvalue()

    def status(self):
        a, b, c, d, out = self._patched()
        with a, b, c, d, out as stdout:
            rc = checkup.status()
            return rc, stdout.getvalue()

    def checkups(self):
        return [i for i in self.fake.issues if checkup.LABEL in checkup._issue_labels(i) and i["number"] != 524]

    def created(self):
        return [w for w in self.fake.writes if w.startswith("issue create")]


class LedgerTests(unittest.TestCase):
    def test_571_records_old_count_left_two_new_ledger_keeps_three(self):
        data = json.loads(FIXTURE.read_text(encoding="utf-8"))
        pulls, issues = data["pulls"], data["issues"]
        opened_571 = checkup._parse_iso(next(i for i in issues if i["number"] == 571)["created_at"])
        # The old trigger counted merges after the newest checkup was opened.
        old = sum(checkup._parse_iso(pr["merged_at"]) > opened_571 for pr in pulls)
        self.assertEqual(old, 2)  # #573, #575: #568 (merged 2 s before #571 opened) was lost
        batches, remainder, claims = checkup.assign_batches(issues, checkup.merge_ledger(pulls))
        self.assertEqual(len(batches), 1)
        self.assertEqual([pr["number"] for pr in batches[0]],
                         [527, 530, 533, 541, 542, 548, 554, 550, 557, 559, 560, 562, 565, 564, 570])
        self.assertEqual([pr["number"] for pr in remainder], [568, 573, 575])
        self.assertEqual({k: i["number"] for k, i in claims.items()}, {1: 571})

    def test_ledger_orders_by_merge_time_then_number_and_dedupes(self):
        pulls = [{"number": 9, "merged_at": "2026-12-16T00:00:00Z"},
                 {"number": 5, "mergedAt": "2026-12-16T00:00:00Z"},
                 {"number": 7, "merged_at": "2026-12-15T02:00:00Z"},
                 {"number": 7, "merged_at": "2026-12-15T02:00:00Z"},
                 {"number": 3, "merged_at": checkup.LEDGER_ORIGIN},
                 {"number": 2, "merged_at": None}]
        self.assertEqual([r["number"] for r in checkup.merge_ledger(pulls)], [7, 5, 9])

    def test_nothing_opens_below_twenty_merges(self):
        replay = LedgerReplay(synthetic_merges(19))
        self.assertIn("to open: none", replay.run())
        self.assertEqual(replay.created(), [])
        self.assertIn("19", replay.status()[1])
        replay.fake.merge(1020, "2026-12-20T00:19:00Z")
        replay.run()
        self.assertEqual(len(replay.created()), 1)

    def test_one_checkup_covers_every_merge_not_checked_yet(self):
        replay = LedgerReplay(synthetic_merges(47))
        replay.run()
        body = replay.checkups()[0]["body"]
        self.assertIn("<!-- checkup-batch: 1 first=#1001 last=#1047 count=47 -->", body)
        self.assertIn("共 47 个", body)
        replay.run()  # repeated event while it is open
        self.assertEqual(len(replay.created()), 1)
        first = replay.finish()
        for number in range(1048, 1073):
            replay.fake.merge(number, "2026-12-21T00:00:00Z")
        replay.wait()
        replay.run()
        self.assertEqual(len(replay.created()), 2)
        body = replay.checkups()[1]["body"]
        self.assertIn("<!-- checkup-batch: 2 first=#1048 last=#1072 count=25 -->", body)
        self.assertIn(f"上次体检：#{first}（第 1 批）", body)

    def test_two_days_pass_between_a_closed_checkup_and_the_next(self):
        replay = LedgerReplay(synthetic_merges(20))
        replay.run()
        replay.finish()
        for number in range(1021, 1061):
            replay.fake.merge(number, "2026-12-20T00:20:00Z")
        replay.run()
        replay.wait(1.9)
        replay.run()
        self.assertEqual(len(replay.created()), 1)
        self.assertNotIn("应查", replay.status()[1])
        replay.wait(0.1)
        self.assertIn("应查", replay.status()[1])
        replay.run()
        self.assertEqual(len(replay.created()), 2)
        self.assertIn("count=40", replay.checkups()[1]["body"])

    def test_batches_opened_under_the_old_cadence_keep_their_fifteen(self):
        ledger = one_batch(52)
        issues = [marked(2001, 1, ledger[:15], old=True), marked(2002, 2, ledger[15:30], old=True)]
        batches, remainder, claims = checkup.assign_batches(issues, ledger)
        self.assertEqual([len(b) for b in batches], [15, 15])
        self.assertEqual({k: i["number"] for k, i in claims.items()}, {1: 2001, 2: 2002})
        self.assertEqual([pr["number"] for pr in remainder], [pr["number"] for pr in ledger[30:]])

    def test_a_batch_without_its_checkup_issue_is_an_error(self):
        ledger = one_batch(45)
        with self.assertRaises(checkup.LedgerError):
            checkup.assign_batches([marked(2002, 2, ledger[15:30], old=True)], ledger)

    def test_concurrent_runs_open_one_issue(self):
        replay = LedgerReplay(synthetic_merges(20))
        inner = []

        def other_run_finishes_first(*_args):
            # Run B starts and finishes while run A is between reading and writing.
            if not inner:
                inner.append("B")
                checkup.open_due_checkup(dry=False)
            return []

        a, b, _c, d, out = replay._patched()
        with a, b, d, out as stdout, \
                mock.patch.object(checkup, "fetch_stale_candidates", side_effect=other_run_finishes_first):
            checkup.open_due_checkup(dry=False)
        self.assertEqual(len(replay.created()), 1)
        self.assertIn("batch 1: opened meanwhile", stdout.getvalue())

    def test_interrupted_after_create_does_not_open_twice(self):
        replay = LedgerReplay(synthetic_merges(20))
        real = replay.fake.gh

        def crash_after_create(*args):
            result = real(*args)
            if args[:2] == ("issue", "create"):
                raise subprocess.CalledProcessError(1, ["gh", *args])
            return result

        replay.fake.gh = crash_after_create
        with self.assertRaises(subprocess.CalledProcessError):
            replay.run()
        replay.fake.gh = real
        replay.run()
        self.assertEqual(len(replay.created()), 1)

    def test_failed_create_is_retried(self):
        replay = LedgerReplay(synthetic_merges(20))
        replay.fake.failures.append("issue create")
        with self.assertRaises(subprocess.CalledProcessError):
            replay.run()
        self.assertEqual(replay.created(), [])
        self.assertIn("应查", replay.status()[1])
        replay.run()
        self.assertEqual(len(replay.created()), 1)

    def test_batch_closed_without_report_is_failed_and_next_batch_opens(self):
        replay = LedgerReplay(synthetic_merges(20))
        replay.run()
        first = replay.checkups()[0]["number"]
        replay.fake.comment(first, "bot noise", user_type="Bot")
        replay.fake.close(first)
        for number in range(1021, 1041):
            replay.fake.merge(number, "2026-12-21T00:00:00Z")
        replay.wait()
        replay.run()
        self.assertEqual(len(replay.created()), 2)
        rc, text = replay.status()
        self.assertEqual(rc, 0)
        self.assertIn(f"第 1 批  #1001…#1020  体检单 #{first}  失败", text)
        self.assertIn("第 2 批  #1021…#1040", text)
        self.assertIn("已开单", text)
        self.assertNotIn("已完成", text)

    def test_page_failure_opens_nothing_and_status_is_unverified(self):
        replay = LedgerReplay(synthetic_merges(130))
        replay.fake.failures.append("pulls page 2")
        with self.assertRaises(subprocess.CalledProcessError):
            replay.run()
        self.assertEqual(replay.created(), [])
        replay.fake.failures.append("pulls page 2")
        rc, text = replay.status()
        self.assertEqual(rc, 1)
        self.assertIn("未验证", text)
        self.assertNotIn("已完成", text)
        replay.run()  # reads recover
        self.assertEqual(len(replay.created()), 1)
        self.assertIn("count=130", replay.checkups()[0]["body"])

    def test_missing_merge_records_disagree_with_marker_and_open_nothing(self):
        replay = LedgerReplay(synthetic_merges(30))
        replay.run()
        first = replay.checkups()[0]["number"]
        replay.fake.comment(first, checkup.REPORT_MARKER + "\n# 体检报告")
        replay.fake.close(first)
        replay.fake.pulls = [pr for pr in replay.fake.pulls if pr["number"] != 1003]  # a page lost a PR
        with self.assertRaises(checkup.LedgerError):
            replay.run()
        self.assertEqual(len(replay.created()), 1)
        rc, text = replay.status()
        self.assertEqual(rc, 1)
        self.assertIn("未验证", text)
        self.assertNotIn("已完成", text)

    def test_comment_read_failure_marks_that_batch_unverified(self):
        replay = LedgerReplay(synthetic_merges(20))
        replay.run()
        number = replay.checkups()[0]["number"]
        replay.fake.comment(number, checkup.REPORT_MARKER + "\n# 体检报告")
        replay.fake.close(number)
        replay.fake.failures.append(f"issues/{number}/comments")
        rc, text = replay.status()
        self.assertEqual(rc, 1)
        self.assertIn(f"体检单 #{number}  未验证", text)

    def test_unmarked_checkup_before_origin_claims_nothing(self):
        ledger = one_batch()
        self.assertEqual(checkup.assign_batches([ORIGIN_ISSUE], ledger), ([], ledger, {}))
        now = datetime(2026, 12, 21, tzinfo=timezone.utc)
        self.assertIsNone(checkup.hold_reason(ledger, [ORIGIN_ISSUE], now))
        self.assertIn("#524", checkup.hold_reason(ledger, [{**ORIGIN_ISSUE, "state": "open"}], now))

    def test_status_states(self):
        marked = "<!-- checkup-batch: 1 first=#1 last=#15 -->"
        report = {"body": checkup.REPORT_MARKER + "\n# 报告", "user": {"type": "User"}}
        issue = {"number": 1, "state": "open", "body": marked}
        self.assertEqual(checkup.batch_state(issue, []), "已开单")
        self.assertEqual(checkup.batch_state(issue, [{"body": "x"}]), "已接手")
        self.assertEqual(checkup.batch_state(issue, [{"body": "x", "user": {"type": "Bot"}}]), "已开单")
        self.assertEqual(checkup.batch_state(issue, None), "未验证")
        closed = {"number": 1, "state": "closed", "body": marked}
        self.assertEqual(checkup.batch_state(closed, [report]), "已完成")
        self.assertEqual(checkup.batch_state(closed, []), "失败")

    def test_completed_only_with_a_report_comment(self):
        marked = "<!-- checkup-batch: 1 first=#1 last=#15 -->"
        closed = {"number": 1, "state": "closed", "body": marked}
        taken = {"body": "接手", "user": {"type": "User"}}
        # A person's "taking it" comment is no report: open = taken, closed = failed.
        self.assertEqual(checkup.batch_state({**closed, "state": "open"}, [taken]), "已接手")
        self.assertEqual(checkup.batch_state(closed, [taken]), "失败")
        # A heading without the marker is no report on a marked checkup.
        self.assertEqual(checkup.batch_state(closed, [{"body": "# 架构体检报告", "user": {"type": "User"}}]), "失败")
        # A report posted by an App account counts: the marker decides, not who posted.
        app_report = {"body": checkup.REPORT_MARKER + "\n# 报告", "user": {"type": "Bot"}}
        self.assertEqual(checkup.batch_state(closed, [taken, app_report]), "已完成")
        self.assertEqual(checkup.batch_state({**closed, "state": "open"}, [app_report]), "已接手")

    def test_legacy_checkup_report_is_its_heading(self):
        legacy = {"number": 571, "state": "closed", "body": "由 `scripts/architecture_checkup.py` 自动开出"}
        report = {"body": "## 12 月 17 日架构体检\n\n对照 #524 的报告", "user": {"type": "User"}}
        self.assertEqual(checkup.batch_state(legacy, [report]), "已完成")
        self.assertEqual(checkup.batch_state(legacy, [{"body": "接手架构体检", "user": {"type": "User"}}]), "失败")
        self.assertEqual(checkup.batch_state(legacy, [{"body": "#\n架构体检", "user": {"type": "User"}}]), "失败")

    def test_report_marker_journey_taken_then_closed_without_report_fails(self):
        replay = LedgerReplay(synthetic_merges(20))
        replay.run()
        number = replay.checkups()[0]["number"]
        self.assertIn(checkup.REPORT_MARKER, replay.checkups()[0]["body"])  # told in 怎么做
        replay.fake.comment(number, "接手")
        self.assertIn(f"体检单 #{number}  已接手", replay.status()[1])
        replay.fake.close(number)
        rc, text = replay.status()
        self.assertEqual(rc, 0)
        self.assertIn(f"体检单 #{number}  失败", text)
        self.assertNotIn("已完成", text)

    def test_manual_unmarked_checkup_claims_no_batch(self):
        ad_hoc = {"number": 990, "state": "open", "created_at": "2026-12-19T00:00:00Z",
                  "body": "手动开的架构体检", "comments": 0, "labels": [{"name": checkup.LABEL}]}
        replay = LedgerReplay(synthetic_merges(19), issues=(ORIGIN_ISSUE, ad_hoc))
        ledger = checkup.merge_ledger(replay.fake.pulls)
        self.assertEqual(checkup.assign_batches([ORIGIN_ISSUE, ad_hoc], ledger), ([], ledger, {}))
        self.assertIn("to open: none", replay.run())
        rc, text = replay.status()
        self.assertEqual(rc, 0)
        self.assertIn("不计入：体检单 #990", text)
        replay.fake.merge(1020, "2026-12-21T00:00:00Z")
        replay.run()  # enough merges, but the hand-opened checkup is still open
        self.assertEqual(replay.created(), [])
        replay.fake.close(990)
        replay.wait()
        replay.run()
        self.assertEqual(len(replay.created()), 1)
        opened = replay.checkups()[-1]
        self.assertIn("<!-- checkup-batch: 1 first=#1001 last=#1020 count=20 -->", opened["body"])
        rc, text = replay.status()
        self.assertIn(f"第 1 批  #1001…#1020  体检单 #{opened['number']}  已开单", text)
        self.assertIn("不计入：体检单 #990", text)
        # #571 (opened before markers existed) is the only unmarked checkup that claims a batch.
        data = json.loads(FIXTURE.read_text(encoding="utf-8"))
        self.assertEqual([i["number"] for i in checkup.legacy_checkups(data["issues"])], [571])

    def test_fixture_journey_from_due_to_report(self):
        data = json.loads(FIXTURE.read_text(encoding="utf-8"))
        with mock.patch.object(checkup, "baseline_numbers", return_value={"Swift 文件数": 1}), \
             mock.patch.object(checkup, "fetch_stale_candidates", return_value=[]), \
             mock.patch("sys.stdout", new_callable=__import__("io").StringIO) as out:
            checkup.run_replay(data)
        log = out.getvalue()
        self.assertIn("第 1 批  #527…#570  体检单 #571  已完成", log)
        self.assertIn("还没查：#568、#573、#575\n第 2 批  未到", log)
        self.assertEqual(log.count("issue create #"), 2)  # batch 2 (after one failed try) and batch 3
        self.assertIn("距上次体检关闭不足 2 天", log)
        self.assertIn("run failed, nothing opened", log)
        for state in ("应查", "已开单", "已接手", "已完成", "失败", "未验证"):
            self.assertIn(state, log)
        self.assertTrue(log.rstrip().endswith("第 3 批  #941…#960  体检单 #961  失败"))  # taken, closed, no report

    def test_workflow_runs_after_a_merge_only_with_unchanged_permissions(self):
        wf = (SCRIPT.parents[1] / ".github/workflows/architecture-checkup.yml").read_text(encoding="utf-8")
        # Closing a checkup starts the two-day wait, so a run at that moment could never open one.
        self.assertNotIn("types: [closed]", wf)
        self.assertNotIn("schedule:", wf)
        self.assertIn("      contents: read\n      issues: write\n      pull-requests: read\n", wf)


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
    def test_logic_review_distinguishes_shared_code_from_same_workflow_and_state(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.assertIn("未验证", checkup.logic_review(root))

            def add(path):
                file = root / checkup.copies.WORKFLOWS / path
                file.parent.mkdir(parents=True, exist_ok=True)
                file.write_text("func fit() { model.run() }", encoding="utf-8")

            add("IV/Logic/Sub/First.swift")
            add("IV/Logic/Second.swift")
            add("RT/State/Store.swift")
            self.assertIn("未发现", checkup.logic_review(root))
            add("RT/Logic/Other.swift")
            report = checkup.logic_review(root)
            self.assertIn("共 1 组", report)
            self.assertIn("Other.swift:1", report)
            self.assertNotIn("Store.swift", report)
            self.assertEqual(checkup.copies.duplicates(checkup.copies.scan(root)), {})
        with mock.patch.object(checkup.copies, "scan", side_effect=OSError):
            self.assertIn("未验证", checkup.logic_review(root))

    def test_numbers_come_from_the_real_repository(self):
        numbers = checkup.baseline_numbers(SCRIPT.parents[1])
        self.assertGreater(numbers["Swift 文件数"], 0)
        rows = sum(v for k, v in numbers.items() if k.startswith("规矩行"))
        self.assertGreaterEqual(rows, 7)
        labels = "\n".join(numbers)
        owners = sys.modules["check_docs"].BASELINE_OWNERS  # imported by baseline_numbers
        for number in filter(None, owners.values()):
            self.assertIn(f"负责 #{number}", labels)

    def test_body_names_the_batch_and_the_previous_checkup(self):
        batch = one_batch(22)
        body = checkup.issue_body({"Swift 文件数": 3}, 2, batch, {"number": 400}, logic="example.swift:5")
        self.assertIn("故障隔离与复用", body)
        self.assertIn("example.swift:5", body)
        self.assertTrue(body.startswith("<!-- checkup-batch: 2 first=#1001 last=#1022 count=22 -->\n"))
        self.assertIn("#400（第 1 批）", body)
        self.assertIn("本批 PR：#1001、#1002", body)
        self.assertIn("| Swift 文件数 | 3 |", body)
        self.assertIn("第一次体检", checkup.issue_body({}, 1, batch, None))
        self.assertIn(f"{checkup.DEADLINE_DAYS} 天", body)
        self.assertIn("三类必须验收的界面流程", body)
        self.assertIn("Replay of the three required flows at each checkup", body)


class CheckupInstructionsTests(unittest.TestCase):
    def test_one_path_is_walked_once_under_fault_isolation(self):
        body = checkup.issue_body({}, 14, one_batch(), {"number": 940})
        walk = body.split("## 故障隔离与复用")[1].split("\n## ")[0]
        self.assertEqual(body.count("真实流程复盘"), 1)
        for text in ("真实流程复盘", "反查", "区分实测、源码、推测", "起止时间", "跳过", "连续三批"):
            self.assertIn(text, walk)

    def test_more_than_thirty_merges_walk_two_paths(self):
        self.assertIn("本批走 1 条", checkup.issue_body({}, 14, one_batch(30), {"number": 940}))
        self.assertIn("本批走 2 条", checkup.issue_body({}, 14, one_batch(31), {"number": 940}))

    def test_rules_docs_and_old_issues_are_read_only_where_something_changed(self):
        how = checkup.issue_body({}, 14, one_batch(), {"number": 940}).split("## 怎么做")[1]
        rules, docs, numbers = how.strip().split("\n- ")[:3]
        self.assertIn("只看本批 PR 改到", rules)
        self.assertIn("只核对本批", docs)
        self.assertIn("只解释变化的", numbers)
        self.assertIn("写「无变化」即可", how)

    def test_trust_review_hands_findings_to_the_existing_order(self):
        body = checkup.issue_body({}, 14, one_batch(), {"number": 940})
        self.assertEqual(body.count("Trust 审查"), 1)
        trust = body.split("「Trust 审查」")[1].split("\n- ")[0]
        for text in ("后果", "科研结果或数据安全", "#323", "由 Jack 决定", "不自行改顺序",
                     "触发条件", "接手", "卡在哪里", "不能只写「继续观察」",
                     "复核上轮改进", "待验证", "允许无新发现"):
            self.assertIn(text, trust)

    def test_any_delivery_failure_is_shown_in_the_issue(self):
        with mock.patch.object(checkup.delivery_evidence, "fetch_records", side_effect=FileNotFoundError("gh")):
            text = checkup.delivery_section([{"number": 1}])
        self.assertIn("未验证：交付记录读取不完整（FileNotFoundError: gh）", text)

    def test_workflow_runs_the_tip_of_main(self):
        workflow = (SCRIPT.parents[1] / ".github" / "workflows" / "architecture-checkup.yml").read_text(encoding="utf-8")
        trigger = workflow.split("  trigger:")[1]
        self.assertIn("ref: ${{ github.event.repository.default_branch }}", trigger)

    def test_recovery_demo_replays_offline(self):
        path = Path(__file__).resolve().parent / "architecture_checkup_fixtures" / "replay_648.json"
        out = __import__("io").StringIO()
        with mock.patch("sys.stdout", out):
            checkup.run_replay(json.loads(path.read_text(encoding="utf-8")))
        text = out.getvalue()
        self.assertIn("交付记录读取不完整", text)
        self.assertIn("has been open 8 days", text)
        self.assertIn("体检单 #1046  已完成", text)
        self.assertIn("体检单 #1071  已开单", text)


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
        body = checkup.issue_body({"Swift 文件数": 3}, 1, one_batch(), LAST, stale)
        self.assertIn("可能过期的 open issue（1 个）", body)
        self.assertIn("- [ ] #12 old thing（22 天没有动静）", body)
        self.assertIn("评论一句理由", body)
        self.assertIn("没有。", checkup.issue_body({}, 1, one_batch(), LAST, []))
        self.assertNotIn("可能过期的 open issue（", checkup.issue_body({}, 1, one_batch(), LAST))
