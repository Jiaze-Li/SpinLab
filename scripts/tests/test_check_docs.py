"""Tests for scripts/check_docs.py against throwaway git repositories."""
import importlib.util
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "check_docs.py"
_spec = importlib.util.spec_from_file_location("check_docs", SCRIPT)
check_docs = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(check_docs)


RULES_HEAD = (
    "# Architecture\n\n## Architecture Rules\n\n"
    + "".join(f"{n}. Rule {n}.\n" for n in range(1, 8))
    + "\n| ID | Status | How it is kept |\n|---|---|---|\n"
)
CHECKUP_ROWS = "".join(f"| {n} | Checkup | Looked at by the checkup |\n" for n in range(2, 8))


def rules_index(first_row="| 1 | Enforced | `scripts/check_ui_rules.sh` |", rest=CHECKUP_ROWS):
    return RULES_HEAD + first_row + "\n" + rest + "\n## Next\n"


class CheckDocsTests(unittest.TestCase):
    def run_guard(self, files: dict[str, str], exceptions: frozenset = frozenset(),
                  issues: dict[int, str] | None = None,
                  owners: dict[str, int | None] | None = None) -> str:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            subprocess.run(["git", "init", "-q", "."], cwd=root, check=True)
            base = {
                "Sources/SpinLabApp/Shared/UI/AppWorkspaceShell.swift": "",
                "Sources/SpinLabApp/Library/LibraryAssetService+SourceIngest.swift": "",
                "scripts/check_ui_rules.sh": "",
                "specs/01_PRODUCT_RULES.md": "# Rules\n",
                "Tests/SpinLabAppTests/ControlsSurfaceLayoutTests.swift": "",
                "scripts/check_unused.sh": "",
                ".github/workflows/guard.yml": (
                    "run: ./scripts/check_ui_rules.sh\n"
                    "run: swift test --filter ControlsSurfaceLayoutTests\n"
                ),
                "docs/architecture/INDEX.md": rules_index(),
            }
            base.update(files)
            for rel, text in base.items():
                path = root / rel
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text, encoding="utf-8")
            subprocess.run(["git", "add", "-A"], cwd=root, check=True)
            lookup = None if issues is None else (lambda n: issues.get(n, "missing"))
            return "\n".join(check_docs.find_problems(root, set(exceptions), lookup, owners or {}))

    def assertPasses(self, files):
        self.assertEqual(self.run_guard(files), "")

    def assertFailsWith(self, files, message, exceptions=frozenset(), issues=None, owners=None):
        self.assertIn(message, self.run_guard(files, exceptions, issues, owners))

    def index(self, first_row, rest=CHECKUP_ROWS):
        return {"docs/architecture/INDEX.md": rules_index(first_row, rest)}

    def test_valid_docs_pass(self):
        self.assertPasses({
            "AGENTS.md": (
                "See [rules](specs/01_PRODUCT_RULES.md#build), "
                "[web](https://example.com), `Sources/SpinLabApp/Shared/UI/AppWorkspaceShell.swift`, "
                "`Shared/UI/AppWorkspaceShell.swift`, `./scripts/check_ui_rules.sh`, "
                "`SourceIngest.swift:12`, `Sources/SpinLabApp/Features/<Name>View.swift`, "
                "`SplitWidthState`.\n"
                "```\n[ignored](missing.md) `Sources/Gone.swift`\n```\n"
            ),
        })

    def test_progress_note_fails(self):
        for text, note in [("Owned by the runtime (Gate 7.3).\n", "Gate 7.3"),
                           ("Phase 5F will extract this.\n", "Phase 5F"),
                           ("Added (v7.1.0).\n", "(v7.1.0)"),
                           ("Since v7.2 the plot is shared.\n", "Since v7.2")]:
            with self.subTest(text=text):
                self.assertFailsWith({"docs/README.md": text}, f'progress note "{note}"')

    def test_progress_note_allowed_in_history_and_code(self):
        self.assertPasses({
            "docs/HISTORY.md": "Gate 7.3 moved search state (v7.1.0).\n",
            "docs/README.md": "```\nPhase 5F\n```\nThe signal phase 2ω is measured. Pre-v4.1.3 packs load.\n",
        })

    def test_broken_link_fails(self):
        self.assertFailsWith({"docs/README.md": "[x](missing.md)\n"}, "broken link: missing.md")

    def test_link_outside_repository_fails(self):
        self.assertFailsWith({"README.md": "[web](../Sibling/app.js)\n"},
                             "link leaves the repository: ../Sibling/app.js")

    def test_missing_full_path_fails(self):
        self.assertFailsWith({"docs/README.md": "`Sources/SpinLabApp/Gone.swift`\n"},
                             "missing path: Sources/SpinLabApp/Gone.swift")

    def test_annotated_or_command_path_is_still_checked(self):
        self.assertFailsWith({"docs/README.md": "`Sources/SpinLabApp/Gone.swift (removed)`\n"},
                             "missing path: Sources/SpinLabApp/Gone.swift")
        self.assertFailsWith({"docs/README.md": "run `python3 scripts/gone.py --fast`\n"},
                             "missing path: scripts/gone.py")
        self.assertPasses({"docs/README.md": "run `./scripts/check_ui_rules.sh --update-baseline`\n"})

    def test_missing_partial_path_fails(self):
        self.assertFailsWith({"docs/README.md": "`UI/AppColumnShell.swift`\n"},
                             "missing file: UI/AppColumnShell.swift")

    def test_markdown_outside_allowed_locations_fails(self):
        self.assertFailsWith({"Sources/SpinLabApp/NOTES.md": "notes\n"}, "Markdown not allowed here")

    def test_task_material_fails_even_in_allowed_folder(self):
        self.assertFailsWith({"docs/architecture/brief-12-new-task.md": "brief\n"},
                             "Markdown not allowed here")
        self.assertFailsWith({"docs/handoff-2026.md": "handoff\n"}, "Markdown not allowed here")

    def test_single_star_does_not_cross_folders(self):
        self.assertFailsWith({"docs/agent-notes/2026/meeting.md": "x\n"}, "Markdown not allowed here")
        self.assertFailsWith({"specs/old/rules.md": "x\n"}, "Markdown not allowed here")
        self.assertPasses({"docs/architecture/workbench/workflows/ahe/ASSEMBLY.md": "x\n"})

    def test_plural_and_folder_task_material_fails(self):
        self.assertFailsWith({"docs/plans.md": "x\n"}, "Markdown not allowed here")
        self.assertFailsWith({"docs/architecture/briefs/task.md": "x\n"}, "Markdown not allowed here")

    def test_exception_allows_listed_file_and_reports_when_gone(self):
        listed = "docs/architecture/workbench/OLD_AUDIT.md"
        self.assertEqual(self.run_guard({listed: "old\n"}, frozenset({listed})), "")
        self.assertFailsWith({}, "listed in GRANDFATHERED but gone", frozenset({listed}))

    def test_rules_with_real_checks_and_open_issue_pass(self):
        files = self.index("| 1a | Enforced | `scripts/check_ui_rules.sh`, `ControlsSurfaceLayoutTests` |\n"
                           "| 1b | Planned #12 | Done when it runs in CI |")
        self.assertEqual(self.run_guard(files, issues={12: "open"}), "")

    def test_enforced_check_that_does_not_exist_fails(self):
        self.assertFailsWith(self.index("| 1 | Enforced | `scripts/check_gone.sh` |"),
                             "Enforced check scripts/check_gone.sh does not exist")
        self.assertFailsWith(self.index("| 1 | Enforced | `GoneLayoutTests` |"),
                             "Enforced check GoneLayoutTests does not exist")

    def test_enforced_check_not_run_by_ci_fails(self):
        self.assertFailsWith(self.index("| 1 | Enforced | `scripts/check_unused.sh` |"),
                             "Enforced check scripts/check_unused.sh is not run by any .github/workflows file")

    def test_enforced_without_named_check_fails(self):
        self.assertFailsWith(self.index("| 1 | Enforced | the UI rules script |"),
                             "Enforced names no check in backticks")
        self.assertFailsWith(self.index("| 1 | Enforced | `LibrarySampleEditService` |"),
                             "is not a script under scripts/ or a Swift test class")

    def test_planned_issue_closed_or_missing_fails(self):
        files = self.index("| 1 | Planned #12 | Done when it runs in CI |")
        self.assertFailsWith(files, "Planned issue #12 is closed", issues={12: "closed"})
        self.assertFailsWith(files, "Planned issue #12 is missing", issues={})
        self.assertFailsWith(files, "Planned issue #12 is pull request", issues={12: "pull request"})

    def test_status_must_be_exactly_one(self):
        self.assertFailsWith(self.index("| 1 | Enforced, Planned #12 | `scripts/check_ui_rules.sh` |"),
                             "status must be exactly one of")
        self.assertFailsWith(self.index("| 1 |  | `scripts/check_ui_rules.sh` |"),
                             "status must be exactly one of")
        self.assertFailsWith(self.index("| 1 | Checkup |  |"), "say how the rule is kept")

    def test_every_rule_needs_a_row_and_the_list_has_seven(self):
        self.assertFailsWith(self.index("| 1 | Checkup | x |", CHECKUP_ROWS.replace("| 5 |", "| 9 |")),
                             "rule 5 has no status row")
        self.assertFailsWith(self.index("| 1 | Checkup | x |", CHECKUP_ROWS.replace("| 5 |", "| 9 |")),
                             "row ID '9' does not name rule 1-7")
        broken = {"docs/architecture/INDEX.md": rules_index().replace("7. Rule 7.\n", "")}
        self.assertFailsWith(broken, "the rule list must be numbered 1-7")
        self.assertFailsWith({"docs/architecture/INDEX.md": "# Architecture\n"},
                             "no '## Architecture Rules' section")

    def test_area_rules_are_checked_and_capped(self):
        area = "## Area Rules\n\n| ID | Status | How it is kept |\n|---|---|---|\n"
        self.assertFailsWith({"docs/architecture/inbox/INDEX.md": area + "| I1 | Enforced | `scripts/gone.sh` |\n"},
                             "docs/architecture/inbox/INDEX.md: rule I1: Enforced check scripts/gone.sh does not exist")
        six = "".join(f"| I{n} | Checkup | x |\n" for n in range(6))
        self.assertFailsWith({"docs/architecture/inbox/INDEX.md": area + six}, "6 area rules; keep at most 5")

    def test_rules_stay_on_one_page(self):
        many = "".join(f"| 1{chr(97 + n)} | Checkup | x |\n" for n in range(25))
        self.assertFailsWith(self.index("| 1 | Checkup | x |", CHECKUP_ROWS + many),
                             "rows; keep them to one page")

    def test_unreachable_github_fails_in_ci_and_is_skipped_offline(self):
        down = mock.patch.object(check_docs, "github_issue_state", side_effect=RuntimeError("offline"))
        with down, mock.patch.dict("os.environ", {"GITHUB_ACTIONS": "true"}):
            with self.assertRaises(SystemExit):
                check_docs.issue_lookup_for_run()(12)
        with down, mock.patch.dict("os.environ", {"GITHUB_ACTIONS": ""}):
            self.assertEqual(check_docs.issue_lookup_for_run()(12), "unchecked")
        files = self.index("| 1 | Planned #12 | Done when it runs in CI |")
        self.assertEqual(self.run_guard(files, issues={12: "unchecked"}), "")

    def test_transient_api_failure_is_retried(self):
        fail = mock.Mock(returncode=1, stdout="", stderr="HTTP 403: API rate limit exceeded")
        ok = mock.Mock(returncode=0, stdout='{"state": "open"}', stderr="")
        with mock.patch.object(check_docs.subprocess, "run", side_effect=[fail, ok]), \
                mock.patch.object(check_docs.time, "sleep"):
            self.assertEqual(check_docs.github_issue_state(12, retry_delays=(1,)), "open")
        with mock.patch.object(check_docs.subprocess, "run", return_value=fail), \
                mock.patch.object(check_docs.time, "sleep"):
            with self.assertRaises(RuntimeError):
                check_docs.github_issue_state(12, retry_delays=(1,))

    def test_baseline_with_open_owner_passes(self):
        files = {"scripts/x_baseline.json": '{"a": 2}', "scripts/empty_baseline.json": "{}"}
        owners = {"scripts/x_baseline.json": 12, "scripts/empty_baseline.json": None}
        self.assertEqual(self.run_guard(files, issues={12: "open"}, owners=owners), "")
        self.assertEqual(self.run_guard(files, issues={12: "unchecked"}, owners=owners), "")

    def test_unlisted_baseline_file_fails(self):
        self.assertFailsWith({"scripts/new_rule_baseline.json": "{}"},
                             "scripts/new_rule_baseline.json: baseline not listed in BASELINE_OWNERS")

    def test_listed_baseline_that_is_gone_fails(self):
        self.assertFailsWith({}, "listed in BASELINE_OWNERS but gone",
                             owners={"scripts/gone_baseline.json": 12})

    def test_non_empty_baseline_needs_an_open_owner(self):
        files = {"scripts/x_baseline.json": '{"rows": [{"a": 1}, {"b": 2}]}'}
        owned = {"scripts/x_baseline.json": 12}
        self.assertFailsWith(files, "2 baseline entries but owner issue #12 is closed",
                             issues={12: "closed"}, owners=owned)
        self.assertFailsWith(files, "owner issue #12 is missing", issues={}, owners=owned)
        self.assertFailsWith(files, "2 baseline entries but no owner issue",
                             owners={"scripts/x_baseline.json": None})

    def test_grandfathered_list_is_a_baseline(self):
        listed = "docs/architecture/workbench/OLD_AUDIT.md"
        owners = {check_docs.GRANDFATHERED_KEY: 12}
        self.assertFailsWith({listed: "old\n"}, "GRANDFATHERED: 1 baseline entries but owner issue #12 is closed",
                             frozenset({listed}), {12: "closed"}, owners)
        self.assertEqual(self.run_guard({}, issues={12: "closed"}, owners=owners), "")

    def test_single_plot_spec_authority(self):
        for bad in ("specs/07_PLOT_STANDARD.md", "docs/WEB_PLOT_RULES.md", "docs/FIGURE_STYLE.md"):
            with self.subTest(path=bad):
                self.assertFailsWith({bad: "# Second plot doc\n"}, "single plot spec authority")
        self.assertPasses({
            "specs/05_PLOT_RULES.md": "# Plot Rules\n",
            "specs/06_WORKBENCH_CONTROLS_UI.md": "# Controls\n",
            "docs/architecture/workbench/PLOT_DISPLAY_SPEC.md": "# Impl\n",
            "docs/architecture/workbench/modules/PLOT_SYSTEM.md": "# System\n",
        })

    def test_every_real_baseline_is_listed(self):
        root = SCRIPT.parents[1]
        files = check_docs.tracked(root)
        problems = check_docs.baseline_problems(root, files, check_docs.GRANDFATHERED,
                                                check_docs.BASELINE_OWNERS, None)
        self.assertEqual(problems, [])
        self.assertTrue(any(check_docs.BASELINE_FILE.match(f) for f in files))

    def test_current_repository_passes(self):
        root = SCRIPT.parents[1]
        self.assertEqual(check_docs.find_problems(root), [])


if __name__ == "__main__":
    unittest.main()
