#!/usr/bin/env python3
"""Sample-edit entry guard (docs/architecture/INDEX.md rule 1c): sample metadata has one writer,
and the stored Sample and Batch records have one owner each.

Rule 1 says one thing is done in one place. Editing a Sample's metadata is done by
``LibrarySampleEditService`` (issue #338); writing it back to the Registry workbook follows the
ownership contract in ``LibraryFieldOwnership.swift`` (only ``LibraryRegistrySyncService`` builds
the list of Registry cells to write). This check scans every Swift file under Sources/ and reports
code anywhere else that writes sample metadata directly:

  field     a write to one of the edited LibrarySample fields (FIELDS): assignment, subscript
            assignment, a mutating call or ``&`` (inout) on a receiver whose type is LibrarySample
  unknown   such a write whose receiver type the check cannot tell (fail closed: give the
            variable an explicit type, ``var x: T = ...``, so the check can see what it is)
  construct a new ``LibrarySample(...)`` built with metadata of its own
  keypath   a ``\\LibrarySample.<field>`` key path (a write through it is invisible to the check)
  registry  a ``LibraryXLSXSyncService.MetadataWrite`` (a Registry cell write) built outside the
            Registry write path

  record    a stored record (RECORDS) located, decoded or replaced whole outside its owner file:
            its file name as a string, ``decode(LibrarySample.self``, or a ``change`` closure that
            assigns the whole record (``{ $0 = ... }``) instead of the fields it owns

How a receiver's type is found: ``self`` is the enclosing type declaration; any other name is
looked up as the nearest earlier declaration in the same file (``name: Type`` as a parameter or
annotated variable, ``let/var name = Type(...)``, or ``let/var name = other`` followed to
``other``). Writes on other types with the same field names (``LibraryBatch.metadata``, the
creation draft) are therefore not reported.

What it cannot see: a write inside a closure on ``$0`` or a closure parameter of unknown type is
reported as ``unknown`` rather than missed; but a LibrarySample reached through a generic, a
protocol, a typealias or reflection is not checked here, and neither is a record file name put
together from pieces.

ALLOWED names the files that are entitled to write by contract. Anything else is a violation
unless it is recorded in scripts/sample_edit_entry_baseline.json (path -> count), which only
shrinks: a count may not grow, a new file may not appear, and a stale entry must be tightened with
``--update-baseline``. ``--base-baseline`` is the baseline on the target branch; no entry may be
new or higher than there.

Usage: check_sample_edit_entry.py [--root DIR] [--baseline FILE] [--base-baseline FILE]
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
BASELINE = "scripts/sample_edit_entry_baseline.json"
SAMPLE_TYPE = "LibrarySample"

# The LibrarySample fields LibrarySampleEditService.apply writes: the sample's metadata.
FIELDS = ("metadata", "orderedMetadata", "numericTags", "numericDisplay",
          "substrateTags", "substrateTokens")

# Contract: the only files that may write sample metadata, and why (a fixed list, not a baseline).
ALLOWED: dict[str, tuple[set[str], str]] = {
    "Sources/SpinLabApp/Library/Logic/LibrarySampleEditService.swift":
        ({"field"}, "the sample-edit entry"),
    "Sources/SpinLabApp/Library/Domain/LibraryDomainModels.swift":
        ({"field", "construct"}, "the LibrarySample type itself (init, persistence boundary)"),
    "Sources/SpinLabApp/Library/Logic/NativeSampleCreationService.swift":
        ({"field", "construct"}, "the one creation entry: sets a new sample's first metadata"),
    "Sources/SpinLabApp/Library/Logic/LibraryRegistryParser.swift":
        ({"construct"}, "the Registry read path: builds samples from Registry rows"),
    "Sources/SpinLabApp/Library/Logic/LibraryRegistrySyncService.swift":
        ({"registry"}, "the Registry write path (LibraryFieldOwnership.swift)"),
    "Sources/SpinLabApp/Library/Logic/LibraryXLSXSyncService.swift":
        ({"registry"}, "defines MetadataWrite and checks every write against field ownership"),
}

# Stored records: type -> (file name, the only file that may locate, decode or replace it).
RECORDS = {
    "LibrarySample": ("sample.json", "Sources/SpinLabApp/Library/Storage/SampleRecordStore.swift"),
    "LibraryBatch": ("batch.json", "Sources/SpinLabApp/Library/Storage/BatchRecordStore.swift"),
}
# Migration reads one Library and builds another; neither is the open one.
RECORDS_NOT_CHECKED_IN = "Sources/SpinLabApp/Library/Migration/"

HOW_TO_FIX_RECORD = ("Read and change a stored record only through its owner (RECORDS in this script): "
                     "`sampleRecords` or `batchRecords`: `read` / `listed`, and `change { $0.field = ... }`.")
HOW_TO_FIX = ("Change sample metadata through LibrarySampleEditService (makeDraft -> apply) and "
              "save it the way LibraryFeatureStore.saveLibrarySampleEdits does; see "
              "docs/architecture/INDEX.md rule 1c.")

_FIELD_ALT = "|".join(FIELDS)
_MUTATING = ("removeValue|updateValue|merge|append|insert|remove|removeAll|removeFirst|removeLast|"
             "removeSubrange|replaceSubrange|sort|reverse|shuffle|swapAt|formUnion|subtract|"
             "formIntersection|formSymmetricDifference|popLast|filterInPlace")
_RECV = r"(?P<recv>[A-Za-z_$][\w$]*(?:\??(?:\.[A-Za-z_]\w*|\[[^\[\]\n]*\]))*)"
_FIELD_WRITE = re.compile(
    rf"(?P<amp>(?<!&)&)?{_RECV}\??\.(?P<field>{_FIELD_ALT})\b"
    rf"(?P<op>\s*(?:\[[^\[\]\n]*\])?\s*(?:[-+*/]?=(?!=))|\??\.(?:{_MUTATING})\s*\()?")
_BARE_WRITE = re.compile(
    rf"(?<![\w$.\\])(?P<field>{_FIELD_ALT})\b"
    rf"(?P<op>\s*(?:\[[^\[\]\n]*\])?\s*(?:[-+*/]?=(?!=))|\??\.(?:{_MUTATING})\s*\()")
_CONSTRUCT = re.compile(rf"(?<![\w$.]){SAMPLE_TYPE}\s*(?:\.init\s*)?\(")
_KEYPATH = re.compile(rf"\\{SAMPLE_TYPE}\.(?:{_FIELD_ALT})\b")
_REGISTRY = re.compile(r"(?<![\w$])MetadataWrite\s*(?:\.init\s*)?\(")
_RECORD_CHANGE = re.compile(r"[rR]ecords\.change\([^{}]*\{(?:\s*\(?(?P<name>[a-z]\w*)\)?\s+in\b)?")
_TYPE_DECL = re.compile(r"\b(?:struct|class|enum|actor|extension)\s+(?P<name>[A-Za-z_][\w.]*)[^{;]*\{")


@dataclass(frozen=True)
class Finding:
    path: str
    line: int
    kind: str
    detail: str

    def __str__(self) -> str:
        return f"{self.path}:{self.line}: [{self.kind}] {self.detail}"


def strip_comments_and_strings(text: str, keep_strings: bool = False) -> str:
    """Blank out comments and (unless kept) string literals; newlines stay, so offsets and lines are valid."""
    out: list[str] = []
    i, n = 0, len(text)

    def blank(segment: str) -> str:
        return "".join("\n" if c == "\n" else " " for c in segment)

    while i < n:
        if text.startswith("//", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
            out.append(blank(text[i:j]))
            i = j
        elif text.startswith("/*", i):
            depth, j = 1, i + 2
            while j < n and depth:
                if text.startswith("/*", j):
                    depth, j = depth + 1, j + 2
                elif text.startswith("*/", j):
                    depth, j = depth - 1, j + 2
                else:
                    j += 1
            out.append(blank(text[i:j]))
            i = j
        elif text.startswith('"""', i):
            j = text.find('"""', i + 3)
            j = n if j < 0 else j + 3
            out.append(text[i:j] if keep_strings else blank(text[i:j]))
            i = j
        elif text[i] == '"':
            j = i + 1
            while j < n and text[j] not in '"\n':
                j += 2 if text[j] == "\\" else 1
            j = min(j + 1, n)
            out.append(text[i:j] if keep_strings else blank(text[i:j]))
            i = j
        else:
            out.append(text[i])
            i += 1
    return "".join(out)


def enclosing_types(code: str) -> list[tuple[int, int, str]]:
    """(start, end, type name) of every type or extension body in the code."""
    spans = []
    for match in _TYPE_DECL.finditer(code):
        start = match.end() - 1
        depth, j = 0, start
        while j < len(code):
            if code[j] == "{":
                depth += 1
            elif code[j] == "}":
                depth -= 1
                if depth == 0:
                    break
            j += 1
        spans.append((start, j, match.group("name").split(".")[-1]))
    return spans


def type_at(spans: list[tuple[int, int, str]], pos: int) -> str | None:
    """Innermost type declaration containing ``pos``."""
    best = None
    for start, end, name in spans:
        if start < pos <= end and (best is None or start > best[0]):
            best = (start, name)
    return best[1] if best else None


def _base_type(annotation: str) -> str:
    return annotation.strip().rstrip("?!").split("<", 1)[0].split(".")[-1]


def resolve(code: str, name: str, pos: int, spans, seen: frozenset[str] = frozenset()) -> str | None:
    """Type of the simple name ``name`` as declared nearest before ``pos``, or None if unknown."""
    if name == "self":
        return type_at(spans, pos)
    if name in seen or not re.fullmatch(r"[A-Za-z_]\w*", name):
        return None
    before = code[:pos]
    # `name: Type` (a parameter or an annotated binding; Swift type names are capitalised, which
    # keeps call labels such as `f(sample: other)` out) or `var/let name = expr`.
    decl = re.compile(
        rf"(?<![\w$.])(?:(?P<binding>(?:var|let)\s+))?{re.escape(name)}\s*"
        rf"(?::\s*(?:inout\s+)?(?:@\w+\s+)?(?P<type>[A-Z][\w.]*(?:<[^>\n]*>)?[?!]?)(?![\w.(])"
        rf"|=(?!=)\s*(?P<expr>[^\n;]+))")
    best = None
    for match in decl.finditer(before):
        if match.group("type"):
            best = ("type", match.group("type"))
        elif match.group("binding"):
            best = ("expr", match.group("expr"))
    if best is None:
        return None
    kind, value = best
    if kind == "type":
        return _base_type(value)
    expr = value.strip()
    ctor = re.match(r"([A-Z][\w.]*)\s*(?:\.init\s*)?\(", expr)
    if ctor:
        return _base_type(ctor.group(1))
    alias = re.fullmatch(r"([A-Za-z_]\w*)", expr)
    if alias:
        return resolve(code, alias.group(1), pos, spans, seen | {name})
    return None


def scan_records(path: str, text: str) -> list[Finding]:
    """Stored records located, decoded or replaced whole outside their owner file."""
    if path.startswith(RECORDS_NOT_CHECKED_IN):
        return []
    code = strip_comments_and_strings(text, keep_strings=True)
    findings: list[Finding] = []
    for record_type, (file_name, owner) in RECORDS.items():
        if path == owner:
            continue
        for pattern, detail in (
            (rf'"(?:[^"\n]*/)?{re.escape(file_name)}"', f"the file name {file_name} is used outside {owner}"),
            (rf"\bdecode\(\s*{record_type}\.self", f"a {record_type} is decoded outside {owner}"),
        ):
            findings += [Finding(path, code.count("\n", 0, m.start()) + 1, "record", detail)
                         for m in re.finditer(pattern, code)]
    for match in _RECORD_CHANGE.finditer(code):
        name, end, depth = match.group("name") or "$0", match.end(), 1
        while end < len(code) and depth:
            depth += {"{": 1, "}": -1}.get(code[end], 0)
            end += 1
        for whole in re.finditer(rf"(?<![\w.$]){re.escape(name)}\s*=(?!=)", code[match.end():end]):
            findings.append(Finding(path, code.count("\n", 0, match.end() + whole.start()) + 1, "record",
                                    f"`{name} = ...` replaces the whole stored record; change only its fields"))
    return findings


def scan_file(path: str, text: str) -> list[Finding]:
    code = strip_comments_and_strings(text)
    spans = enclosing_types(code)
    findings: list[Finding] = scan_records(path, text)

    def line_of(pos: int) -> int:
        return code.count("\n", 0, pos) + 1

    write_spans: set[int] = set()
    for match in _FIELD_WRITE.finditer(code):
        if not (match.group("amp") or match.group("op")):
            continue
        recv, field = match.group("recv"), match.group("field")
        write_spans.add(match.start("field"))
        head = re.match(r"[A-Za-z_$][\w$]*", recv).group(0)
        simple = head == recv
        owner = resolve(code, head, match.start(), spans) if simple else None
        if owner == SAMPLE_TYPE:
            findings.append(Finding(path, line_of(match.start()), "field",
                                    f"{recv}.{field} is written outside the sample-edit entry"))
        elif owner is None:
            findings.append(Finding(path, line_of(match.start()), "unknown",
                                    f"cannot tell the type of `{recv}` in {recv}.{field} write; give it "
                                    f"an explicit type (`var x: T = ...`)"))
    for match in _BARE_WRITE.finditer(code):
        if match.start("field") in write_spans:
            continue
        if type_at(spans, match.start()) == SAMPLE_TYPE:
            findings.append(Finding(path, line_of(match.start()), "field",
                                    f"{match.group('field')} is written inside {SAMPLE_TYPE} code "
                                    f"outside the sample-edit entry"))
    for match in _CONSTRUCT.finditer(code):
        findings.append(Finding(path, line_of(match.start()), "construct",
                                f"a new {SAMPLE_TYPE}(...) carries its own metadata"))
    for match in _KEYPATH.finditer(code):
        findings.append(Finding(path, line_of(match.start()), "keypath",
                                f"key path {match.group(0)} can write sample metadata unseen"))
    for match in _REGISTRY.finditer(code):
        findings.append(Finding(path, line_of(match.start()), "registry",
                                "a Registry cell write (MetadataWrite) is built outside the Registry "
                                "write path"))
    return sorted(findings, key=lambda f: (f.line, f.kind))


def scan(root: Path) -> list[Finding]:
    """Violations under Sources/: every finding not covered by ALLOWED."""
    findings: list[Finding] = []
    for file in sorted((root / "Sources").rglob("*.swift")):
        rel = file.relative_to(root).as_posix()
        allowed = ALLOWED.get(rel, (set(), ""))[0]
        findings += [f for f in scan_file(rel, file.read_text(encoding="utf-8"))
                     if f.kind not in allowed]
    return findings


def counts(findings: list[Finding]) -> dict[str, int]:
    result: dict[str, int] = {}
    for finding in findings:
        result[finding.path] = result.get(finding.path, 0) + 1
    return dict(sorted(result.items()))


def check(findings: list[Finding], baseline: dict[str, int]) -> list[str]:
    problems = []
    current = counts(findings)
    for path, count in current.items():
        recorded = baseline.get(path, 0)
        if count > recorded:
            listed = [str(f) for f in findings if f.path == path]
            kinds = {f.kind for f in findings if f.path == path}
            how = [HOW_TO_FIX] * bool(kinds - {"record"}) + [HOW_TO_FIX_RECORD] * ("record" in kinds)
            problems.append(f"{path}: {count} write(s) or read(s) outside the entry (baseline {recorded}). "
                            + " ".join(how) + "\n      " + "\n      ".join(listed))
    for path, recorded in baseline.items():
        now = current.get(path, 0)
        if now < recorded:
            problems.append(f"{path}: now {now} (baseline {recorded}); tighten the baseline with "
                            f"`python3 scripts/check_sample_edit_entry.py --update-baseline`.")
    return problems


def check_not_raised(baseline: dict[str, int], base: dict[str, int]) -> list[str]:
    """The baseline may not gain entries or raise one relative to the target branch."""
    problems = []
    for path, value in baseline.items():
        if path not in base:
            problems.append(f"baseline: new entry {path} ({value}); the baseline only shrinks. "
                            + HOW_TO_FIX)
        elif value > base[path]:
            problems.append(f"baseline: entry {path} raised from {base[path]} to {value}; the "
                            f"baseline only shrinks.")
    return problems


def load(path: Path) -> dict[str, int]:
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict) or not all(isinstance(v, int) for v in data.values()):
        raise ValueError(f"{path}: expected a JSON object of path -> count")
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
        findings = scan(args.root)
    except (OSError, ValueError, UnicodeDecodeError) as error:
        print(f"check_sample_edit_entry: {error}", file=sys.stderr)
        return 2

    current = counts(findings)
    if args.update_baseline:
        grown = [p for p in check(findings, baseline) if "tighten the baseline" not in p]
        if grown:
            print("Refusing to update the baseline; it may only shrink:")
            print("\n".join(f"  - {p}" for p in grown))
            return 1
        baseline_path.write_text(json.dumps(current, indent=2) + "\n", encoding="utf-8")
        print(f"Wrote {baseline_path}: {sum(current.values())} recorded write(s).")
        return 0

    problems = check(findings, baseline)
    if base is not None:
        problems += check_not_raised(baseline, base)
    if problems:
        print("Sample-edit entry check failed (rule 1c, docs/architecture/INDEX.md):")
        print("\n".join(f"  - {p}" for p in problems))
        return 1
    print(f"Sample-edit entry check: OK ({sum(current.values())} recorded write(s) in the baseline, "
          f"none new).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
