#!/usr/bin/env python3
"""Duplicate-implementation guard (docs/architecture/INDEX.md rule 1b): one behaviour, one place.

Rule 1 says one thing is done in one place. When several workflow stores each write their own
copy of the same behaviour, a change has to be made in every copy and the copies drift apart.
Behaviour that the stores share belongs in a shared protocol's default implementation (for the
plot style edits: ``WorkbenchTabRenderedPlotStore`` in
``Sources/SpinLabApp/Workbench/Plot/Controls/CartesianXY/WorkbenchStandardPlotWorkspaceStore.swift``)
or in a shared helper, not in each store.

What it scans: every Swift file in a workflow's State folder,
``Sources/SpinLabApp/Workbench/Workflows/<Workflow>/State/``. In each it finds the members with a
body: ``func`` declarations and computed ``var`` properties (``var x: T { ... }``).

What counts as a copy: the same member — same kind, name and parameter list (whitespace aside) —
whose body is the same after normalisation in two or more workflows. Normalisation drops
comments, collapses whitespace, drops ``self.`` and treats every private-style name that starts
with ``_`` as the same name (so ``_rerenderActiveTab()`` in one store matches it in another).
Each extra workflow holding the copy counts once: a member written the same way in AHE, IV and
RT is 2 copies.

What it cannot see: copies with a different name or parameter labels, copies whose bodies differ
in anything but whitespace, comments, ``self.`` or ``_``-names (a renamed local, a reordered
statement), copies outside State and copies inside a single workflow.
The periodic checkup also calls scan with Logic enabled to locate review candidates.
Only State copies count towards the CI baseline.

Every current State copy is recorded in scripts/duplicate_implementations_baseline.json
(member -> copies), which only shrinks: a count may not grow, a new member may not appear, and a
stale entry must be tightened with ``--update-baseline``. ``--base-baseline`` is the baseline on
the target branch; no entry may be new or higher than there.

Usage: check_duplicate_implementations.py [--root DIR] [--baseline FILE] [--base-baseline FILE]
                                          [--update-baseline]
Exit 0 = ok, 1 = violations, 2 = tool error.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BASELINE = "scripts/duplicate_implementations_baseline.json"
WORKFLOWS = "Sources/SpinLabApp/Workbench/Workflows"

HOW_TO_FIX = ("Write it once instead: use or add the shared protocol's default implementation "
              "(plot style edits: WorkbenchTabRenderedPlotStore) or a shared helper, and delete "
              "the per-store copies; see docs/architecture/INDEX.md rule 1b.")

_FUNC = re.compile(r"\bfunc\s+(?P<name>[A-Za-z_]\w*)\s*(?:<[^>{}]*>)?\s*\(")
_VAR = re.compile(r"\bvar\s+(?P<name>[A-Za-z_]\w*)\s*:(?P<type>[^={}\n]+)\{")
_PRIVATE_NAME = re.compile(r"(?<![\w$])_[A-Za-z]\w*")


@dataclass(frozen=True)
class Member:
    workflow: str
    path: str
    line: int
    key: str
    body: str


def strip_comments(text: str) -> str:
    """Remove comments (keeping string literals and newlines, so line numbers stay valid)."""
    out: list[str] = []
    i, n = 0, len(text)
    while i < n:
        if text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
        elif text.startswith("/*", i):
            depth, j = 1, i + 2
            while j < n and depth:
                if text.startswith("/*", j):
                    depth, j = depth + 1, j + 2
                elif text.startswith("*/", j):
                    depth, j = depth - 1, j + 2
                else:
                    j += 1
            out.append("\n" * text.count("\n", i, j))
            i = j
        elif text.startswith('"""', i):
            j = text.find('"""', i + 3)
            j = n if j < 0 else j + 3
            out.append(text[i:j])
            i = j
        elif text[i] == '"':
            j = i + 1
            while j < n and text[j] not in '"\n':
                j += 2 if text[j] == "\\" else 1
            j = min(j + 1, n)
            out.append(text[i:j])
            i = j
        else:
            out.append(text[i])
            i += 1
    return "".join(out)


def _match_close(code: str, start: int, open_ch: str, close_ch: str) -> int:
    """Index of the bracket closing the one at ``start``, skipping string literals; -1 if none."""
    depth, i, n = 0, start, len(code)
    while i < n:
        c = code[i]
        if c == '"':
            j = i + 1
            while j < n and code[j] not in '"\n':
                j += 2 if code[j] == "\\" else 1
            i = j + 1
            continue
        if c == open_ch:
            depth += 1
        elif c == close_ch:
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return -1


def normalise_body(body: str) -> str:
    body = re.sub(r"\bself\.", "", body)
    body = _PRIVATE_NAME.sub("_", body)
    return " ".join(body.split())


def members_in(workflow: str, path: str, text: str) -> list[Member]:
    code = strip_comments(text)
    found: list[Member] = []

    def line_of(pos: int) -> int:
        return code.count("\n", 0, pos) + 1

    for match in _FUNC.finditer(code):
        params_end = _match_close(code, match.end() - 1, "(", ")")
        if params_end < 0:
            continue
        brace = code.find("{", params_end)
        tail = code[params_end + 1:brace] if brace >= 0 else ""
        # A requirement without a body (a protocol) runs into the next declaration first.
        if brace < 0 or re.search(r"\b(?:func|var|let|init|case)\b|[}=]", tail):
            continue
        body_end = _match_close(code, brace, "{", "}")
        if body_end < 0:
            continue
        signature = " ".join(code[match.start():params_end + 1].split())
        found.append(Member(workflow, path, line_of(match.start()), signature,
                            normalise_body(code[brace + 1:body_end])))
    for match in _VAR.finditer(code):
        brace = match.end() - 1
        body_end = _match_close(code, brace, "{", "}")
        if body_end < 0:
            continue
        body = normalise_body(code[brace + 1:body_end])
        if re.fullmatch(r"(?:\w+ )?get(?: (?:\w+ )?set)?", body):
            continue  # a protocol requirement (`{ get }`, `{ get set }`), not an implementation
        key = f"var {match.group('name')}: {' '.join(match.group('type').split())}"
        found.append(Member(workflow, path, line_of(match.start()), key, body))
    return found


def scan(root: Path, *, logic: bool = False) -> list[Member]:
    members: list[Member] = []
    pattern = "*/Logic/**/*.swift" if logic else "*/State/*.swift"
    for file in sorted((root / WORKFLOWS).glob(pattern)):
        rel = file.relative_to(root).as_posix()
        workflow = file.relative_to(root / WORKFLOWS).parts[0]
        members += members_in(workflow, rel, file.read_text(encoding="utf-8"))
    return members


def duplicates(members: list[Member]) -> dict[str, list[list[Member]]]:
    """member key -> groups of copies (each group: one Member per workflow, at least two)."""
    groups: dict[tuple[str, str], dict[str, Member]] = {}
    for member in members:
        groups.setdefault((member.key, member.body), {}).setdefault(member.workflow, member)
    result: dict[str, list[list[Member]]] = {}
    for (key, _), by_workflow in sorted(groups.items()):
        if len(by_workflow) > 1:
            result.setdefault(key, []).append(sorted(by_workflow.values(), key=lambda m: m.workflow))
    return result


def counts(found: dict[str, list[list[Member]]]) -> dict[str, int]:
    return {key: sum(len(group) - 1 for group in groups) for key, groups in sorted(found.items())}


def check(found: dict[str, list[list[Member]]], baseline: dict[str, int]) -> list[str]:
    problems = []
    current = counts(found)
    for key, count in current.items():
        recorded = baseline.get(key, 0)
        if count > recorded:
            where = "\n      ".join(
                " = ".join(f"{m.path}:{m.line}" for m in group) for group in found[key])
            problems.append(f"`{key}` is written {count} extra time(s) across workflow stores "
                            f"(baseline {recorded}). " + HOW_TO_FIX + "\n      " + where)
    for key, recorded in baseline.items():
        now = current.get(key, 0)
        if now < recorded:
            problems.append(f"`{key}`: now {now} extra copies (baseline {recorded}); tighten the "
                            f"baseline with `python3 scripts/check_duplicate_implementations.py "
                            f"--update-baseline`.")
    return problems


def check_not_raised(baseline: dict[str, int], base: dict[str, int]) -> list[str]:
    """The baseline may not gain entries or raise one relative to the target branch."""
    problems = []
    for key, value in baseline.items():
        if key not in base:
            problems.append(f"baseline: new entry `{key}` ({value}); the baseline only shrinks. "
                            + HOW_TO_FIX)
        elif value > base[key]:
            problems.append(f"baseline: entry `{key}` raised from {base[key]} to {value}; the "
                            f"baseline only shrinks.")
    return problems


def load(path: Path) -> dict[str, int]:
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict) or not all(isinstance(v, int) for v in data.values()):
        raise ValueError(f"{path}: expected a JSON object of member -> copies")
    return data


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--base-baseline", type=Path)
    parser.add_argument("--update-baseline", action="store_true")
    args = parser.parse_args(argv)
    baseline_path = args.baseline or args.root / BASELINE
    try:
        baseline = load(baseline_path) if baseline_path.exists() else {}
        base = load(args.base_baseline) if args.base_baseline else None
        if not (args.root / WORKFLOWS).is_dir():
            raise ValueError(f"{args.root / WORKFLOWS}: workflow folder not found")
        found = duplicates(scan(args.root))
    except (OSError, ValueError, UnicodeDecodeError) as error:
        print(f"check_duplicate_implementations: {error}", file=sys.stderr)
        return 2

    current = counts(found)
    if args.update_baseline:
        grown = [p for p in check(found, baseline) if "tighten the baseline" not in p]
        if grown:
            print("Refusing to update the baseline; it may only shrink:")
            print("\n".join(f"  - {p}" for p in grown))
            return 1
        baseline_path.write_text(json.dumps(current, indent=2, ensure_ascii=False) + "\n",
                                 encoding="utf-8")
        print(f"Wrote {baseline_path}: {sum(current.values())} recorded copies.")
        return 0

    problems = check(found, baseline)
    if base is not None:
        problems += check_not_raised(baseline, base)
    if problems:
        print("Duplicate-implementation check failed (rule 1b, docs/architecture/INDEX.md):")
        print("\n".join(f"  - {p}" for p in problems))
        return 1
    print(f"Duplicate-implementation check: OK ({sum(current.values())} recorded copies in the "
          f"baseline, none new).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
