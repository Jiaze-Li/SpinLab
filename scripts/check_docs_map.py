#!/usr/bin/env python3
"""Docs map: every document has a declared job, and code changes bring up the documents that describe it.

The map is one Markdown file (MAP below). Its "Documents" table lists every tracked ``*.md`` with

- **Role**: what the document does for the project (ROLES below);
- **Code it describes**: repository files or folders (a folder ends with ``/``). A pull request that
  changes anything under them must also change the document, or say in its description why the
  document is still true, one line per document::

      Doc unchanged: specs/05_PLOT_RULES.md - only renames a private helper

- **Kept true by**: the automated checks that hold the code to the document: a script under
  ``scripts/`` that a workflow runs, a Swift test file named without its extension (``FooTests`` for
  ``Tests/**/FooTests.swift``, run by the full test run), or ``Checkup`` when only the periodic checkup looks.

Its "Undescribed code" table lists source folders that no document describes, each with a reason.

Checks, always:
1. every tracked Markdown file is in the map exactly once, and every row names a real file;
2. each role's requirements (ROLES) hold;
3. every code path and check exists, and every script check is run by a workflow;
4. every folder that holds source files (SOURCE_ROOTS) is described by a document or listed, with a
   reason, as undescribed; a listed folder also covers its subfolders, must hold source files and must not be
   described by a document;
5. every document is reachable from the entry documents (ENTRY_DOCS) through relative links.

Checks, on a pull request (``--pr NUMBER``, explicit inputs, or in CI the event):
6. changed code brings up its documents (above).

Nothing here is locked: a row, a role's code, a check or an undescribed folder is changed by editing
the map in a pull request. The rules live in AGENTS.md ("Documentation"). This script knows nothing
about the app, only paths, so it can be reused elsewhere by changing the constants.

Usage:
    python3 scripts/check_docs_map.py [--root DIR] [--pr NUMBER | --changed FILE --pr-body FILE]
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path

MAP = "docs/DOCS_MAP.md"
ENTRY_DOCS = ("CLAUDE.md", "AGENTS.md")
# Analysis/analysis.py keeps these in step with the code, so that a new analysis is registered nowhere by hand.
KEPT_BY_ANALYSES = re.compile(r"Analysis/(?:INPUT|Tools/[^/]+/Method)\.md")
SOURCE_ROOTS = ("Sources/", "Analysis/")
DOCS_HEADING = "## Documents"
UNDESCRIBED_HEADING = "## Undescribed code"

# role -> (needs code, needs a check, needs a test class, may describe code)
ROLES = {
    "entry": (False, False, False, True),        # routes readers; may own engineering rules
    "rule": (False, True, False, True),           # constrains code: names its checks or Checkup
    "principle": (False, False, False, False),    # guides decisions; describes no code
    "architecture": (True, False, False, True),   # explains how existing code works
    "physics": (True, True, True, True),          # science the code implements, pinned by tests
    "guide": (False, False, False, True),         # how to do a task (procedures, acceptance cases)
    "reference": (False, False, False, False),    # read-only background, never a rule
}

BACKTICK = re.compile(r"`([^`\n]+)`")
LINK = re.compile(r"!?\[[^\]\n]*\]\(\s*<?([^)\s>]+)>?(?:\s+\"[^\"]*\")?\s*\)")
TEST_CLASS = re.compile(r"[A-Z]\w*Tests\Z")
ACK = re.compile(r"^[ \t]*(?:[-*][ \t]+)?Doc unchanged:[ \t]*`?([^\s`]+\.md)`?[ \t]*[-–—:]?[ \t]*(.*)$",
                 re.IGNORECASE | re.MULTILINE)
COMMENT = re.compile(r"<!--.*?-->", re.DOTALL)
MIN_REASON_WORDS = 3


def tracked(root: Path, *patterns: str) -> list[str]:
    out = subprocess.run(["git", "-c", "core.quotePath=false", "ls-files", "-z", *patterns],
                         cwd=root, check=True, capture_output=True).stdout.decode()
    return sorted(p for p in out.split("\0") if p and (root / p).exists())


def section_rows(text: str, heading: str) -> list[list[str]] | None:
    lines = text.splitlines()
    if heading not in lines:
        return None
    rows = []
    for line in lines[lines.index(heading) + 1:]:
        if line.startswith("## "):
            break
        if line.strip().startswith("|"):
            rows.append([c.strip() for c in line.strip().strip("|").split("|")])
    return rows[2:]  # header and separator


def doc_of(cell: str) -> str:
    """The repository path of a Document cell: ``[name](path)`` relative to the map, or `path`."""
    link = LINK.search(cell)
    if link:
        return os.path.normpath(str(Path(MAP).parent / link.group(1).split("#", 1)[0]))
    tick = BACKTICK.search(cell)
    return tick.group(1) if tick else cell


class Entry:
    def __init__(self, doc: str, role: str, code: list[str], checks: list[str], checkup: bool):
        self.doc, self.role, self.code, self.checks, self.checkup = doc, role, code, checks, checkup

    def covers(self, path: str) -> bool:
        return any(path == c or (c.endswith("/") and path.startswith(c)) for c in self.code)


def read_map(root: Path) -> tuple[list[Entry], dict[str, str], list[str]]:
    path = root / MAP
    if not path.is_file():
        return [], {}, [f"{MAP}: missing; it lists every document and the code it describes"]
    text = path.read_text(encoding="utf-8")
    problems = []
    rows = section_rows(text, DOCS_HEADING)
    if rows is None:
        return [], {}, [f"{MAP}: no '{DOCS_HEADING}' table"]
    entries = []
    for row in rows:
        if len(row) != 4:
            problems.append(f"{MAP}: row needs Document | Role | Code it describes | Kept true by: "
                            f"{' | '.join(row)}")
            continue
        doc, role, code, kept = row
        entries.append(Entry(doc_of(doc), role.lower(), BACKTICK.findall(code),
                             BACKTICK.findall(kept), "checkup" in kept.lower()))
    undescribed = {}
    for row in section_rows(text, UNDESCRIBED_HEADING) or []:
        folder = BACKTICK.findall(row[0])
        if len(row) != 2 or len(folder) != 1 or not row[1]:
            problems.append(f"{MAP}: undescribed row needs `folder/` | reason: {' | '.join(row)}")
            continue
        undescribed[folder[0]] = row[1]
    return entries, undescribed, problems


def workflow_text(root: Path, files: list[str]) -> str:
    return "\n".join((root / f).read_text(encoding="utf-8") for f in files
                     if f.startswith(".github/workflows/") and f.endswith((".yml", ".yaml")))


def check_entry(root: Path, e: Entry, files: list[str], workflows: str) -> list[str]:
    where = f"{MAP}: {e.doc}"
    if e.role not in ROLES:
        return [f"{where}: role {e.role!r} is not one of {', '.join(ROLES)}"]
    needs_code, needs_check, needs_test, may_code = ROLES[e.role]
    problems = []
    if needs_code and not e.code:
        problems.append(f"{where}: a {e.role} document names the code it describes")
    if e.code and not may_code:
        problems.append(f"{where}: a {e.role} document describes no code; change its role or "
                        f"move the code to the document that explains it")
    if needs_check and not (e.checks or e.checkup):
        problems.append(f"{where}: a {e.role} document names the checks that keep it true, or Checkup")
    tests = [c for c in e.checks if TEST_CLASS.match(c)]
    if needs_test and not tests:
        problems.append(f"{where}: a {e.role} document names at least one test (FooTests) that pins it")
    for code in e.code:
        target = root / code.rstrip("/")
        if not (target.is_dir() if code.endswith("/") else target.is_file()):
            problems.append(f"{where}: code path {code} does not exist (a folder ends with /)")
    for check in e.checks:
        if TEST_CLASS.match(check):
            if not any(f.startswith(("Tests/", "Analysis/")) and f.endswith("/" + check + ".swift") for f in files):
                problems.append(f"{where}: test {check} has no file Tests/**/{check}.swift")
        elif check.startswith("scripts/"):
            if not (root / check).is_file():
                problems.append(f"{where}: check {check} does not exist")
            elif check not in workflows:
                problems.append(f"{where}: check {check} is not run by any .github/workflows file")
        else:
            problems.append(f"{where}: check {check} is not a script under scripts/ or a test file name")
    return problems


def reachable(root: Path, docs: set[str]) -> set[str]:
    seen, todo = set(), [d for d in ENTRY_DOCS if d in docs]
    while todo:
        doc = todo.pop()
        if doc in seen:
            continue
        seen.add(doc)
        for target in LINK.findall((root / doc).read_text(encoding="utf-8")):
            if re.match(r"^[a-z][a-z0-9+.-]*:", target, re.I) or target.startswith("#"):
                continue
            rel = os.path.normpath(str(Path(doc).parent / target.split("#", 1)[0]))
            if rel in docs and rel not in seen:
                todo.append(rel)
    return seen


def find_problems(root: Path) -> list[str]:
    root = root.resolve()
    files = tracked(root)
    docs = {doc for doc in tracked(root, "*.md") if not KEPT_BY_ANALYSES.fullmatch(doc)}
    entries, undescribed, problems = read_map(root)
    if not entries and problems:
        return problems
    workflows = workflow_text(root, files)
    listed: dict[str, int] = {}
    for e in entries:
        listed[e.doc] = listed.get(e.doc, 0) + 1
        if e.doc not in docs:
            problems.append(f"{MAP}: {e.doc} is not a tracked Markdown file; remove or fix the row")
        problems.extend(check_entry(root, e, files, workflows))
    problems += [f"{MAP}: {d} is listed {n} times" for d, n in sorted(listed.items()) if n > 1]
    problems += [f"{d}: not in {MAP}; add a row with its role and the code it describes"
                 for d in sorted(docs - set(listed))]
    folders = sorted({str(Path(f).parent) + "/" for f in files if f.startswith(SOURCE_ROOTS)})
    for folder in folders:
        described = any(e.covers(folder) or any(str(Path(c).parent) + "/" == folder for c in e.code)
                        for e in entries)
        exempt = any(folder.startswith(u) for u in undescribed)
        if not described and not exempt:
            problems.append(f"{folder}: no document describes this folder; add it to the row of the "
                            f"document that explains it, or list it under '{UNDESCRIBED_HEADING}' "
                            f"in {MAP} with a reason")
    for folder in sorted(undescribed):
        if not folder.endswith("/") or not any(f.startswith(folder) for f in folders):
            problems.append(f"{MAP}: undescribed folder {folder} holds no source files; remove the row")
        elif any(e.covers(folder) for e in entries):
            problems.append(f"{MAP}: undescribed folder {folder} is described by a document; "
                            f"remove the row")
    for doc in sorted(docs - reachable(root, docs)):
        problems.append(f"{doc}: not reachable through links from {' or '.join(ENTRY_DOCS)}")
    return problems


def acknowledged(body: str | None) -> dict[str, str]:
    text = COMMENT.sub("", body or "")
    return {m.group(1).removeprefix("./"): m.group(2).strip() for m in ACK.finditer(text)}


def change_problems(root: Path, changed: list[str], body: str | None) -> list[str]:
    """Documents whose code this change touches, and that it neither edits nor acknowledges."""
    entries, _, problems = read_map(root)
    if problems:
        return []  # the full check reports a broken map
    changed_set = set(changed)
    acks = acknowledged(body)
    out = []
    for e in entries:
        hits = sorted(p for p in changed_set if e.covers(p))
        if not hits or e.doc in changed_set:
            continue
        reason = acks.get(e.doc)
        if reason is not None and len(reason.split()) >= MIN_REASON_WORDS:
            continue
        shown = ", ".join(hits[:3]) + (f" and {len(hits) - 3} more" if len(hits) > 3 else "")
        note = " (the reason needs a few words)" if reason is not None else ""
        out.append(f"Doc unchanged: {e.doc} - <why it is still true>{note}\n    changed: {shown}")
    return out


HELP = """This change touches code that the documents below describe ({map}).
Update each document in this PR. If one is still true, add its line to the PR description
with the reason instead (editing the description re-runs this check):
"""


def gh_api(root: Path, endpoint: str, *flags: str):
    out = subprocess.run(["gh", "api", *flags, endpoint], cwd=root, capture_output=True, check=True)
    return json.loads(out.stdout)


def pr_inputs(pr: dict, pages: list[list[dict]]) -> tuple[list[str], str]:
    """GitHub counts a rename once. Both paths must reach the map."""
    body = pr.get("body")
    if not isinstance(body, str) or not body.strip():
        raise ValueError("missing PR body")
    names, paths = set(), set()
    for page in pages:
        for item in page:
            name = item["filename"]
            if not name or name in names:
                raise ValueError("missing or repeated PR file")
            names.add(name)
            paths.add(name)
            if item.get("status") == "renamed" and not item.get("previous_filename"):
                raise ValueError("rename missing previous filename")
            if item.get("previous_filename"):
                paths.add(item["previous_filename"])
    if not names or len(names) != pr.get("changed_files"):
        raise ValueError(f"incomplete PR file list ({len(names)} of {pr.get('changed_files')})")
    return sorted(paths), body


def git(root: Path, *args: str) -> str:
    return subprocess.run(["git", *args], cwd=root, check=True, capture_output=True).stdout.decode()


def preflight(root: Path, number: int) -> tuple[list[str], str]:
    """Read the actual Draft afresh. A previous run never verifies a later edit."""
    endpoint = f"repos/{{owner}}/{{repo}}/pulls/{number}"
    pr = gh_api(root, endpoint)
    head, base = pr["head"]["sha"], pr["base"]["sha"]
    if git(root, "rev-parse", "HEAD").strip() != head:
        raise ValueError("local HEAD differs from the PR")
    merge_base = git(root, "merge-base", base, head).strip()
    # With rename detection off a move contributes both the deleted and added paths.
    diff = git(root, "diff", "--no-renames", "--name-only", "-z", merge_base, head, "--")
    changed, body = pr_inputs(pr, gh_api(root, endpoint + "/files?per_page=100", "--paginate", "--slurp"))
    if set(diff.split("\0")[:-1]) != set(changed):
        raise ValueError("PR files differ from the complete merge-base diff")
    current = gh_api(root, endpoint)
    if (any(current[key]["sha"] != pr[key]["sha"] for key in ("head", "base"))
            or current["body"] != body or current["changed_files"] != pr["changed_files"]
            or git(root, "rev-parse", "HEAD").strip() != head
            or git(root, "status", "--porcelain", "--untracked-files=no")):
        raise ValueError("PR inputs changed or checkout dirty; rerun on the clean PR HEAD")
    print(f"PR #{number}: merge base {merge_base}, HEAD {head}, {pr['changed_files']} files")
    return changed, body


def github_changed_files(root: Path) -> tuple[list[str], str] | None:
    """Changed files and description of the pull request that triggered this workflow run."""
    if os.environ.get("GITHUB_EVENT_NAME") not in ("pull_request", "pull_request_target"):
        return None
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text(encoding="utf-8"))
    pr = event["pull_request"]
    endpoint = f"repos/{os.environ['GITHUB_REPOSITORY']}/pulls/{pr['number']}/files?per_page=100"
    return pr_inputs(pr, gh_api(root, endpoint, "--paginate", "--slurp"))


def inputs(args, root: Path) -> tuple[list[str], str] | None:
    if args.pr_body and not args.changed:
        raise ValueError("--pr-body needs --changed")
    if args.pr is not None:
        return preflight(root, args.pr)
    if args.changed:
        changed = args.changed.read_text(encoding="utf-8").splitlines()
        body = args.pr_body.read_text(encoding="utf-8") if args.pr_body else os.environ.get("PR_BODY")
        if not changed or any(not path.strip() for path in changed) or not body or not body.strip():
            raise ValueError("supply the full changed paths and PR body")
        print("Docs map: supplied inputs only; live PR completeness unverified")
        return changed, body
    return github_changed_files(root)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--pr", type=int, help="check a live PR against its local HEAD (needs gh and target history)")
    mode.add_argument("--changed", type=Path, help="file listing changed paths, one per line")
    parser.add_argument("--pr-body", type=Path, help="file holding the PR description")
    args = parser.parse_args()
    root = args.root.resolve()
    try:
        pr = inputs(args, root)
    except (OSError, KeyError, TypeError, ValueError, AttributeError, subprocess.CalledProcessError) as error:
        print(f"Docs map: PR unverified: {error}", file=sys.stderr)
        return 2
    problems = find_problems(root)
    if problems:
        print("\n".join(problems))
        print(f"\nDocs map: {len(problems)} problem(s).")
        return 1
    if pr is not None:
        stale = change_problems(root, *pr)
        if stale:
            print(HELP.format(map=MAP) + "\n".join(stale))
            return 1
    print("Docs map: OK" if pr else "Docs map: static checks OK; PR unverified")
    return 0


if __name__ == "__main__":
    sys.exit(main())
