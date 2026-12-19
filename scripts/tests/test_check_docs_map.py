"""Tests for scripts/check_docs_map.py against throwaway git repositories."""
import importlib.util
import json
import os
import sys
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "check_docs_map.py"
_spec = importlib.util.spec_from_file_location("check_docs_map", SCRIPT)
docs_map = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(docs_map)

HEAD = "# Map\n\n## Documents\n\n| Document | Role | Code it describes | Kept true by |\n|---|---|---|---|\n"
ROWS = {
    "CLAUDE.md": "| [CLAUDE.md](../CLAUDE.md) | entry | | |",
    "AGENTS.md": "| [AGENTS.md](../AGENTS.md) | entry | | |",
    "map": "| [docs/DOCS_MAP.md](DOCS_MAP.md) | entry | | |",
    "arch": "| [docs/arch.md](arch.md) | architecture | `Sources/App/Inbox/` | |",
    "rule": "| [docs/rule.md](rule.md) | rule | | `scripts/check_rule.py` |",
}


class DocsMapTests(unittest.TestCase):
    def repo(self, rows=None, files=None, undescribed=""):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        subprocess.run(["git", "init", "-q", "."], cwd=root, check=True)
        rows = dict(ROWS, **(rows or {}))
        base = {
            "CLAUDE.md": "[agents](AGENTS.md)\n",
            "AGENTS.md": "[map](docs/DOCS_MAP.md)\n",
            "docs/arch.md": "# Arch\n",
            "docs/rule.md": "# Rule\n",
            "Sources/App/Inbox/Route.swift": "",
            "Sources/App/Inbox/Logic/Parse.swift": "",
            "scripts/check_rule.py": "",
            ".github/workflows/guard.yml": "run: python3 scripts/check_rule.py\n",
            "Tests/AppTests/RouteTests.swift": "",
            "docs/DOCS_MAP.md": HEAD + "\n".join(r for r in rows.values() if r) + "\n"
                                + ("\n## Undescribed code\n\n| Folder | Why |\n|---|---|\n" + undescribed
                                   if undescribed else ""),
        }
        base.update(files or {})
        for rel, text in base.items():
            if text is None:
                continue
            path = root / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8")
        subprocess.run(["git", "add", "-A"], cwd=root, check=True)
        return root

    def problems(self, **kw):
        return "\n".join(docs_map.find_problems(self.repo(**kw)))

    def test_valid_map_passes(self):
        self.assertEqual(self.problems(), "")

    def test_unlisted_document_fails(self):
        out = self.problems(files={"docs/extra.md": "# x\n"})
        self.assertIn("docs/extra.md: not in docs/DOCS_MAP.md", out)

    def test_listed_missing_document_fails(self):
        out = self.problems(rows={"gone": "| [docs/gone.md](gone.md) | guide | | |"})
        self.assertIn("docs/gone.md is not a tracked Markdown file", out)

    def test_unknown_role_fails(self):
        out = self.problems(rows={"arch": "| [docs/arch.md](arch.md) | roadmap | `Sources/App/Inbox/` | |"})
        self.assertIn("role 'roadmap' is not one of", out)

    def test_role_requirements(self):
        out = self.problems(rows={
            "arch": "| [docs/arch.md](arch.md) | architecture | | |",
            "rule": "| [docs/rule.md](rule.md) | rule | | |",
        }, undescribed="| `Sources/App/` | test |\n")
        self.assertIn("architecture document names the code it describes", out)
        self.assertIn("rule document names the checks that keep it true, or Checkup", out)

    def test_principle_describes_no_code(self):
        out = self.problems(rows={"rule": "| [docs/rule.md](rule.md) | principle | `Sources/App/Inbox/` | |"})
        self.assertIn("a principle document describes no code", out)

    def test_physics_needs_a_test_class(self):
        out = self.problems(rows={"rule": "| [docs/rule.md](rule.md) | physics | `Sources/App/Inbox/` | Checkup |"})
        self.assertIn("names at least one test (FooTests)", out)
        self.assertEqual(self.problems(rows={
            "rule": "| [docs/rule.md](rule.md) | physics | `Sources/App/Inbox/` | `RouteTests` |"}), "")

    def test_checks_must_exist_and_run(self):
        out = self.problems(rows={"rule": "| [docs/rule.md](rule.md) | rule | | `scripts/nope.py`, `MissingTests` |"},
                            files={"scripts/idle.py": ""})
        self.assertIn("check scripts/nope.py does not exist", out)
        self.assertIn("test MissingTests has no file", out)
        out = self.problems(rows={"rule": "| [docs/rule.md](rule.md) | rule | | `scripts/idle.py` |"},
                            files={"scripts/idle.py": ""})
        self.assertIn("scripts/idle.py is not run by any .github/workflows file", out)

    def test_code_path_must_exist(self):
        out = self.problems(rows={"arch": "| [docs/arch.md](arch.md) | architecture | `Sources/App/Inbox/`, `Sources/App/Gone.swift` | |"})
        self.assertIn("code path Sources/App/Gone.swift does not exist", out)

    def test_undescribed_source_folder_fails_until_listed(self):
        files = {"Sources/App/Library/Store.swift": ""}
        self.assertIn("Sources/App/Library/: no document describes this folder", self.problems(files=files))
        self.assertEqual(self.problems(files=files, undescribed="| `Sources/App/Library/` | small |\n"), "")

    def test_naming_a_file_describes_its_folder(self):
        files = {"Sources/App/Library/Store.swift": ""}
        rows = {"arch": "| [docs/arch.md](arch.md) | architecture | `Sources/App/Inbox/`, `Sources/App/Library/Store.swift` | |"}
        self.assertEqual(self.problems(files=files, rows=rows), "")

    def test_stale_undescribed_rows_fail(self):
        out = self.problems(undescribed="| `Sources/App/Inbox/` | old |\n| `Sources/App/Gone/` | old |\n")
        self.assertIn("undescribed folder Sources/App/Inbox/ is described by a document", out)
        self.assertIn("undescribed folder Sources/App/Gone/ holds no source files", out)

    def test_unreachable_document_fails(self):
        out = self.problems(files={"AGENTS.md": "no links\n"})
        self.assertIn("docs/arch.md: not reachable through links from CLAUDE.md or AGENTS.md", out)

    def test_duplicate_row_fails(self):
        out = self.problems(rows={"dup": ROWS["arch"]})
        self.assertIn("docs/arch.md is listed 2 times", out)

    # Pull request mode.

    def changes(self, changed, body=""):
        return "\n".join(docs_map.change_problems(self.repo(), changed, body))

    def test_change_to_described_code_needs_the_document(self):
        out = self.changes(["Sources/App/Inbox/Logic/Parse.swift"])
        self.assertIn("Doc unchanged: docs/arch.md - <why it is still true>", out)
        self.assertIn("changed: Sources/App/Inbox/Logic/Parse.swift", out)

    def test_updating_the_document_passes(self):
        self.assertEqual(self.changes(["Sources/App/Inbox/Route.swift", "docs/arch.md"]), "")

    def test_acknowledgement_with_reason_passes(self):
        body = "Fixes a typo.\n\n- Doc unchanged: `docs/arch.md` - only renames a local variable\n"
        self.assertEqual(self.changes(["Sources/App/Inbox/Route.swift"], body), "")

    def test_acknowledgement_needs_a_reason(self):
        out = self.changes(["Sources/App/Inbox/Route.swift"], "Doc unchanged: docs/arch.md - ok\n")
        self.assertIn("the reason needs a few words", out)

    def test_acknowledgement_inside_a_comment_does_not_count(self):
        body = "<!-- Doc unchanged: docs/arch.md - only renames a local variable -->\n"
        self.assertIn("docs/arch.md", self.changes(["Sources/App/Inbox/Route.swift"], body))

    def test_static_and_missing_inputs_cannot_claim_pr_coverage(self):
        root = self.repo()
        def run(*args):
            return subprocess.run([sys.executable, SCRIPT, "--root", root, *args], capture_output=True,
                                  text=True, env={k: v for k, v in os.environ.items()
                                                  if k not in ("GITHUB_EVENT_NAME", "PR_BODY")})
        static = run()
        self.assertEqual(static.returncode, 0)
        self.assertIn("PR unverified", static.stdout)
        for args in (("--changed", root / "CLAUDE.md"), ("--pr-body", root / "CLAUDE.md"),
                     ("--changed", root / "missing", "--pr-body", root / "CLAUDE.md")):
            failed = run(*args)
            self.assertEqual(failed.returncode, 2)
            self.assertIn("PR unverified", failed.stderr)

    def test_multiple_commits_match_ci_with_rename_delete_and_report_edits(self):
        root = self.repo()
        def commit():
            docs_map.git(root, "-c", "user.name=Test", "-c", "user.email=test@example.org",
                         "commit", "-qam", "fixture")
            return docs_map.git(root, "rev-parse", "HEAD").strip()
        base = commit()
        old, new = "Sources/App/Inbox/Route.swift", "Sources/Moved.swift"
        docs_map.git(root, "mv", old, new)
        commit()
        removed = "Tests/AppTests/RouteTests.swift"
        docs_map.git(root, "rm", removed)
        head = commit()
        # The target advanced independently. Its new files must not enter the PR.
        docs_map.git(root, "checkout", "-q", "--detach", base)
        (root / "CLAUDE.md").write_text("Target only")
        target = commit()
        docs_map.git(root, "checkout", "-q", "--detach", head)
        pages = [[{"filename": new, "status": "renamed", "previous_filename": old}],
                 [{"filename": removed, "status": "removed"}]]
        pr = {"number": 7, "head": {"sha": head}, "base": {"sha": target}, "changed_files": 2}
        event = root / "event.json"
        env = {"GITHUB_EVENT_NAME": "pull_request", "GITHUB_EVENT_PATH": str(event),
               "GITHUB_REPOSITORY": "test/project"}
        for reason in ("", "Doc unchanged: docs/arch.md -", "Doc unchanged: ../docs/arch.md - enough words here",
                       "Doc unchanged: docs/arch.md - only moved the file"):
            pr["body"] = f"Goal\n<!-- pr-bot:report:begin -->\n{reason}\n<!-- pr-bot:report:end -->"
            event.write_text(json.dumps({"pull_request": pr}))
            with mock.patch.object(docs_map, "gh_api", side_effect=[pr, pages, pr, pages]), mock.patch.dict(os.environ, env):
                local = docs_map.preflight(root, 7)
                self.assertEqual(local, docs_map.github_changed_files(root))
            self.assertEqual(set(local[0]), {old, new, removed})
            issues = docs_map.change_problems(root, *local)
            self.assertEqual(len(issues), 0 if "only moved" in reason else 1)
        for key, value in (("body", "edited"), ("head", {"sha": base}), ("base", {"sha": base})):
            with mock.patch.object(docs_map, "gh_api", side_effect=[pr, pages, {**pr, key: value}]):
                with self.assertRaisesRegex(ValueError, "changed"):
                    docs_map.preflight(root, 7)
        with mock.patch.object(docs_map, "gh_api", side_effect=[pr, [pages[0], [{"filename": "other"}]]]):
            with self.assertRaisesRegex(ValueError, "merge-base diff"):
                docs_map.preflight(root, 7)

    def test_partial_or_ambiguous_pages_are_unverified(self):
        pr = {"changed_files": 2, "body": "Goal"}
        first = [{"filename": "new"}]
        for pages in ([first], [first, first], [first, [{"status": "renamed", "filename": "moved"}]]):
            with self.assertRaises(ValueError):
                docs_map.pr_inputs(pr, pages)
        with self.assertRaisesRegex(ValueError, "body"):
            docs_map.pr_inputs({**pr, "body": None}, [first, [{"filename": "other"}]])

    def test_unrelated_change_passes(self):
        self.assertEqual(self.changes(["README.md", "Sources/Other/X.swift"]), "")


if __name__ == "__main__":
    unittest.main()
