#!/usr/bin/env python3
"""Area failure-reporting guard (L1 in docs/architecture/library/INDEX.md, R1 in docs/architecture/rules/INDEX.md).

A read or write of area data that fails must be reported: thrown, logged through an area logger
(AppLogger / LibraryLogger in Library; AppLogger in Rules), or handed on as a value (a Result, an
error state, a failure list) so the UI can show it. Returning false / nil / an empty value, or only
printing to stderr, makes a failure look like "nothing there" or "saved" (architecture rule 5).

This check scans every Swift file under the selected area's scope and reports:

  catch   a bare ``catch { ... }``, ``catch let e { ... }`` or ``catch let e as T { ... }`` whose body neither throws, nor logs
          through the area's logger, nor uses the caught error (fputs / print / NSLog of it
          do not count). A catch that picks out one kind of failure (a ``where`` clause, or a
          case pattern such as ``catch CocoaError.fileNoSuchFile``) is a deliberate decision and
          is not reported; a type cast alone does not pick one out. Returning ``.failure(...)``, or recording the failure under a
          name that says so (``restoreFailed = true``, ``return .unreadable(...)``,
          ``rollback()``; see _FAILURE_STATE), hands the failure on. A catch that
          handles it in a way the check cannot see (fails closed, collects it for a later report)
          says so in its body: ``// failure-handled: <reason>``.
  try?    ``try?`` on a file or JSON operation (IO_CALLS): the failure is discarded. Cleanup of a
          temporary item inside ``defer { ... }`` is not reported, nor is a ``decode(`` without
          ``from:`` (a Decodable container trying one type after another).

Existing findings are recorded in the area's baseline file (path -> count),
which only shrinks: a count may not grow, a new file may not appear, and a stale entry must be
tightened with ``--update-baseline``. ``--base-baseline`` is the baseline on the target branch; no
entry may be new or higher than there. Clearing it is tracked by its own tech-debt issue.

Usage: check_library_failures_reported.py [--area {library,rules}] [--root DIR] [--baseline FILE]
                                          [--base-baseline FILE] [--update-baseline]
Exit 0 = ok, 1 = violations, 2 = tool error.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path

@dataclass(frozen=True)
class AreaConfig:
    key: str
    name: str
    rule_id: str
    scope: str
    baseline: str
    doc: str
    loggers: tuple[str, ...]

    @property
    def how_to_fix(self) -> str:
        loggers_text = "/".join(self.loggers)
        return (f"Report the failure: throw it, log it through {loggers_text}, or return it "
                f"(Result, error state) so the UI can show it; use do/catch instead of try?. A missing "
                f"file that legitimately means 'absent' is a catch with a pattern (e.g. "
                f"NSFileReadNoSuchFileError). See {self.doc} area rule {self.rule_id}.")

    @property
    def reports_re(self) -> re.Pattern[str]:
        loggers = "|".join(re.escape(name) for name in self.loggers)
        return re.compile(rf"(?<![\w$])(?:throw|{loggers})\b|\.failure\s*\(")

    @property
    def update_cmd(self) -> str:
        area_flag = "" if self.key == "library" else f"--area {self.key} "
        return f"python3 scripts/check_library_failures_reported.py {area_flag}--update-baseline"


AREAS: dict[str, AreaConfig] = {
    "library": AreaConfig(
        key="library",
        name="Library",
        rule_id="L1",
        scope="Sources/SpinLabApp/Library",
        baseline="scripts/library_failures_reported_baseline.json",
        doc="docs/architecture/library/INDEX.md",
        loggers=("AppLogger", "LibraryLogger"),
    ),
    "rules": AreaConfig(
        key="rules",
        name="Rules",
        rule_id="R1",
        scope="Sources/SpinLabApp/Rules",
        baseline="scripts/rules_failures_reported_baseline.json",
        doc="docs/architecture/rules/INDEX.md",
        loggers=("AppLogger",),
    ),
}

ROOT = Path(__file__).resolve().parent.parent
SCOPE = AREAS["library"].scope
BASELINE = AREAS["library"].baseline
HOW_TO_FIX = AREAS["library"].how_to_fix

# File and JSON operations whose failure must not be discarded with try?.
IO_CALLS = ("write(to", "createDirectory(", "moveItem(", "copyItem(", "replaceItem(",
            "replaceItemAt(", "removeItem(", "Data(contentsOf", "String(contentsOf",
            "contentsOfDirectory(", "attributesOfItem(", "setAttributes(", "decode(", "encode(",
            "loadSidecar(", "jsonObject(with", "data(withJSONObject")
_IO = "|".join(re.escape(c) for c in IO_CALLS)
_TRY_IO = re.compile(rf"try\?\s*(?:await\s+)?[^\n;]*?(?<![\w$])(?:{_IO})")
_CATCH = re.compile(r"(?<![\w$])catch\b\s*(?P<head>[^{]*)\{")
_BARE_HEAD = re.compile(r"\A(?:let|var)\s+(?P<name>[A-Za-z_]\w*)(?:\s+as\s+(?:(?!\bwhere\b).)+?)?\s*\Z", re.S)
_REPORTS = AREAS["library"].reports_re
# A catch body that records the failure under a telling name (`restoreFailed = true`,
# `summary.markFailures += 1`, `return .unreadable(...)`, `rollback()`) hands it on.
_FAILURE_STATE = re.compile(r"[A-Za-z_]*(?:[Ff]ail|[Ee]rror|[Uu]nreadable|[Cc]orrupt|[Ii]nvalid|"
                            r"[Rr]ollback|[Rr]eject|[Ss]kipped)\w*")
# A catch that handles its failure in a way the check cannot see (fails closed, collects it) says so.
_HANDLED = re.compile(r"//[ \t]*failure-handled:[ \t]*\S")
_STDERR_ONLY = re.compile(r"(?<![\w$.])(?:fputs|print|debugPrint|NSLog)\s*\(")
_DEFER = re.compile(r"(?<![\w$])defer\s*\{")


@dataclass(frozen=True)
class Finding:
    path: str
    line: int
    kind: str
    detail: str

    def __str__(self) -> str:
        return f"{self.path}:{self.line}: [{self.kind}] {self.detail}"


def strip_comments_and_strings(text: str) -> str:
    """Blank out comments and string literals, keeping newlines so offsets and lines stay valid.

    Code interpolated into a single-line string (`\\(error)`) is kept: an error put into a message
    that is returned or shown is handed on. Multi-line string literals are blanked whole.
    """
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
            out.append(blank(text[i:j]))
            i = j
        elif text[i] == '"':
            # Keep interpolated code (`\(error)`): a failure handed on in a message is used.
            out.append(" ")
            j = i + 1
            while j < n and text[j] not in '"\n':
                if text.startswith("\\(", j):
                    depth, k = 1, j + 2
                    while k < n and depth and text[k] != "\n":
                        depth += {"(": 1, ")": -1}.get(text[k], 0)
                        k += 1
                    out.append("  " + text[j + 2:k - 1] + " ")
                    j = k
                elif text[j] == "\\":
                    out.append(blank(text[j:j + 2]))
                    j += 2
                else:
                    out.append(" ")
                    j += 1
            if j < n and text[j] == '"':
                out.append(" ")
                j += 1
            i = j
        else:
            out.append(text[i])
            i += 1
    return "".join(out)


def block_end(code: str, open_brace: int) -> int:
    """Index of the brace closing the block that opens at ``open_brace``."""
    depth = 0
    for j in range(open_brace, len(code)):
        if code[j] == "{":
            depth += 1
        elif code[j] == "}":
            depth -= 1
            if depth == 0:
                return j
    return len(code)


def without_calls(body: str, pattern: re.Pattern[str]) -> str:
    """``body`` with every call matched by ``pattern`` (and its parenthesised arguments) removed."""
    out, i = [], 0
    for match in pattern.finditer(body):
        if match.start() < i:
            continue
        out.append(body[i:match.start()])
        depth, j = 0, match.end() - 1
        while j < len(body):
            if body[j] == "(":
                depth += 1
            elif body[j] == ")":
                depth -= 1
                if depth == 0:
                    break
            j += 1
        i = j + 1
    out.append(body[i:])
    return "".join(out)


def catch_reports(head: str, body: str, reports_re: re.Pattern[str] = _REPORTS) -> bool:
    """Whether a catch body reports its failure."""
    if reports_re.search(body):
        return True
    name = "error"
    bare = _BARE_HEAD.match(head.strip())
    if bare:
        name = bare.group("name")
    rest = without_calls(body, _STDERR_ONLY)
    if _FAILURE_STATE.search(rest):
        return True
    return re.search(rf"(?<![\w$.]){re.escape(name)}\b", rest) is not None


def scan_file(path: str, text: str, reports_re: re.Pattern[str] = _REPORTS) -> list[Finding]:
    code = strip_comments_and_strings(text)
    findings: list[Finding] = []

    def line_of(pos: int) -> int:
        return code.count("\n", 0, pos) + 1

    for match in _CATCH.finditer(code):
        head = match.group("head").strip()
        if head and not _BARE_HEAD.match(head):
            continue
        open_brace = match.end() - 1
        close = block_end(code, open_brace)
        body = code[open_brace + 1:close]
        if _HANDLED.search(text[open_brace:close]):
            continue
        if not catch_reports(head, body, reports_re):
            findings.append(Finding(path, line_of(match.start()), "catch",
                                    "the caught error is neither thrown, logged nor handed on"))

    defers = [(m.end() - 1, block_end(code, m.end() - 1)) for m in _DEFER.finditer(code)]
    for match in _TRY_IO.finditer(code):
        if any(start < match.start() < end for start, end in defers):
            continue
        line_rest = code[match.end():code.find("\n", match.end())]
        if match.group(0).endswith("decode(") and "from:" not in line_rest:
            continue  # a Decodable container probing a type (`c.decode(String.self)`), not a read
        findings.append(Finding(path, line_of(match.start()), "try?",
                                f"try? discards the failure of `{match.group(0)[4:].strip()}`"))
    return sorted(findings, key=lambda f: (f.line, f.kind))


def scan(root: Path, area: AreaConfig = AREAS["library"]) -> list[Finding]:
    findings: list[Finding] = []
    for file in sorted((root / area.scope).rglob("*.swift")):
        rel = file.relative_to(root).as_posix()
        findings += scan_file(rel, file.read_text(encoding="utf-8"), area.reports_re)
    return findings


def counts(findings: list[Finding]) -> dict[str, int]:
    result: dict[str, int] = {}
    for finding in findings:
        result[finding.path] = result.get(finding.path, 0) + 1
    return dict(sorted(result.items()))


def check(findings: list[Finding], baseline: dict[str, int],
          area: AreaConfig = AREAS["library"]) -> list[str]:
    problems = []
    current = counts(findings)
    for path, count in current.items():
        recorded = baseline.get(path, 0)
        if count > recorded:
            listed = [str(f) for f in findings if f.path == path]
            problems.append(f"{path}: {count} unreported failure(s) (baseline {recorded}). "
                            + area.how_to_fix + "\n      " + "\n      ".join(listed))
    for path, recorded in baseline.items():
        now = current.get(path, 0)
        if now < recorded:
            problems.append(f"{path}: now {now} (baseline {recorded}); tighten the baseline with "
                            f"`{area.update_cmd}`.")
    return problems


def check_not_raised(baseline: dict[str, int], base: dict[str, int],
                     area: AreaConfig = AREAS["library"]) -> list[str]:
    """The baseline may not gain entries or raise one relative to the target branch."""
    problems = []
    for path, value in baseline.items():
        if path not in base:
            problems.append(f"baseline: new entry {path} ({value}); the baseline only shrinks. "
                            + area.how_to_fix)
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
    parser.add_argument("--area", choices=sorted(AREAS), default="library")
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--base-baseline", type=Path)
    parser.add_argument("--update-baseline", action="store_true")
    args = parser.parse_args(argv)
    area = AREAS[args.area]
    baseline_path = args.baseline or args.root / area.baseline
    try:
        baseline = load(baseline_path) if baseline_path.exists() else {}
        base = load(args.base_baseline) if args.base_baseline else None
        findings = scan(args.root, area)
    except (OSError, ValueError, UnicodeDecodeError) as error:
        print(f"check_library_failures_reported: {error}", file=sys.stderr)
        return 2

    current = counts(findings)
    if args.update_baseline:
        grown = [p for p in check(findings, baseline, area) if "tighten the baseline" not in p]
        if grown and baseline_path.exists():
            print("Refusing to update the baseline; it may only shrink:")
            print("\n".join(f"  - {p}" for p in grown))
            return 1
        baseline_path.write_text(json.dumps(current, indent=2) + "\n", encoding="utf-8")
        print(f"Wrote {baseline_path}: {sum(current.values())} recorded finding(s).")
        return 0

    problems = check(findings, baseline, area)
    if base is not None:
        problems += check_not_raised(baseline, base, area)
    if problems:
        print(f"{area.name} failure-reporting check failed (area rule {area.rule_id}, "
              f"{area.doc}):")
        print("\n".join(f"  - {p}" for p in problems))
        return 1
    print(f"{area.name} failure-reporting check: OK ({sum(current.values())} recorded finding(s) in "
          f"the baseline, none new).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
