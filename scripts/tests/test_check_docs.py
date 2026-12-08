"""Tests for scripts/check_docs.py against throwaway git repositories."""
import importlib.util
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "check_docs.py"
_spec = importlib.util.spec_from_file_location("check_docs", SCRIPT)
check_docs = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(check_docs)


class CheckDocsTests(unittest.TestCase):
    def run_guard(self, files: dict[str, str], exceptions: frozenset = frozenset()) -> str:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            subprocess.run(["git", "init", "-q", "."], cwd=root, check=True)
            base = {
                "Sources/SpinLabApp/Shared/UI/AppWorkspaceShell.swift": "",
                "Sources/SpinLabApp/Library/LibraryAssetService+SourceIngest.swift": "",
                "scripts/check_ui_rules.sh": "",
                "specs/01_PRODUCT_RULES.md": "# Rules\n",
            }
            base.update(files)
            for rel, text in base.items():
                path = root / rel
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text, encoding="utf-8")
            subprocess.run(["git", "add", "-A"], cwd=root, check=True)
            return "\n".join(check_docs.find_problems(root, set(exceptions)))

    def assertPasses(self, files):
        self.assertEqual(self.run_guard(files), "")

    def assertFailsWith(self, files, message, exceptions=frozenset()):
        self.assertIn(message, self.run_guard(files, exceptions))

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

    def test_current_repository_passes(self):
        root = SCRIPT.parents[1]
        self.assertEqual(check_docs.find_problems(root), [])


if __name__ == "__main__":
    unittest.main()
