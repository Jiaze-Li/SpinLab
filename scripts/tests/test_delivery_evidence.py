"""Tests for scripts/delivery_evidence.py and its section in the checkup issue."""
import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))


def _load(name):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


evidence = _load("delivery_evidence")
checkup = _load("architecture_checkup")
FIXTURE = Path(__file__).resolve().parent / "delivery_evidence_fixtures" / "replay_636.json"


class ScenarioReplay(unittest.TestCase):
    """Every recorded scenario yields exactly the gaps it expects."""

    def test_each_scenario(self):
        data = json.loads(FIXTURE.read_text(encoding="utf-8"))
        records = {r["number"]: r for r in evidence.records_from_file(FIXTURE)}
        for pr in data["prs"]:
            with self.subTest(pr["scenario"]):
                self.assertEqual(records[pr["number"]]["gaps"], pr["expect"])

    def test_old_map_head_is_named(self):
        record = {r["number"]: r for r in evidence.records_from_file(FIXTURE)}[2]
        self.assertIn("bbbbbbb", evidence.describe(record))

    def test_exit_codes(self):
        run = lambda *a: subprocess.run([sys.executable, str(SCRIPTS / "delivery_evidence.py"), *a],
                                        capture_output=True, text=True)
        self.assertEqual(run("--records", str(FIXTURE)).returncode, 1)
        self.assertEqual(run("--records", "/nonexistent/records.json").returncode, 2)
        complete = {"prs": [p for p in json.loads(FIXTURE.read_text(encoding="utf-8"))["prs"] if not p["expect"]]}
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "complete.json"
            path.write_text(json.dumps(complete), encoding="utf-8")
            self.assertEqual(run("--records", str(path)).returncode, 0)


class Rules(unittest.TestCase):
    HEAD = "a" * 40

    def bot(self, head, login="jiaze-claude-review-bot[bot]", status="READY"):
        payload = {"head_sha": head, "status": status, "evidence": {"status": "used"}}
        return {"user": {"login": login}, "body": f"<!-- agent-delivery:v1 -->\n```json\n{json.dumps(payload)}\n```"}

    def amap(self, head, login="Jiaze-Li"):
        return {"user": {"login": login}, "body": f"<!-- agent-delivery:acceptance-map head={head} -->\nx"}

    def test_bot_result_from_someone_else_is_not_trusted(self):
        comments = [self.bot(self.HEAD, login="Jiaze-Li"), self.amap(self.HEAD)]
        self.assertIn("bot", evidence.gaps(self.HEAD, comments, [{"event": "ready_for_review"}]))

    def test_map_posted_by_the_bot_does_not_count(self):
        comments = [self.bot(self.HEAD), self.amap(self.HEAD, login="jiaze-claude-review-bot[bot]")]
        self.assertIn("map", evidence.gaps(self.HEAD, comments, [{"event": "ready_for_review"}]))

    def test_latest_result_for_the_head_wins(self):
        comments = [self.bot(self.HEAD), self.bot(self.HEAD, status="CHANGES_REQUESTED"), self.amap(self.HEAD)]
        self.assertEqual(evidence.gaps(self.HEAD, comments, [{"event": "ready_for_review"}]), ["bot"])

    def test_complete(self):
        comments = [self.bot(self.HEAD), self.amap(self.HEAD)]
        self.assertEqual(evidence.gaps(self.HEAD, comments, [{"event": "ready_for_review"}]), [])


class UsageSummary(unittest.TestCase):
    def usage(self, cid, elapsed, tokens, **extra):
        task = {"rounds": 2, "missing_rounds": 0, "elapsed_ms": elapsed,
                "weighted_tokens": tokens, **extra}
        data = {"version": 1, "worker": {"weighted_tokens": 999999}, "task": task}
        return {"id": cid, "author_association": "OWNER",
                "body": f"Private detail\n<!-- agent-delivery:usage:v1 {json.dumps(data)} -->"}

    def record(self, number, *comments):
        return evidence.record_for(number, {"head_sha": "a" * 40}, list(comments), [])

    def test_latest_cumulative_total_only_and_separate_maxima(self):
        first = self.usage(11, 99999, 99999)
        last = self.usage(12, 32000, 30, stale=1, rechecks={"reasons": {"failed": 2, "secret": 33}})
        records = [self.record(1, first, last), self.record(2, self.usage(21, 7000, 55.5)),
                   self.record(3, self.usage(31, None, 500, missing_rounds=1)), self.record(4)]
        text = evidence.section(records)
        self.assertIn("覆盖 3/4 个 PR，缺失 1 个", text)
        self.assertIn("pull/1#issuecomment-12) 32,000（已知 2/4）", text)
        self.assertIn("pull/2#issuecomment-21) 55.5（已知 2/4）", text)
        self.assertIn("失败后重跑 ×2，旧评审失效 ×1", text)
        self.assertIn("复核上批改进", text)
        for value in ("secret", "999", "Private detail", "issuecomment-11", "500"):
            self.assertNotIn(value, text)

    def test_unknown_untrusted_or_malformed_cannot_be_reported_as_zero(self):
        good = self.usage(11, 22, 33)
        bad = dict(good, body="<!-- agent-delivery:usage:v1 not-json -->")
        text = evidence.section([self.record(1, good, bad), self.record(2, dict(good, author_association="NONE")),
                                 self.record(3, self.usage(31, -1, "do not publish"))])
        self.assertIn("覆盖 1/3", text)
        self.assertEqual(text.count("未知（已知 0/3）"), 2)
        self.assertNotIn("do not publish", text)
        self.assertIn("异常均未知", evidence.section(None, "read failed"))

    def test_only_flag_full_review_as_a_lead_with_an_old_map_and_a_trusted_run(self):
        old = {"body": "<!-- agent-delivery:acceptance-map head=bbbbbbb -->"}
        payload = {"head_sha": "a" * 40, "review": {"kind": "full"}, "run_id": "123"}
        bot = {"user": {"login": "jiaze-claude-review-bot[bot]"},
               "body": f"{evidence.BOT_MARKER}\n```json\n{json.dumps(payload)}\n```"}
        text = evidence.section([self.record(1, old, bot), self.record(2, bot),
                                 self.record(3, old, dict(bot, user={"login": "Other"}))])
        self.assertEqual(text.count("pr-bot/actions/runs/123"), 1)
        self.assertIn("是否意外重审及原因未知", text)


class CheckupSection(unittest.TestCase):
    """The checkup issue lists the batch's gaps, and a failed read as unverified (never as none)."""

    def fake(self, fail=()):
        data = json.loads(FIXTURE.read_text(encoding="utf-8"))
        return checkup.ReplayGitHub({
            "pulls": [{"number": p["number"], "head_sha": p["head_sha"], "merged_at": "2026-12-20T00:00:00Z",
                       "updated_at": "2026-12-20T00:00:00Z"} for p in data["prs"]],
            "comments": {p["number"]: p["comments"] for p in data["prs"]},
            "timelines": {p["number"]: p["timeline"] for p in data["prs"]},
            "fail": list(fail)})

    def test_section_lists_only_prs_with_gaps(self):
        fake = self.fake()
        with mock.patch.object(checkup, "gh", fake.gh):
            text = checkup.delivery_section([{"number": n} for n in range(1, 8)])
        self.assertIn("交付证据缺口（4 个 PR）", text)
        for n in (2, 3, 6, 7):
            self.assertIn(f"- [ ] #{n}（", text)
        for n in (1, 4, 5):
            self.assertNotIn(f"- [ ] #{n}（", text)
        self.assertEqual(fake.writes, [])

    def test_failed_read_is_unverified(self):
        fake = self.fake(fail=["issues/3/timeline"])
        with mock.patch.object(checkup, "gh", fake.gh):
            text = checkup.delivery_section([{"number": n} for n in range(1, 8)])
        self.assertIn("未验证", text)
        self.assertNotIn("没有。", text)

    def test_issue_body_carries_the_section(self):
        batch = [{"number": n, "merged_at": "2026-12-20T00:00:00Z"} for n in range(1, 16)]
        body = checkup.issue_body({"x": 1}, 1, [batch], [], None, [], delivery="\n## 交付证据缺口（0 个 PR）\n")
        self.assertIn("## 交付证据缺口", body)
        self.assertLess(body.index("## 交付证据缺口"), body.index("## 怎么做"))


if __name__ == "__main__":
    unittest.main()
