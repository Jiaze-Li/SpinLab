"""scripts/ci_needs_build.sh: which changes may skip the macOS jobs."""
import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
VERSION = "Sources/SpinLabCore/AppVersion.swift"


def version_file(version, extra=""):
    return f'package enum AppVersion {{\n    package static let library = "{version}"\n{extra}}}\n'


class CINeedsBuildTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = pathlib.Path(folder.name)
        self.git("init", "-q")
        (self.root / "scripts").mkdir()
        for name in ("ci_needs_build.sh", "delivery_checks"):
            shutil.copy(ROOT / "scripts" / name, self.root / "scripts" / name)
        self.write({VERSION: version_file("v1.2.3"), "Sources/App/A.swift": "a\n", "docs/old.md": "a\n"})
        self.base = self.commit()

    def git(self, *args):
        return subprocess.run(
            ["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", *args],
            cwd=self.root, check=True, capture_output=True, text=True).stdout.strip()

    def write(self, files):
        for path, text in files.items():
            target = self.root / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(text)

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", "c")
        return self.git("rev-parse", "HEAD")

    def decide(self, base, head):
        return subprocess.run(["bash", "scripts/ci_needs_build.sh", base, head], cwd=self.root,
                              check=True, capture_output=True, text=True).stdout.strip()

    def after(self, files):
        self.write(files)
        return self.decide(self.base, self.commit())

    def test_unused_code_uses_the_test_merge_parent_even_after_main_changes(self):
        # Run the workflow up to the actual scan, with a newer main and a PR
        # that replaced the checker and both lists. Neither should be trusted.
        files = ("check_unused_code.py", "unused_code_baseline.json", "unused_code_allowlist.json")
        self.git("remote", "add", "origin", self.root.as_uri())
        self.git("checkout", "-B", "main")
        for version in ("base", "pr", "new-main"):
            if version == "pr":
                self.git("checkout", "-b", "topic")
            if version == "new-main":
                self.git("checkout", "main")
            self.write({"scripts/" + name: version + name for name in files})
            self.commit()
        self.git("checkout", "--detach", "main^")
        self.git("merge", "--no-ff", "-m", "test merge", "topic")
        workflow = (ROOT / ".github/workflows/controls-contract-guard.yml").read_text()
        step = workflow.split("- name: Unused code only shrinks", 1)[1].split("run: |", 1)[1]
        script = step.split("python3 -u scripts/test_machine_guard.py", 1)[0]
        script += 'printf "%s\\n" "$guard" "${args[@]}"'
        paths = subprocess.run(["bash", "-ec", script.replace("${{ github.event_name }}", "pull_request")],
                               cwd=self.root, env=dict(os.environ, RUNNER_TEMP=str(self.root)),
                               check=True, text=True, capture_output=True).stdout.splitlines()
        self.assertEqual(paths[1::2], ["--base-baseline", "--base-allowlist"])
        self.assertEqual([pathlib.Path(path).read_text() for path in paths[::2]],
                         ["base" + name for name in files])

    def test_ui_baseline_can_be_introduced_but_a_missing_parent_fails(self):
        workflow = (ROOT / ".github/workflows/ui-rules-guard.yml").read_text()
        step = workflow.rsplit("run: |", 1)[1].split("./scripts/check_ui_rules.sh", 1)[0]
        script = step.replace("${{ github.event_name }}", "pull_request") + 'echo "${#args[@]}"'
        def run():
            return subprocess.run(["bash", "-ec", script], cwd=self.root, capture_output=True,
                                  env=dict(os.environ, RUNNER_TEMP=str(self.root)), text=True)
        self.assertNotEqual(run().returncode, 0)
        self.write({"scripts/ui_rules_baseline.json": "first"})
        self.commit()
        self.assertEqual(run().stdout.strip(), "0")
        self.write({"scripts/ui_rules_baseline.json": "raised"})
        self.commit()
        self.assertEqual(run().stdout.strip(), "2")
        self.assertEqual((self.root / "base_baseline.json").read_text(), "first")

    def test_documentation_skips(self):
        self.assertEqual(self.after({
            "docs/a.json": "1", "specs/04.md": "x", "AGENTS.md": "x", "scripts/gui_validation/README.md": "x"}), "false")

    def test_version_number_alone_skips(self):
        self.assertEqual(self.after({VERSION: version_file("v1.3.0")}), "false")

    def test_version_file_with_another_change_builds(self):
        self.assertEqual(self.after({VERSION: version_file("v1.3.0", "    static let x = 1\n")}), "true")

    def test_anything_else_builds(self):
        for path in ("Sources/App/A.swift", "Sources/App/note.md", "Tests/T/README.md", "Resources/a.md",
                     "Package.swift", "scripts/check_unused_code.py", ".github/workflows/controls-contract-guard.yml"):
            with self.subTest(path=path):
                self.write({path: "changed\n", "docs/new.md": path})
                head = self.commit()
                self.assertEqual(self.decide(f"{head}^", head), "true")

    def test_code_moved_into_docs_builds(self):
        (self.root / "docs").mkdir(exist_ok=True)
        self.git("mv", "Sources/App/A.swift", "docs/A.md")
        self.assertEqual(self.decide(self.base, self.commit()), "true")

    def test_no_change_or_unknown_commit_builds(self):
        self.assertEqual(self.decide(self.base, self.base), "true")
        self.assertEqual(self.decide("0" * 40, self.base), "true")


class RequiredCheckTests(unittest.TestCase):
    """The script of the last job of controls-contract-guard.yml, run as the workflow runs it."""

    def verdict(self, event="pull_request", draft="false", needs_build="true", changes="success",
                checks="success", golden="skipped"):
        workflow = (ROOT / ".github/workflows/controls-contract-guard.yml").read_text()
        script = workflow.rsplit("        run: |\n", 1)[1]
        env = dict(os.environ, EVENT=event, DRAFT=draft, NEEDS_BUILD=needs_build, CHANGES=changes,
                   CHECKS=checks, GOLDEN=golden)
        return subprocess.run(["bash", "-e", "-c", script], env=env, capture_output=True).returncode == 0

    def test_only_a_needed_and_passed_or_an_unneeded_mac_job_passes(self):
        self.assertTrue(self.verdict())
        for bad in ("failure", "cancelled", "skipped"):
            self.assertFalse(self.verdict(checks=bad), bad)
            self.assertFalse(self.verdict(changes=bad), bad)
        self.assertFalse(self.verdict(needs_build="", changes="failure", checks="skipped"))
        self.assertTrue(self.verdict(needs_build="false", checks="skipped"))
        self.assertTrue(self.verdict(draft="true", checks="skipped"))
        self.assertTrue(self.verdict(event="push"))
        for event in ("schedule", "workflow_dispatch"):
            self.assertTrue(self.verdict(event=event, golden="success"))
            for bad in ("failure", "cancelled", "skipped"):
                self.assertFalse(self.verdict(event=event, golden=bad), bad)

    def test_a_draft_never_reports_under_the_required_name(self):
        workflow = (ROOT / ".github/workflows/controls-contract-guard.yml").read_text()
        self.assertIn("types: [opened, synchronize, reopened, ready_for_review]", workflow)
        name = workflow.split("  controls-contract:\n", 1)[1].splitlines()[0]
        self.assertRegex(name, r"pull_request\.draft && '[^']*\(Draft.*' \|\| 'Controls Contract' }}$")


if __name__ == "__main__":
    unittest.main()
