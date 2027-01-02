#!/usr/bin/env python3
"""Docs guard: keep repository Markdown in its allowed places and pointing at real files.

Checks every tracked ``*.md`` file:

1. Location: the file must match ALLOWED_LOCATIONS. Task material (briefs,
   designs, audits, evidence, plans, handoffs) belongs in the PR description or
   a GitHub issue, not in the repository.
2. Links: every relative Markdown link must resolve to an existing file or
   directory.
3. Code paths: every backticked repository path (``Sources/...``, ``scripts/...``
   and so on) must exist. A shorter source path such as ``Shared/UI/AppWorkspaceShell.swift``
   or a bare ``Foo.swift`` must match the end of some tracked file. Name a
   removed file by its type (``SplitWidthState``) or a permalink instead.
4. Architecture rules: the "Architecture Rules" table in docs/architecture/INDEX.md
   (and any "Area Rules" table in an area's INDEX.md) gives every row exactly one
   status. "Enforced" checks must exist and be run by a CI workflow; "Planned"
   issues must exist and be open (checked through the GitHub API: required in CI,
   skipped with a notice when offline); the tables stay within one page.
5. Baseline owners: every "only shrinks" baseline (each tracked
   ``scripts/*baseline*.json``, GRANDFATHERED above and the unused-code allowlist) is listed in BASELINE_OWNERS
   with the issue that clears it. A non-empty baseline needs that issue to exist and
   be open (same GitHub API lookup as Planned issues); an unlisted baseline file fails.
6. Progress notes: outside docs/HISTORY.md and code blocks, no stage labels
   ("Gate N", "Phase N") or version stamps ("(vX.Y.Z)", "since vX.Y"). A doc
   states what is true now; history goes in git, the PR or docs/HISTORY.md.

The rules live in AGENTS.md ("Documentation", "Architecture rules"). Usage:
    python3 scripts/check_docs.py [--root DIR]
Exit status 1 lists every violation.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path
from typing import Callable
from urllib.parse import unquote

# Where Markdown may live. Add a pattern here only together with an AGENTS.md
# reason; prefer extending an existing document.
ALLOWED_LOCATIONS = [
    "AGENTS.md",
    "CLAUDE.md",
    "README.md",
    "specs/*.md",
    "docs/*.md",
    "docs/architecture/*.md",
    "docs/architecture/*/*.md",
    "docs/architecture/workbench/**/*.md",
    "docs/architecture/spinlab/rules/README.md",
    "scripts/gui_validation/README.md",
    # The analyses go to people without SpinLab, so what they need to read goes with them.
    "Analysis/*.md",
    "Analysis/Tools/*/Method.md",
]

# Task-material names are never allowed, wherever they are.
TASK_MATERIAL = re.compile(r"(^|[-_/])(brief|design|audit|evidence|plan|handoff)s?([-_./]|$)", re.I)

# Single plot specification authority (#1149): future plot rules belong in specs/05_PLOT_RULES.md.
SINGLE_PLOT_SPEC = "specs/05_PLOT_RULES.md"
PLOT_SPEC_DOC_PATTERN = re.compile(
    r"(^|[-_/])(plot|figure|chart)s?[-_]?(rules?|standard|spec|style|convention|guideline)s?([-_./]|$)",
    re.I,
)
PLOT_SPEC_DOC_ALLOWLIST = {
    SINGLE_PLOT_SPEC,
    "docs/architecture/workbench/PLOT_DISPLAY_SPEC.md",
    "docs/architecture/workbench/modules/PLOT_SYSTEM.md",
}
SPECS_PLOT_ALLOWLIST = {
    SINGLE_PLOT_SPEC,
    "specs/06_WORKBENCH_CONTROLS_UI.md",
}

# Existing exceptions. This list only shrinks: never add a file to it.
GRANDFATHERED: set[str] = set()

# Every "only shrinks" baseline and the issue that empties it (rule 6: leftovers get an
# issue with an end condition). A new baseline file goes here with its open issue in the
# same PR; None only for a baseline that is already empty. GRANDFATHERED is the list above.
GRANDFATHERED_KEY = "scripts/check_docs.py GRANDFATHERED"
BASELINE_OWNERS: dict[str, int | None] = {
    "scripts/architecture_baseline.json": None,
    "scripts/architecture_layer_baseline.json": 371,
    "scripts/duplicate_implementations_baseline.json": None,
    "scripts/file_size_baseline.json": 353,
    "scripts/library_failures_reported_baseline.json": None,
    "scripts/rules_failures_reported_baseline.json": None,
    "scripts/sample_edit_entry_baseline.json": None,
    "scripts/ui_rules_baseline.json": 372,
    "scripts/unused_code_baseline.json": None,
    "scripts/web_plot_style_baseline.json": None,
    # Only shrinks too (scripts/check_unused_code.py --base-allowlist); not matched by BASELINE_FILE.
    "scripts/unused_code_allowlist.json": None,
    GRANDFATHERED_KEY: None,
}
BASELINE_FILE = re.compile(r"scripts/[^/]*baseline[^/]*\.json\Z")

CODE_ROOTS = ("Sources/", "Tests/", "Analysis/", "scripts/", "specs/", "docs/", "Resources/", ".github/")
SOURCE_FILE = re.compile(r"[\w+./-]*[\w-]\.(swift|py|sh)")
BACKTICK = re.compile(r"`([^`\n]+)`")
LINK = re.compile(r"!?\[[^\]\n]*\]\(\s*<?([^)\s>]+)>?(?:\s+\"[^\"]*\")?\s*\)")
FENCE = re.compile(r"^\s*(```|~~~)")


def tracked(root: Path, *patterns: str) -> list[str]:
    out = subprocess.run(
        ["git", "-c", "core.quotePath=false", "ls-files", "-z", *patterns],
        cwd=root, check=True, capture_output=True,
    ).stdout.decode()
    return sorted(p for p in out.split("\0") if p and (root / p).exists())


def glob_regex(pattern: str) -> re.Pattern:
    """``*`` stays inside one path segment; ``**/`` spans any number of folders."""
    out = ""
    for part in re.split(r"(\*\*/|\*)", pattern):
        out += {"**/": "(?:[^/]+/)*", "*": "[^/]*"}.get(part, re.escape(part))
    return re.compile(out + r"\Z")


ALLOWED_REGEXES = [glob_regex(p) for p in ALLOWED_LOCATIONS]


def location_allowed(path: str, exceptions: set[str]) -> bool:
    if path in exceptions:
        return True
    if TASK_MATERIAL.search(path):
        return False
    return any(regex.match(path) for regex in ALLOWED_REGEXES)


def is_code_path(token: str) -> bool:
    if not token.startswith(CODE_ROOTS):
        return False
    # Patterns, placeholders and command lines are not concrete paths.
    return not re.search(r"[*?<>{}\[\]|$\s]|\.\.\.|…", token)


def source_file_exists(token: str, files: list[str]) -> bool:
    """A partial path or bare file name must be the tail of a tracked file."""
    # "SourceIngest.swift" may name the extension file "LibraryAssetService+SourceIngest.swift".
    return any(f == token or f.endswith("/" + token) or f.endswith("+" + token) for f in files)


def check_path_word(root: Path, word: str, files: list[str]) -> str | None:
    token = word.strip("()[]{}'\"").split("#", 1)[0].split(":", 1)[0].rstrip(".,;")
    token = token[2:] if token.startswith("./") else token
    if is_code_path(token):
        return None if (root / token).exists() else f"missing path: {token}"
    if (SOURCE_FILE.fullmatch(token) and "..." not in token
            and not token.startswith(("+", "/", "~"))):
        return None if source_file_exists(token, files) else f"missing file: {token}"
    return None


# Stage labels and version stamps mark progress notes (AGENTS.md > Documentation).
PROGRESS_NOTE = re.compile(
    r"\b(Gate|Phase) [0-9]+(\.[0-9]+)?[A-Z]?\b"
    r"|\bGate [A-H][0-9]\b"
    r"|\(v[0-9]+\.[0-9]+(\.[0-9]+)?\+?\)"
    r"|\b(?i:since|until|as of|added in|introduced in) v[0-9]+\.[0-9]+"
)
PROGRESS_NOTE_ALLOWED = {"docs/HISTORY.md"}


def check_file(root: Path, rel: str, files: list[str]) -> list[str]:
    problems = []
    base = (root / rel).parent
    in_fence = False
    for lineno, line in enumerate((root / rel).read_text(encoding="utf-8").splitlines(), 1):
        if FENCE.match(line):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        note = PROGRESS_NOTE.search(line)
        if note and rel not in PROGRESS_NOTE_ALLOWED:
            problems.append(f"{rel}:{lineno}: progress note \"{note.group(0)}\": state what is true "
                            f"now; history goes in git or docs/HISTORY.md")
        for target in LINK.findall(line):
            if re.match(r"^[a-z][a-z0-9+.-]*:", target, re.I) or target.startswith("#"):
                continue
            path = unquote(target.split("#", 1)[0].split("?", 1)[0])
            if not path:
                continue
            resolved = (root / path.lstrip("/")) if path.startswith("/") else (base / path)
            if not resolved.resolve().is_relative_to(root):
                problems.append(f"{rel}:{lineno}: link leaves the repository: {target}")
            elif not resolved.exists():
                problems.append(f"{rel}:{lineno}: broken link: {target}")
        for span in BACKTICK.findall(line):
            # Every word is checked, so `Sources/Foo.swift (removed)` or a command
            # line cannot hide a stale path.
            for word in span.split():
                problem = check_path_word(root, word, files)
                if problem:
                    problems.append(f"{rel}:{lineno}: {problem}")
    return problems


RULES_INDEX = "docs/architecture/INDEX.md"
RULES_HEADING = "## Architecture Rules"
AREA_RULES_HEADING = "## Area Rules"
RULE_COUNT = 7
MAX_AREA_RULES = 5
# "One page": all rule rows together, global and per area.
MAX_RULE_ROWS = 30
STATUS = re.compile(r"(Enforced|Checkup|Planned #(\d+))\Z")
TEST_CLASS = re.compile(r"[A-Z]\w*Tests\Z")

# Looks up an issue number and returns "open", "closed", "missing", "pull request",
# or "unchecked" when the lookup was skipped offline.
IssueLookup = Callable[[int], str]


def section_lines(text: str, heading: str) -> list[str] | None:
    lines = text.splitlines()
    if heading not in lines:
        return None
    out = []
    for line in lines[lines.index(heading) + 1:]:
        if line.startswith("## "):
            break
        out.append(line)
    return out


def table_rows(lines: list[str]) -> list[list[str]]:
    rows = [[c.strip() for c in line.strip().strip("|").split("|")]
            for line in lines if line.strip().startswith("|")]
    # Drop the header and the separator row.
    return rows[2:]


def check_rule_rows(root: Path, rel: str, rows: list[list[str]], files: list[str],
                    workflows: str, planned: dict[int, str]) -> list[str]:
    problems = []
    for row in rows:
        if len(row) != 3:
            problems.append(f"{rel}: rule row needs ID | Status | How it is kept: {' | '.join(row)}")
            continue
        rule_id, status, how = row
        match = STATUS.match(status)
        if not match:
            problems.append(f"{rel}: rule {rule_id}: status must be exactly one of "
                            f"Enforced, Planned #N, Checkup (got {status!r})")
            continue
        if not how:
            problems.append(f"{rel}: rule {rule_id}: say how the rule is kept")
            continue
        if match.group(2):
            planned[int(match.group(2))] = f"{rel}: rule {rule_id}"
        elif status == "Enforced":
            checks = BACKTICK.findall(how)
            if not checks:
                problems.append(f"{rel}: rule {rule_id}: Enforced names no check in backticks")
            for check in checks:
                if check.startswith(("scripts/", "Analysis/")):
                    exists = (root / check).is_file()
                elif TEST_CLASS.match(check):
                    exists = any(f.startswith(("Tests/", "Analysis/")) and f.endswith("/" + check + ".swift")
                                 for f in files)
                else:
                    problems.append(f"{rel}: rule {rule_id}: {check} is not a script under "
                                    f"scripts/ or a Swift test class")
                    continue
                if not exists:
                    problems.append(f"{rel}: rule {rule_id}: Enforced check {check} does not exist")
                elif check not in workflows:
                    problems.append(f"{rel}: rule {rule_id}: Enforced check {check} is not run "
                                    f"by any .github/workflows file")
    return problems


def rule_problems(root: Path, files: list[str], issue_state: IssueLookup | None) -> list[str]:
    index = root / RULES_INDEX
    if not index.is_file():
        return [f"{RULES_INDEX}: missing; it holds the architecture rules"]
    lines = section_lines(index.read_text(encoding="utf-8"), RULES_HEADING)
    if lines is None:
        return [f"{RULES_INDEX}: no '{RULES_HEADING}' section"]
    problems = []
    numbered = [int(m.group(1)) for m in (re.match(r"(\d+)\. ", l) for l in lines) if m]
    if numbered != list(range(1, RULE_COUNT + 1)):
        problems.append(f"{RULES_INDEX}: the rule list must be numbered 1-{RULE_COUNT} "
                        f"(found {numbered})")
    workflows = "\n".join((root / f).read_text(encoding="utf-8") for f in files
                          if f.startswith(".github/workflows/") and f.endswith((".yml", ".yaml")))
    planned: dict[int, str] = {}
    rows = table_rows(lines)
    covered = set()
    for row in rows:
        match = re.match(r"(\d+)[a-z]?\Z", row[0])
        if match and 1 <= int(match.group(1)) <= RULE_COUNT:
            covered.add(int(match.group(1)))
        else:
            problems.append(f"{RULES_INDEX}: row ID {row[0]!r} does not name rule 1-{RULE_COUNT}")
    for number in sorted(set(range(1, RULE_COUNT + 1)) - covered):
        problems.append(f"{RULES_INDEX}: rule {number} has no status row")
    problems.extend(check_rule_rows(root, RULES_INDEX, rows, files, workflows, planned))
    total = len(rows)
    for rel in files:
        if not re.fullmatch(r"docs/architecture/[^/]+/INDEX\.md", rel):
            continue
        area = section_lines((root / rel).read_text(encoding="utf-8"), AREA_RULES_HEADING)
        if area is None:
            continue
        area_rows = table_rows(area)
        total += len(area_rows)
        if len(area_rows) > MAX_AREA_RULES:
            problems.append(f"{rel}: {len(area_rows)} area rules; keep at most {MAX_AREA_RULES} "
                            f"(drop rules that no longer catch anything)")
        problems.extend(check_rule_rows(root, rel, area_rows, files, workflows, planned))
    if total > MAX_RULE_ROWS:
        problems.append(f"architecture rules: {total} rows; keep them to one page "
                        f"(at most {MAX_RULE_ROWS})")
    if issue_state is not None:
        for number, where in sorted(planned.items()):
            state = issue_state(number)
            if state not in ("open", "unchecked"):
                problems.append(f"{where}: Planned issue #{number} is {state}; build the check "
                                f"and mark the row Enforced, or link an open issue")
    return problems


def entry_count(data) -> int:
    """Recorded entries in a baseline: leaves of its lists and objects."""
    if isinstance(data, dict):
        return sum(entry_count(v) if isinstance(v, (dict, list)) else 1 for v in data.values())
    if isinstance(data, list):
        return sum(entry_count(v) if isinstance(v, (dict, list)) else 1 for v in data)
    return 1


def baseline_sizes(root: Path, files: list[str], exceptions: set[str],
                   owners: dict[str, int | None]) -> dict[str, int | None]:
    """Entry count of every registered or discovered baseline (None when the file is gone)."""
    sizes: dict[str, int | None] = {}
    for key in sorted(set(owners) | {f for f in files if BASELINE_FILE.match(f)}):
        if key == GRANDFATHERED_KEY:
            sizes[key] = len(exceptions)
        elif (root / key).is_file():
            sizes[key] = entry_count(json.loads((root / key).read_text(encoding="utf-8")))
        else:
            sizes[key] = None
    return sizes


def baseline_problems(root: Path, files: list[str], exceptions: set[str],
                      owners: dict[str, int | None], issue_state: IssueLookup | None) -> list[str]:
    problems = []
    for key, size in baseline_sizes(root, files, exceptions, owners).items():
        if key not in owners:
            problems.append(f"{key}: baseline not listed in BASELINE_OWNERS (scripts/check_docs.py); "
                            f"add it with the open issue that clears it")
        elif size is None:
            problems.append(f"{key}: listed in BASELINE_OWNERS but gone; remove the entry")
        elif size and owners[key] is None:
            problems.append(f"{key}: {size} baseline entries but no owner issue in BASELINE_OWNERS; "
                            f"open an issue with an end condition and list it")
        elif size and issue_state is not None:
            state = issue_state(owners[key])
            if state not in ("open", "unchecked"):
                problems.append(f"{key}: {size} baseline entries but owner issue #{owners[key]} is "
                                f"{state}; reopen it or list an open issue that clears the baseline")
    return problems


def github_issue_state(number: int, retry_delays: tuple[int, ...] = (5, 20)) -> str:
    """State of issue ``number`` through the GitHub API (``gh``).

    Transient failures (rate limit, 5xx, network) are retried; raises when they persist.
    """
    repo = os.environ.get("GITHUB_REPOSITORY") or os.environ.get("GH_REPO") or "{owner}/{repo}"
    for delay in (*retry_delays, None):
        result = subprocess.run(["gh", "api", f"repos/{repo}/issues/{number}"],
                                capture_output=True, text=True)
        if result.returncode == 0:
            break
        if "Not Found" in result.stdout + result.stderr:
            return "missing"
        if delay is None:
            raise RuntimeError(result.stderr.strip() or "gh api failed")
        time.sleep(delay)
    data = json.loads(result.stdout)
    if "pull_request" in data:
        return "pull request"
    return data["state"]


def plot_spec_authority_problem(path: str) -> str | None:
    if path in PLOT_SPEC_DOC_ALLOWLIST:
        return None
    if PLOT_SPEC_DOC_PATTERN.search(path):
        return (f"{path}: second plot specification is forbidden; edit {SINGLE_PLOT_SPEC} "
                f"instead (single plot spec authority, #1149)")
    if (path.startswith("specs/") and path not in SPECS_PLOT_ALLOWLIST
            and re.search(r"(plot|figure|chart)", Path(path).name, re.I)):
        return (f"{path}: second plot specification under specs/ is forbidden; edit "
                f"{SINGLE_PLOT_SPEC} instead (single plot spec authority, #1149)")
    return None


def find_problems(root: Path, exceptions: set[str] = GRANDFATHERED,
                  issue_state: IssueLookup | None = None,
                  owners: dict[str, int | None] = BASELINE_OWNERS) -> list[str]:
    root = root.resolve()
    files = tracked(root)
    problems = []
    for rel in tracked(root, "*.md"):
        if not location_allowed(rel, exceptions):
            problems.append(f"{rel}: Markdown not allowed here (task material goes in the PR "
                            f"description or an issue; see AGENTS.md > Documentation)")
        plot_problem = plot_spec_authority_problem(rel)
        if plot_problem:
            problems.append(plot_problem)
        problems.extend(check_file(root, rel, files))
    for path in sorted(exceptions):
        if not (root / path).exists():
            problems.append(f"{path}: listed in GRANDFATHERED but gone; remove the entry")
    problems.extend(rule_problems(root, files, issue_state))
    problems.extend(baseline_problems(root, files, exceptions, owners, issue_state))
    return problems


def issue_lookup_for_run() -> IssueLookup:
    """In CI the issue checks are required; offline they are skipped with a notice."""
    in_ci = os.environ.get("GITHUB_ACTIONS") == "true"
    offline = False

    def lookup(number: int) -> str:
        nonlocal offline
        if offline:
            return "unchecked"
        try:
            return github_issue_state(number, retry_delays=(5, 20) if in_ci else ())
        except (OSError, RuntimeError) as error:
            if in_ci:
                raise SystemExit(f"Docs guard: cannot reach the GitHub API to check "
                                 f"issue #{number}: {error}")
            print("Docs guard: Planned and baseline-owner issues NOT checked (GitHub API "
                  "unreachable); CI checks them.")
            offline = True
            return "unchecked"

    return lookup


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent)
    root = parser.parse_args().root.resolve()
    problems = find_problems(root, issue_state=issue_lookup_for_run())
    if problems:
        print("\n".join(problems))
        print(f"\nDocs guard: {len(problems)} problem(s).")
        return 1
    print("Docs guard: OK")
    return 0

if __name__ == "__main__":
    sys.exit(main())
