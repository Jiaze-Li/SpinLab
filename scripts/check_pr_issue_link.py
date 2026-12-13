#!/usr/bin/env python3
"""Fail a pull request whose description names no issue.

AGENTS.md: a PR that finishes an issue says ``Closes #N`` (GitHub closes the
issue on merge); a PR that is only part of one says ``Refs #N``. Without a
check, a forgotten line leaves finished issues open (2026-12-13: many stale
issues found). ``Fixes``/``Resolves`` and full issue links also count. Text
inside HTML comments does not, so a template placeholder cannot pass.

Run by the Docs Guard workflow on every PR, with the description in PR_BODY.
Usage: PR_BODY="..." python3 scripts/check_pr_issue_link.py
"""
from __future__ import annotations

import os
import re
import sys

KEYWORD = r"(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?|refs?)"
TARGET = (r"(?:[\w.-]+/[\w.-]+)?#\d+"
          r"|https://github\.com/[\w.-]+/[\w.-]+/issues/\d+")
LINK = re.compile(rf"\b{KEYWORD}\b:?[ \t]+(?:{TARGET})", re.IGNORECASE)
COMMENT = re.compile(r"<!--.*?-->", re.DOTALL)

HELP = """PR description names no issue.
Add one line to the description (editing it re-runs this check):
  Closes #N   when this PR finishes issue N (GitHub closes it on merge)
  Refs #N     when this PR is only part of issue N
Work that has no issue yet gets one first (AGENTS.md, "Feature and architecture work")."""


def linked_issues(body: str | None) -> list[str]:
    text = COMMENT.sub("", body or "")
    return [match.group(0) for match in LINK.finditer(text)]


def main() -> int:
    links = linked_issues(os.environ.get("PR_BODY"))
    if not links:
        print(HELP)
        return 1
    print("PR issue link: " + ", ".join(links))
    return 0


if __name__ == "__main__":
    sys.exit(main())
