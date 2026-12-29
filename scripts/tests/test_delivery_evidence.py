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


class LinuxPython(unittest.TestCase):
    """GitHub's part of the Python suite counts only when every real run of the commit passed."""

    def result(self, *runs):
        checks = [{"id": i, "app": {"slug": app}, "status": "completed" if end else "queued", "conclusion": end}
                  for i, (end, app) in enumerate(runs)]
        try:
            evidence.require_linux_python("a" * 40, lambda *_: {"check_runs": checks})
        except evidence.RecordsError as error:
            return str(error)
        return "passed"

    def test_every_real_run_of_the_commit_must_have_passed(self):
        ours = "github-actions"
        self.assertEqual(self.result(("success", ours)), "passed")
        self.assertEqual(self.result(("success", ours), ("skipped", ours), ("cancelled", ours)), "passed")
        for other in ("failure", "timed_out"):  # in either order
            self.assertIn("did not pass", self.result(("success", ours), (other, ours)))
            self.assertIn("did not pass", self.result((other, ours), ("success", ours)))
        self.assertIn("not finished", self.result(("success", ours), (None, ours)))
        self.assertIn("not finished", self.result(("failure", ours), (None, ours)))
        self.assertIn("has not run", self.result(("skipped", ours), ("cancelled", ours)))
        self.assertIn("has not run", self.result(("success", "another-app")))
        self.assertIn("has not run", self.result())

    def test_unreadable_answer_is_not_a_pass(self):
        with self.assertRaisesRegex(evidence.RecordsError, "could not be read"):
            evidence.require_linux_python("a" * 40, lambda *_: {"message": "Not Found"})

    def test_the_workflow_job_has_the_name_that_is_read(self):
        workflow = (SCRIPTS.parent / ".github/workflows/python-suite.yml").read_text(encoding="utf-8")
        self.assertIn(f"\n    name: {evidence.LINUX_CHECK}\n", workflow)
        self.assertIn("scripts/run_python_tests.py --linux", workflow)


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

    def test_acceptance_map_does_not_require_early_evidence_in_the_bot_report(self):
        bot = self.bot(self.HEAD)
        bot["body"] = bot["body"].replace('"used"', '"absent"')
        comments = [bot, self.amap(self.HEAD)]
        record = evidence.record_for(1, {"head_sha": self.HEAD}, comments, [{"event": "ready_for_review"}])
        self.assertEqual(record["gaps"], [])
        self.assertNotIn("Deliver 用量", evidence.section([record]))
        self.assertEqual(evidence.gaps(self.HEAD, [bot], record["timeline"]), ["map"])

    def test_only_flag_full_review_as_a_lead_with_an_old_map_and_a_trusted_run(self):
        old = {"body": "<!-- agent-delivery:acceptance-map head=bbbbbbb -->"}
        payload = {"head_sha": "a" * 40, "review": {"kind": "full"}, "run_id": "123"}
        bot = {"user": {"login": "jiaze-claude-review-bot[bot]"},
               "body": f"{evidence.BOT_MARKER}\n```json\n{json.dumps(payload)}\n```"}

        def record(number, *comments):
            return evidence.record_for(number, {"head_sha": self.HEAD}, list(comments), [])
        text = evidence.section([record(1, old, bot), record(2, bot),
                                 record(3, old, dict(bot, user={"login": "Other"}))])
        self.assertEqual(text.count("pr-bot/actions/runs/123"), 1)
        self.assertIn("是否意外重审及原因未知", text)


class ReworkTests(unittest.TestCase):
    ready = {"event": "ready_for_review", "created_at": "2026-12-22T01:00:00Z"}

    @staticmethod
    def commit(letter, hour=2):
        return {"event": "committed", "sha": letter * 40,
                "committer": {"date": f"2026-12-22T{hour:02d}:00:00Z"}}

    def test_count_distinct_prs_touching_the_same_file_after_ready(self):
        one = [self.ready, self.commit("a"), self.commit("a"), self.commit("b"),
               self.commit("c"), self.commit("d", hour=0)]
        rows = [{"number": 11, "timeline": one}, {"number": 12, "timeline": []},
                {"number": 13, "timeline": [*one, {"event": "head_ref_force_pushed"}]}]
        def api(*args):
            if "/timeline?" in args[-1]:
                return json.dumps([[self.ready, self.commit("e")]])
            if "c" * 40 in args[-1]:
                return json.dumps([{"parents": [{}, {}], "files": [{"filename": "shared.swift"}]}])
            page = "only-current" if "a" * 40 in args[-1] or "b" * 40 in args[-1] else "older"
            return json.dumps([{"parents": [{}], "files": [{"filename": page}]},
                               {"files": [{"filename": "shared.swift"}]}])
        with mock.patch.object(checkup, "gh", side_effect=api) as reader:
            text = checkup.rework_section(rows, [{"number": 9}])
        self.assertEqual(reader.call_count, 5)
        self.assertIn("#11 ×2", text)
        self.assertIn("#12、#13", text)
        self.assertIn("shared.swift`（2 个 PR）", text)
        self.assertIn("[#9]", text)
        self.assertNotIn("only-current", text)

    def test_incomplete_history_does_not_hide_delivery_gaps(self):
        row = {"number": 4, "head": "a" * 40, "gaps": ["map"], "full_review_run": None,
               "timeline": [self.ready, self.commit("a")]}
        with (mock.patch.object(checkup.delivery_evidence, "fetch_records", return_value=[row]),
             mock.patch.object(checkup, "gh", side_effect=OSError("private path"))):
            text = checkup.delivery_section([{"number": 4}])
        self.assertIn("没有验收映射", text)
        self.assertIn("未验证", text)
        self.assertNotIn("private path", text)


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
        self.assertIn("必要测试证据（7 个 PR 有缺口）", text)  # the replay holds no commits: unverified, not "none"
        self.assertIn("未验证 7", text)
        for n in (2, 3, 6, 7):
            self.assertIn(f"- [ ] #{n}（", text)
        text = text.split("## 必要测试证据")[0]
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
        body = checkup.issue_body({"x": 1}, 1, batch, None, [], delivery="\n## 交付证据缺口（0 个 PR）\n")
        self.assertIn("## 交付证据缺口", body)
        self.assertLess(body.index("## 交付证据缺口"), body.index("## 怎么做"))


if __name__ == "__main__":
    unittest.main()
