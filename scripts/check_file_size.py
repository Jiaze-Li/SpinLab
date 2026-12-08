#!/usr/bin/env python3
"""Large-file guard (docs/architecture/INDEX.md rule 3c): large files and large types may only shrink.

Rule 3 says a new feature starts as its own block instead of growing an existing large file or
store. This check counts the lines of every Swift file under Sources/ and of every type, where a
type is its main file ``Type.swift`` plus all its extension files ``Type+Xxx.swift`` anywhere
under Sources/ (otherwise a feature could grow a type by adding one more extension file).

  file   a file over FILE_LIMIT lines
  type   a type over TYPE_LIMIT lines in total

Both limits are 800 lines: 800 lines of one file or of one type is one unit of responsibility,
however it is split into files. Files and types already over the limit are recorded in
scripts/file_size_baseline.json with their current line count. They may only get shorter, and the
baseline must stay tight: when one shrinks, run ``--update-baseline`` to lower its entry (or drop
it once it is under the limit). Anything else over the limit fails.

--base-baseline FILE is the baseline as it is on the target branch. No entry of the baseline may be
higher than there and no entry may be new, so a PR cannot pass by raising the baseline. A recorded
file moved to another folder keeps its file name: it is matched to its old entry by file name
(each old entry once) and ``--update-baseline`` records the new path.

Usage: check_file_size.py [--root DIR] [--baseline FILE] [--base-baseline FILE] [--update-baseline]
Exit 0 = ok, 1 = violations, 2 = tool error.
"""
from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

FILE_LIMIT = 800
TYPE_LIMIT = 800
ROOT = Path(__file__).resolve().parent.parent
BASELINE = "scripts/file_size_baseline.json"
HOW_TO_FIX = ("Put the new code in a new file or a new module (its own type, in the owning area's "
              "folder) instead of adding it to this one; see AGENTS.md, 'Architecture rules'.")


def line_count(path: Path) -> int:
    return len(path.read_text(encoding="utf-8").splitlines())


def type_name(path: str) -> str:
    """``Foo.swift`` and ``Foo+Bar.swift`` both belong to type ``Foo``."""
    return os.path.basename(path)[: -len(".swift")].split("+", 1)[0]


def measure(root: Path) -> dict[str, dict[str, int]]:
    """Line counts of every file (repo-relative path) and every type under Sources/."""
    files: dict[str, int] = {}
    for path in sorted((root / "Sources").rglob("*.swift")):
        files[path.relative_to(root).as_posix()] = line_count(path)
    types: dict[str, int] = {}
    for rel, lines in files.items():
        types[type_name(rel)] = types.get(type_name(rel), 0) + lines
    return {"files": files, "types": types}


def over_limit(sizes: dict[str, dict[str, int]]) -> dict[str, dict[str, int]]:
    return {
        "files": {k: v for k, v in sorted(sizes["files"].items()) if v > FILE_LIMIT},
        "types": {k: v for k, v in sorted(sizes["types"].items()) if v > TYPE_LIMIT},
    }


def moved_from(key: str, recorded: dict[str, int], present: dict[str, int],
               taken: set[str]) -> str | None:
    """The recorded path a file was moved from: same file name, old path gone, not yet claimed.

    Each recorded entry can be claimed by one file only, so a moved entry cannot vouch for a
    second, new file of the same name.
    """
    name = os.path.basename(key)
    for old in recorded:
        if old not in present and old not in taken and os.path.basename(old) == name:
            taken.add(old)
            return old
    return None


def check(sizes: dict[str, dict[str, int]], baseline: dict[str, dict[str, int]]) -> list[str]:
    problems = []
    current = over_limit(sizes)
    for kind, limit, what in (("files", FILE_LIMIT, "file"), ("types", TYPE_LIMIT, "type")):
        recorded = baseline.get(kind, {})
        moved: dict[str, str] = {}  # recorded old path -> current path
        for key, lines in current[kind].items():
            source = key if key in recorded else None
            if source is None and kind == "files":
                source = moved_from(key, recorded, sizes[kind], set(moved))
                if source is not None:
                    moved[source] = key
            if source is None:
                problems.append(f"{what} {key} has {lines} lines, over the {limit}-line limit. "
                                + HOW_TO_FIX)
            elif lines > recorded[source]:
                problems.append(f"{what} {key} grew to {lines} lines (baseline {recorded[source]}); "
                                f"large {kind} may only shrink. " + HOW_TO_FIX)
        for key, base in recorded.items():
            now = current[kind].get(key)
            if now is not None and now >= base:
                continue
            if key in moved:
                state = f"moved to {moved[key]}"
            elif now is not None:
                state = f"shrank to {now} lines"
            elif key in sizes[kind]:
                state = f"is now {sizes[kind][key]} lines, under the limit"
            else:
                state = "no longer exists"
            problems.append(f"{what} {key} {state} (baseline {base}): tighten the baseline with "
                            f"`python3 scripts/check_file_size.py --update-baseline`.")
    return problems


def check_not_raised(baseline: dict[str, dict[str, int]], base: dict[str, dict[str, int]]) -> list[str]:
    """The baseline may not gain entries or raise one relative to the target branch."""
    problems = []
    for kind in ("files", "types"):
        old = base.get(kind, {})
        entries = baseline.get(kind, {})
        taken: set[str] = set()
        for key, value in entries.items():
            source = key if key in old else None
            if source is None and kind == "files":  # a moved file keeps its file name
                source = moved_from(key, old, entries, taken)
            if source is None:
                problems.append(f"baseline: new {kind} entry {key} ({value}); the baseline only "
                                f"shrinks. Split the code instead of recording it.")
            elif value > old[source]:
                problems.append(f"baseline: {kind} entry {key} raised from {old[source]} to {value}; "
                                f"the baseline only shrinks.")
    return problems


def load(path: Path) -> dict[str, dict[str, int]]:
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"{path}: expected a JSON object")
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
        sizes = measure(args.root)
        base = load(args.base_baseline) if args.base_baseline else None
    except (OSError, ValueError, UnicodeDecodeError) as error:
        print(f"check_file_size: {error}", file=sys.stderr)
        return 2

    current = over_limit(sizes)
    if args.update_baseline:
        # Tightening only: anything over its baseline (or new) must be split, not recorded.
        # Only the very first baseline (no file yet) records everything as it is.
        grown = [p for p in check(sizes, baseline) if "tighten the baseline" not in p]
        if not baseline_path.exists():
            grown = []
        if grown:
            print("Refusing to update the baseline; it may only shrink:")
            print("\n".join(f"  - {p}" for p in grown))
            return 1
        baseline_path.write_text(json.dumps(current, indent=2, ensure_ascii=False) + "\n",
                                 encoding="utf-8")
        print(f"Wrote {baseline_path}: {len(current['files'])} files, {len(current['types'])} types.")
        return 0

    problems = check(sizes, baseline)
    if base is not None:
        problems += check_not_raised(baseline, base)
    if problems:
        print("Large-file check failed (rule 3c, docs/architecture/INDEX.md):")
        print("\n".join(f"  - {p}" for p in problems))
        return 1
    print(f"Large-file check: OK ({len(current['files'])} files over {FILE_LIMIT} lines, "
          f"{len(current['types'])} types over {TYPE_LIMIT} lines, none grown).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
