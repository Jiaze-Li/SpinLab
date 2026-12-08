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

The rules live in AGENTS.md ("Documentation"). Usage:
    python3 scripts/check_docs.py [--root DIR]
Exit status 1 lists every violation.
"""
from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path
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
    "docs/architecture/spinlab/decisions/*.md",
    "docs/architecture/spinlab/rules/README.md",
    "scripts/gui_validation/README.md",
    "Tests/SpinLabAppTests/README.md",
]

# Task-material names are never allowed, wherever they are.
TASK_MATERIAL = re.compile(r"(^|[-_/])(brief|design|audit|evidence|plan|handoff)s?([-_./]|$)", re.I)

# Existing exceptions. This list only shrinks: never add a file to it.
GRANDFATHERED = {
    # Audit records that Swift source and test comments still cite as rationale.
    # Remove each together with the comments that cite it.
    "docs/library-architecture-audit.md",
    "docs/architecture/workbench/AHE_LABEL_KEY_AUDIT.md",
    "docs/architecture/workbench/MAGNETIC_FIELD_STORAGE_AUDIT.md",
    "docs/architecture/workbench/UNIT_LABEL_AUDIT.md",
    "docs/architecture/workbench/WORKBENCH_LAYOUT_OWNERSHIP_AUDIT.md",
    # Task 11 is still in progress; its execution pack goes when task 11 closes.
    "docs/architecture/spinlab/execution/README.md",
    "docs/architecture/spinlab/execution/audit-11-cross-workflow-architecture.md",
    "docs/architecture/spinlab/execution/audit-11-measurement-semantics.md",
    "docs/architecture/spinlab/execution/audit-11-real-library-summary.md",
    "docs/architecture/spinlab/execution/brief-11-p2-measurement-semantics.md",
    "docs/architecture/spinlab/execution/brief-11-p2a-measurement-foundation.md",
    "docs/architecture/spinlab/execution/brief-11-p2a2-dataset-correction.md",
    "docs/architecture/spinlab/execution/brief-11-p2b-rt-semantic-workflow.md",
    "docs/architecture/spinlab/execution/brief-11-p3-ahe-semantic-workflow.md",
    "docs/architecture/spinlab/execution/brief-11-parser-fidelity.md",
    "docs/architecture/spinlab/execution/brief-11-v2-migration.md",
    "docs/architecture/spinlab/execution/design-11-p2-measurement-semantics.md",
    "docs/architecture/spinlab/execution/design-11-v2-migration-readiness.md",
    "docs/architecture/spinlab/execution/design-11-wp1-source-ingest.md",
    "docs/architecture/spinlab/execution/design-growth-data-contract.md",
    "docs/architecture/spinlab/execution/evidence-11-p2b-rt.md",
    "docs/architecture/spinlab/execution/evidence-11-p3-ahe.md",
}

CODE_ROOTS = ("Sources/", "Tests/", "scripts/", "specs/", "docs/", "Resources/", ".github/")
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


def find_problems(root: Path, exceptions: set[str] = GRANDFATHERED) -> list[str]:
    root = root.resolve()
    files = tracked(root)
    problems = []
    for rel in tracked(root, "*.md"):
        if not location_allowed(rel, exceptions):
            problems.append(f"{rel}: Markdown not allowed here (task material goes in the PR "
                            f"description or an issue; see AGENTS.md > Documentation)")
        problems.extend(check_file(root, rel, files))
    for path in sorted(exceptions):
        if not (root / path).exists():
            problems.append(f"{path}: listed in GRANDFATHERED but gone; remove the entry")
    return problems


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent)
    problems = find_problems(parser.parse_args().root.resolve())
    if problems:
        print("\n".join(problems))
        print(f"\nDocs guard: {len(problems)} problem(s).")
        return 1
    print("Docs guard: OK")
    return 0

if __name__ == "__main__":
    sys.exit(main())
