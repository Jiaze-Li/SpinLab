"""scripts/open_pr.py: a pull request opens only when GitHub's description checks will accept it."""
import contextlib
import io
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import open_pr as mod  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
RUN = subprocess.run


class OpenPrTests(unittest.TestCase):
    def open(self, body, *args, changed="scripts/research_e2e.py", pushed=True):
        """The real checks on a change to a described file. Only git's answers and gh are stood in."""
        self.created = None

        def git(*command):
            if command[0] == "diff":
                return changed + "\0"
            return {"merge-base": "HEAD", "status": "", "rev-parse": "a" * 40, "branch": "x",
                    "ls-remote": ("a" if pushed else "b") * 40 + "\trefs/heads/x"}[command[0]]

        def run(command, **kwargs):
            if command[0] == "gh":
                self.created = command
                return subprocess.CompletedProcess(command, 0)
            if "--check-note" in command:  # reads the real branch
                return subprocess.CompletedProcess(command, 0, "", "")
            return RUN(command, **kwargs)

        out = io.StringIO()
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(mod, "git", git), \
             mock.patch.object(mod.subprocess, "run", run), contextlib.redirect_stdout(out):
            path = Path(tmp) / "body.md"
            path.write_text(body)
            code = mod.main(["--title", "T", "--body-file", str(path), *args])
        return code, out.getvalue()

    GOOD = "Closes #1\n\nDoc unchanged: docs/architecture/publish/RESEARCH_TOPIC_SYNC.md - only prints one more line\n"

    def test_everything_missing_is_named_at_once_and_nothing_opens(self):
        code, out = self.open("Some words")
        self.assertEqual(code, 1)
        self.assertIsNone(self.created)
        for text in ("Closes #N", "Version: patch", "Doc unchanged: docs/architecture/publish/RESEARCH_TOPIC_SYNC.md"):
            self.assertIn(text, out)

    def test_a_complete_description_opens_a_draft(self):
        code, out = self.open(self.GOOD, "--label", "no-release")
        self.assertEqual(code, 0, out)
        self.assertIn("--draft", self.created)
        self.assertEqual(self.created[self.created.index("--label") + 1], "no-release")

    def test_check_opens_nothing(self):
        self.assertEqual(self.open(self.GOOD, "--label", "no-release", "--check")[0], 0)
        self.assertIsNone(self.created)

    def test_an_unpushed_commit_opens_nothing(self):
        code, out = self.open(self.GOOD, "--label", "no-release", pushed=False)
        self.assertEqual(code, 1)
        self.assertIn("Push", out)
        self.assertIsNone(self.created)

    def test_the_checks_are_those_that_github_runs(self):
        """A description check that is added to the workflows must be added here too."""
        workflows = "".join((ROOT / f".github/workflows/{n}.yml").read_text() for n in ("docs-guard", "version-guard"))
        for command in mod.commands(Path("changed"), Path("body")).values():
            script = next(part for part in command if "scripts/" in part)
            self.assertIn(script, workflows)
        self.assertEqual(workflows.count("PR_BODY:"), 3)


if __name__ == "__main__":
    unittest.main()
