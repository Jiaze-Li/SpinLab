"""Tests for scripts/check_pr_issue_link.py."""
import importlib.util
import os
import unittest
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "check_pr_issue_link.py"
_spec = importlib.util.spec_from_file_location("check_pr_issue_link", SCRIPT)
link = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(link)


class LinkedIssueTests(unittest.TestCase):
    def test_closing_and_reference_keywords_count(self):
        for body in ("Closes #12", "closes #12", "Fixes #12", "Resolved #12", "Refs #12",
                     "Ref #12", "Closes: #12", "Refs Jiaze-Li/SpinLab#12",
                     "Closes https://github.com/Jiaze-Li/SpinLab/issues/12",
                     "Before: ...\n\nAfter: ...\n\nCloses #12, refs #13"):
            with self.subTest(body=body):
                self.assertTrue(link.linked_issues(body))

    def test_no_link_fails(self):
        for body in (None, "", "Mentions #12 in passing.", "See issue 12.",
                     "Enclose #12", "Closes #", "Closes the gap #12 left",
                     "Refs https://github.com/Jiaze-Li/SpinLab/pull/12"):
            with self.subTest(body=body):
                self.assertEqual(link.linked_issues(body), [])

    def test_link_inside_html_comment_does_not_count(self):
        self.assertEqual(link.linked_issues("<!-- Closes #N: fill in -->\n<!-- Refs #12 -->"), [])
        self.assertTrue(link.linked_issues("<!-- template -->\nRefs #12"))

    def test_main_exit_codes(self):
        with mock.patch.dict(os.environ, {"PR_BODY": "Refs #5"}):
            self.assertEqual(link.main(), 0)
        with mock.patch.dict(os.environ, {"PR_BODY": "no issue"}):
            self.assertEqual(link.main(), 1)
        with mock.patch.dict(os.environ, {}, clear=True):
            self.assertEqual(link.main(), 1)


class WorkflowTests(unittest.TestCase):
    def test_docs_guard_runs_the_check_and_reruns_on_description_edits(self):
        workflow = (SCRIPT.parents[1] / ".github/workflows/docs-guard.yml").read_text(encoding="utf-8")
        self.assertIn("python3 scripts/check_pr_issue_link.py", workflow)
        self.assertIn("PR_BODY: ${{ github.event.pull_request.body }}", workflow)
        self.assertIn("edited", workflow)
        self.assertIn("scripts/tests/test_check_pr_issue_link.py", workflow)


if __name__ == "__main__":
    unittest.main()
