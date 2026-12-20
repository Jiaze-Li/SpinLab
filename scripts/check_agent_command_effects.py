#!/usr/bin/env python3
"""Fail when an agent command is missing from the effects table agents read (#705).

The table in docs/SCIENCE_OPERATIONS.md (section Boundaries) lists what every `--inbox-agent` command does. The
commands themselves are read from the code: the top-level commands in the synopsis of AGENT_CLI.md and every
`guard [...].contains(action)` action list in Sources/. Each command, or command plus action, must appear in the table
as a backticked name such as `preview` or `topics save`.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GUIDE = ROOT / "docs" / "SCIENCE_OPERATIONS.md"
CLI_DOC = ROOT / "docs" / "architecture" / "inbox" / "AGENT_CLI.md"
SOURCES = ROOT / "Sources"

ACTION_GUARD = re.compile(
    r'guard \[([^\]]*)\]\.contains\(action\) else \{\s*throw AppError\.validation\(\(action\.isEmpty \? "([\w-]+) needs an action"'
)


def top_level_commands(cli_doc: str) -> set[str]:
    return set(re.findall(r"^SpinLab --inbox-agent ([a-z][\w-]*)", cli_doc, re.M))


def code_actions(sources: Path) -> dict[str, set[str]]:
    """command -> actions, for every command that takes an action."""
    found: dict[str, set[str]] = {}
    for path in sources.rglob("*.swift"):
        for match in ACTION_GUARD.finditer(path.read_text(encoding="utf-8")):
            found.setdefault(match.group(2), set()).update(re.findall(r'"([\w-]+)"', match.group(1)))
    return found


def boundaries(guide: str) -> str:
    match = re.search(r"^## Boundaries\n(.*?)(?=^## )", guide, re.M | re.S)
    return match.group(1) if match else ""


def required_names(cli_doc: str, sources: Path) -> set[str]:
    actions = code_actions(sources)
    names: set[str] = set()
    for command in top_level_commands(cli_doc):
        if command not in actions:
            names.add(command)
    for command, listed in actions.items():
        for action in listed:
            if command == "publish-scope":
                names.add(f"topics publish-scope {action}")
            elif command == "topics" and action == "publish-scope":
                continue
            else:
                names.add(f"{command} {action}")
    return names


def check(guide: str, cli_doc: str, sources: Path) -> list[str]:
    section = boundaries(guide)
    if not section:
        return ["docs/SCIENCE_OPERATIONS.md has no Boundaries section"]
    listed = set(re.findall(r"`([a-z][\w -]*?)`", section))
    problems = []
    for name in sorted(required_names(cli_doc, sources)):
        if name not in listed:
            problems.append(
                f"agent command `{name}` is not in the effects table of docs/SCIENCE_OPERATIONS.md (Boundaries): say whether it reads, writes or may send"
            )
    return problems


def main() -> int:
    problems = check(GUIDE.read_text(encoding="utf-8"), CLI_DOC.read_text(encoding="utf-8"), SOURCES)
    for problem in problems:
        print(problem)
    if problems:
        return 1
    print("agent command effects: every command is in the table")
    return 0


if __name__ == "__main__":
    sys.exit(main())
