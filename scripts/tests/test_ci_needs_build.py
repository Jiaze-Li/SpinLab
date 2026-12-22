"""scripts/ci_needs_build.sh: which changes may skip the macOS jobs."""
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


if __name__ == "__main__":
    unittest.main()
