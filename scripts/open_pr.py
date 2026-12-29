#!/usr/bin/env python3
"""Opens a Draft pull request, but only with a description that GitHub's checks will accept.

It runs the description checks of Docs Guard and Version Guard on the committed branch and the description file, and
prints everything that is missing at once. The rules stay in those checks.

Usage: python3 scripts/open_pr.py --title TITLE --body-file FILE [--label LABEL]... [--check]
       --check  only look, for a description that is still being written or edited
"""
from __future__ import annotations

import argparse
import os
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout.strip()


def commands(changed: Path, body: Path, base: str = "origin/main") -> dict[str, list[str]]:
    """What the workflows docs-guard.yml and version-guard.yml ask of a description."""
    return {
        "Issue": [sys.executable, "scripts/check_pr_issue_link.py"],
        "Version": ["./scripts/check_version_bump.sh", base],
        "Skipped full Swift run": [sys.executable, "scripts/delivery_checks", "--check-note"],
        "Documents": [sys.executable, "scripts/check_docs_map.py", "--changed", str(changed), "--pr-body", str(body)],
    }


def missing(body: Path, labels: list[str]) -> list[str]:
    """The answers of the checks that do not pass."""
    base = git("merge-base", "origin/main", "HEAD")
    env = {**os.environ, "PR_BODY": body.read_text(encoding="utf-8"), "PR_LABELS": ",".join(labels)}
    failed = []
    with tempfile.TemporaryDirectory() as folder:
        changed = Path(folder) / "changed"
        changed.write_text(git("diff", "--no-renames", "--name-only", "-z", base, "HEAD").replace("\0", "\n"), encoding="utf-8")
        for name, command in commands(changed, body.resolve(), base).items():
            done = subprocess.run(command, cwd=ROOT, env=env, capture_output=True, text=True)
            if done.returncode:
                failed.append(f"== {name}\n{(done.stdout + done.stderr).strip()}")
    return failed


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--title", required=True)
    parser.add_argument("--body-file", type=Path, required=True)
    parser.add_argument("--label", action="append", default=[])
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args(argv)
    failed = missing(args.body_file, args.label)
    if git("status", "--porcelain", "--untracked-files=no"):
        failed.append("== Commit\nUncommitted changes: the checks above read committed files only.")
    if failed:
        print("\n\n".join(failed) + "\n\nNo pull request opened. Fix the description or the branch and start this again.")
        return 1
    if args.check:
        print("The description passes GitHub's checks.")
        return 0
    branch, head = git("branch", "--show-current"), git("rev-parse", "HEAD")
    if not git("ls-remote", "origin", f"refs/heads/{branch}").startswith(head):
        print(f"No pull request opened. Push {branch} first.")
        return 1
    labels = [part for label in args.label for part in ("--label", label)]
    return subprocess.run(["gh", "pr", "create", "--draft", "--head", branch, "--title", args.title,
                           "--body-file", str(args.body_file.resolve()), *labels], cwd=ROOT).returncode


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, subprocess.CalledProcessError) as error:
        print(f"No pull request opened: {getattr(error, 'stderr', None) or error}", file=sys.stderr)
        sys.exit(2)
