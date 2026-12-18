"""Roadmap guard: every open issue is either on the roadmap issue or labelled tech-debt.

AGENTS.md ("Feature and architecture work") says a new task goes into the pinned roadmap issue.
This script makes that a machine check instead of something to remember:

- an open issue that the roadmap body does not mention (and that is not
  labelled ``tech-debt``, which the roadmap covers through one label link, or
  ``architecture-checkup``, opened automatically by scripts/architecture_checkup.py)
  gets the ``未排期`` (UNSCHEDULED) label and, once, a comment explaining why;
- an issue that has the label but is now on the roadmap loses it.

Run by .github/workflows/roadmap-guard.yml on issue changes and daily.
Usage: python3 scripts/check_roadmap.py [--dry-run]   (needs `gh` and GH_REPO)
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys

ROADMAP_ISSUE = int(os.environ.get("ROADMAP_ISSUE", "323"))
EXEMPT_LABELS = {"tech-debt", "architecture-checkup"}
UNSCHEDULED = "未排期"
MARKER = "<!-- roadmap-guard -->"
COMMENT = (
    f"{MARKER}\n这个 issue 还没有写进路线图 #{ROADMAP_ISSUE}。"
    f"请在路线图里按顺序加上它（技术债改打 `tech-debt` 标签）；加上后 `{UNSCHEDULED}` 标签会自动去掉。"
)


def referenced(body: str) -> set[int]:
    return {int(n) for n in re.findall(r"#(\d+)", body or "")}


def plan(roadmap_body: str, issues: list[dict]) -> tuple[list[int], list[int]]:
    """Return (issues to flag, issues to unflag). `issues` are open issues with
    `number` and `labels` (a list of label names)."""
    listed = referenced(roadmap_body)
    flag, unflag = [], []
    for issue in issues:
        number, labels = issue["number"], set(issue["labels"])
        if number == ROADMAP_ISSUE:
            continue
        missing = number not in listed and not (labels & EXEMPT_LABELS)
        if missing and UNSCHEDULED not in labels:
            flag.append(number)
        elif not missing and UNSCHEDULED in labels:
            unflag.append(number)
    return sorted(flag), sorted(unflag)


def gh(*args: str) -> str:
    return subprocess.run(["gh", *args], check=True, capture_output=True, text=True).stdout


def main() -> int:
    dry = "--dry-run" in sys.argv
    roadmap = json.loads(gh("issue", "view", str(ROADMAP_ISSUE), "--json", "body"))["body"]
    raw = json.loads(gh("issue", "list", "--state", "open", "--limit", "1000", "--json", "number,labels"))
    issues = [{"number": i["number"], "labels": [l["name"] for l in i["labels"]]} for i in raw]
    flag, unflag = plan(roadmap, issues)
    print(f"flag: {flag or 'none'}; unflag: {unflag or 'none'}")
    if dry:
        return 0
    if flag:
        gh("label", "create", UNSCHEDULED, "--force", "--color", "D93F0B",
           "--description", f"Open issue not yet on roadmap #{ROADMAP_ISSUE}")
    for number in flag:
        gh("issue", "edit", str(number), "--add-label", UNSCHEDULED)
        comments = json.loads(gh("issue", "view", str(number), "--json", "comments"))["comments"]
        if not any(MARKER in c["body"] for c in comments):
            gh("issue", "comment", str(number), "--body", COMMENT)
    for number in unflag:
        gh("issue", "edit", str(number), "--remove-label", UNSCHEDULED)
    return 0


if __name__ == "__main__":
    sys.exit(main())
