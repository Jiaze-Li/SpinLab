#!/usr/bin/env python3
"""Reject wall-clock wait deadlines and wall-clock perf assertions in Tests/.

Under full parallel test runs (or OS background deprioritization such as macOS Game Mode),
a wall-clock deadline measures the scheduler queue rather than the operation under test.
Use `MainActorPolling.wait` / `MainActorPolling.waitRunLoop` (turn budgets) for main-actor
waits, an attempt counter for non-main-actor waits, or `CLOCK_THREAD_CPUTIME_ID` for CPU
regression guards.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

EXEMPT_RELATIVE_PATHS = frozenset({
    "Tests/SpinLabAppTests/Support/MainActorPolling.swift",
})

_CLOCK_READING = (
    r"(?:"
    r"Date\(\)"
    r"|Date\.now\b"
    r"|ContinuousClock\.now\b"
    r"|SuspendingClock\.now\b"
    r"|DispatchTime\.now\(\)(?:\.uptimeNanoseconds\b)?"
    r"|CFAbsoluteTimeGetCurrent\(\)"
    r"|ProcessInfo\.processInfo\.systemUptime\b"
    r")"
)
_CLOCK_COMPARISON = (
    rf"(?:{_CLOCK_READING}\s*(?:[<>]=?)|(?:[<>]=?)\s*{_CLOCK_READING})"
)

# Each rule: (id, compiled regex applied line-by-line after stripping comments, message)
LINE_RULES: tuple[tuple[str, re.Pattern[str], str], ...] = (
    (
        "timeout-ms",
        re.compile(r"\btimeoutMS\b"),
        "use a poll/attempt count (`polls:`) with `MainActorPolling` instead of `timeoutMS`",
    ),
    (
        "dispatch-deadline",
        re.compile(r"\bDispatchTime\.now\(\)\.uptimeNanoseconds\s*[+<>=]"),
        "use `MainActorPolling.wait` (turn budget) instead of a `DispatchTime` deadline",
    ),
    (
        "continuous-clock-deadline",
        re.compile(r"\b(?:ContinuousClock|SuspendingClock)\.now\s*\+"),
        "use `MainActorPolling.wait` (turn budget) instead of a `ContinuousClock`/`SuspendingClock` deadline",
    ),
    (
        "date-deadline-var",
        re.compile(r"\bdeadline\s*=\s*(?:Date\(\)|Date\.now)\.addingTimeInterval\("),
        "use `MainActorPolling.wait` or `MainActorPolling.waitRunLoop` instead of a `Date` deadline",
    ),
    (
        "wall-clock-loop-guard",
        re.compile(rf"\b(?:while|guard)\b[^\n{{]*{_CLOCK_COMPARISON}"),
        "use `MainActorPolling.wait` / `MainActorPolling.waitRunLoop` (turn budget) instead of looping/guarding on a wall-clock comparison",
    ),
    (
        "while-elapsed",
        re.compile(r"\bwhile\s+elapsed\s*<=?\s*deadline\b"),
        "use `MainActorPolling.wait` (turn budget) instead of a simulated `elapsed <= deadline` loop",
    ),
    (
        "wall-clock-elapsed-assert",
        re.compile(r"\b(?:Date\(\)|Date\.now)\.timeIntervalSince\("),
        "avoid wall-clock elapsed assertions (`Date().timeIntervalSince(...)`); use calling-thread CPU time (`CLOCK_THREAD_CPUTIME_ID`) or a structural check",
    ),
)

_COMMENT_OR_STRING = re.compile(
    r"//[^\n]*|/\*.*?\*/|\"\"\"(?:.|\n)*?\"\"\"|\"(?:\\.|[^\"\\])*\"",
    re.DOTALL,
)


def strip_comments_and_strings(text: str) -> str:
    """Replace comments and string literals with spaces while preserving line numbers."""
    def _blank(match: re.Match[str]) -> str:
        s = match.group(0)
        return "".join("\n" if ch == "\n" else " " for ch in s)

    return _COMMENT_OR_STRING.sub(_blank, text)


def scan_file(path: Path, rel: str) -> list[str]:
    if rel in EXEMPT_RELATIVE_PATHS:
        return []
    text = path.read_text(encoding="utf-8", errors="replace")
    cleaned = strip_comments_and_strings(text)
    violations: list[str] = []
    for lineno, line in enumerate(cleaned.splitlines(), start=1):
        for rule_id, pattern, message in LINE_RULES:
            if pattern.search(line):
                violations.append(f"{rel}:{lineno}: [{rule_id}] {message}")
    return violations


def scan_root(root: Path) -> list[str]:
    tests_dir = root / "Tests"
    if not tests_dir.is_dir():
        return [f"Tests directory not found under {root}"]
    violations: list[str] = []
    for swift_file in sorted(tests_dir.rglob("*.swift")):
        rel = swift_file.relative_to(root).as_posix()
        violations.extend(scan_file(swift_file, rel))
    return violations


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path("."), help="Repository root")
    args = parser.parse_args(argv)

    violations = scan_root(args.root.resolve())
    if violations:
        print("Wall-clock deadline / timing assertions found in Tests/:", file=sys.stderr)
        for v in violations:
            print(f"  {v}", file=sys.stderr)
        return 1
    print("OK: no wall-clock wait deadlines or elapsed assertions in Tests/.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
