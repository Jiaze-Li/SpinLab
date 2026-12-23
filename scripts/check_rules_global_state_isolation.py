#!/usr/bin/env python3
"""Keep tests independent of the process-global Rules state that other suites change.

In `Tests/`, `RuleLoader` state (`RuleLoader.configure`, `RuleLoader.storeCached`,
`withTempRulesBook`, `withSeededRulesBook`, `withUnconfiguredRules`, `SpinLabAppState(...)`,
`prepareAndConfigureRuleLoader()`, `configureRulesLikeTheApp()`) is process-global.
`.serialized` only orders tests inside one suite; different suites still run concurrently and
overwrite each other's Rules configuration.

- Every Swift Testing `@Suite` that uses any global Rules mutator must carry `.rulesGlobalState`
  in its `@Suite(...)` attribute.
- Every `XCTestCase` method (or helper outside a `.rulesGlobalState` `@Suite`) that uses a
  global Rules mutator must wrap it in `withRulesGlobalState { ... }` or acquire
  `RulesGlobalStateGate.shared.acquire()` in that function.
- Outside the gate, a test may not read the global rules either: a call listed in `READERS` that
  falls back to them must be given fixed rules (`FixedRules.bundled`, or another
  `InlineRuleProvider`), and `SpinLabRuleProvider.shared` / `RuleLoader.shared` may not be used.

Limit: only readers named in the test itself are seen. Code that reaches the global rules inside
the app (for example a `LibraryFeatureStore()` that goes on to sync) is not.

`Tests/SpinLabAppTests/Support/RulesGlobalStateTrait.swift` and
`Tests/SpinLabAppTests/Support/RulesTestHarness.swift` define the gate and helpers and are
allowed by contract.

Usage: check_rules_global_state_isolation.py [--root DIR]
Exit 0 = ok, 1 = violations, 2 = tool error.
"""
from __future__ import annotations

import argparse
import re
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

ALLOWED_FILES: dict[str, str] = {
    "Tests/SpinLabAppTests/Support/RulesGlobalStateTrait.swift": "defines the gate, trait, and helper",
    "Tests/SpinLabAppTests/Support/RulesTestHarness.swift": "defines withTempRulesBook/withSeededRulesBook/withUnconfiguredRules",
}

MUTATORS: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("RuleLoader.configure", re.compile(r"\bRuleLoader\.configure\s*\(")),
    ("RuleLoader.storeCached", re.compile(r"\bRuleLoader\.storeCached\s*\(")),
    ("withTempRulesBook", re.compile(r"\bwithTempRulesBook\s*(?:[\(\{])")),
    ("withSeededRulesBook", re.compile(r"\bwithSeededRulesBook\s*(?:[\(\{])")),
    ("withUnconfiguredRules", re.compile(r"\bwithUnconfiguredRules\s*(?:[\(\{])")),
    ("SpinLabAppState", re.compile(r"\bSpinLabAppState\s*(?:\.init\s*)?\(")),
    ("prepareAndConfigureRuleLoader", re.compile(r"\bprepareAndConfigureRuleLoader\s*\(")),
    ("configureRulesLikeTheApp", re.compile(r"\bconfigureRulesLikeTheApp\s*\(")),
)

# Calls that read the global rules unless the given argument label supplies fixed ones.
READERS: tuple[tuple[str, re.Pattern[str], str], ...] = tuple(
    (name, re.compile(rf"\b{re.escape(name)}\s*(?:\.init\s*)?\("), label)
    for name, label in (
        ("NativeSampleCreationService", "ruleProvider"),
        ("LibraryDiffEngine", "ruleProvider"),
        ("RegistrySampleCreator", "service"),
        ("DefaultRuleRuntimeCapability", "ruleProvider"),
        ("RegistryGrowthMutationService", "ruleProvider"),
        ("RegistryGrowthImportPlanner", "ruleProvider"),
        ("ObsidianVaultParser", "ruleProvider"),
        ("ImportPipeline", "ruleProvider"),
        ("NativeSampleSubstrateChoices.current", "provider"),
        ("BatchPrefixes.current", "provider"),
    )
)
_SHARED_RULES_RE = re.compile(r"\b(SpinLabRuleProvider|RuleLoader)\.shared\b")

_TYPE_DECL_RE = re.compile(
    r"(?P<attrs>(?:@\w+(?:\([^)]*\))?\s*)*)"
    r"(?:(?:public|internal|private|fileprivate|package|final|nonisolated|indirect)\s+)*"
    r"(?P<kind>struct|class|enum|actor|extension)\s+(?P<name>[A-Za-z_][\w.]*)"
    r"(?P<header>[^{;]*)\{",
    re.S,
)
_SUITE_ATTR_RE = re.compile(r"@Suite(?:\s*\((?P<args>[^)]*)\))?", re.S)
_FUNC_DECL_RE = re.compile(r"\bfunc\s+(?P<name>[A-Za-z_]\w*)\s*(?:<[^>]*>)?\s*\([^)]*\)[^{]*\{", re.S)
_WITH_GATE_RE = re.compile(r"\bwithRulesGlobalState\s*(?:\([^)]*\))?\s*\{", re.S)
_ACQUIRE_GATE_RE = re.compile(r"\bRulesGlobalStateGate\.shared\.acquire\s*\(\s*\)")

HOW_TO_FIX = (
    "Tag Swift Testing suites with `@Suite(..., .rulesGlobalState)`. "
    "For XCTestCase methods or helpers outside a tagged suite, wrap the mutating code in "
    "`await withRulesGlobalState { ... }` (from Tests/SpinLabAppTests/Support/RulesGlobalStateTrait.swift). "
    "Code that only reads the rules ('reads global rules') should get fixed ones instead, for example "
    "`LibraryDiffEngine(ruleProvider: FixedRules.bundled)`; the gate makes suites wait for each other."
)


@dataclass(frozen=True)
class Finding:
    path: str
    line: int
    mutator: str
    scope: str

    def __str__(self) -> str:
        return f"{self.path}:{self.line}: [{self.mutator}] in untagged scope '{self.scope}'"


def strip_comments_and_strings(text: str) -> str:
    """Blank out comments and string literals, preserving newlines so line numbers stay accurate."""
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
            depth = 1
            j = i + 2
            while j < n and depth > 0:
                if text.startswith("/*", j):
                    depth += 1
                    j += 2
                elif text.startswith("*/", j):
                    depth -= 1
                    j += 2
                else:
                    j += 1
            out.append(blank(text[i:j]))
            i = j
        elif text.startswith('"""', i):
            j = i + 3
            while j < n:
                if text[j] == "\\" and j + 1 < n:
                    j += 2
                elif text.startswith('"""', j):
                    j += 3
                    break
                else:
                    j += 1
            out.append(blank(text[i:j]))
            i = j
        elif text[i] == '"':
            j = i + 1
            while j < n:
                if text[j] == "\\" and j + 1 < n:
                    j += 2
                elif text[j] == '"':
                    j += 1
                    break
                else:
                    j += 1
            out.append(blank(text[i:j]))
            i = j
        else:
            out.append(text[i])
            i += 1
    return "".join(out)


def matching_brace(text: str, open_index: int, pair: str = "{}") -> int:
    """Return index of the bracket closing the one at open_index, or len(text) if unmatched."""
    depth = 0
    for i in range(open_index, len(text)):
        c = text[i]
        if c == pair[0]:
            depth += 1
        elif c == pair[1]:
            depth -= 1
            if depth == 0:
                return i
    return len(text)


def gated_spans(code: str) -> list[tuple[int, int]]:
    """Return [start, end] character spans protected by .rulesGlobalState, withRulesGlobalState, or acquire()."""
    spans: list[tuple[int, int]] = []

    for m in _TYPE_DECL_RE.finditer(code):
        attrs = m.group("attrs")
        suite_match = _SUITE_ATTR_RE.search(attrs)
        if suite_match:
            args = suite_match.group("args") or ""
            if re.search(r"\.rulesGlobalState\b", args):
                open_brace = m.end() - 1
                close_brace = matching_brace(code, open_brace)
                spans.append((open_brace, close_brace))

    for m in _WITH_GATE_RE.finditer(code):
        open_brace = m.end() - 1
        close_brace = matching_brace(code, open_brace)
        spans.append((open_brace, close_brace))

    for m in _FUNC_DECL_RE.finditer(code):
        open_brace = m.end() - 1
        close_brace = matching_brace(code, open_brace)
        if _ACQUIRE_GATE_RE.search(code[open_brace:close_brace]):
            spans.append((open_brace, close_brace))

    return spans


def has_argument(code: str, open_paren: int, label: str) -> bool:
    """Whether the call whose '(' is at open_paren passes `label:` itself, not in a nested call."""
    args = code[open_paren + 1 : matching_brace(code, open_paren, "()")]
    top_level: list[str] = []
    depth = 0
    for c in args:
        depth -= c in ")]}"
        top_level.append(c if depth == 0 else " ")
        depth += c in "([{"
    return re.search(rf"(?:^|,)\s*{label}\s*:", "".join(top_level)) is not None


def global_rule_uses(code: str) -> list[tuple[int, str]]:
    """(position, name) of everything in the code that changes or reads the global rules."""
    uses = [(m.start(), name) for name, pattern in MUTATORS for m in pattern.finditer(code)]
    for name, pattern, label in READERS:
        uses += [
            (m.start(), f"{name} reads global rules")
            for m in pattern.finditer(code)
            if not has_argument(code, m.end() - 1, label)
        ]
    uses += [(m.start(), f"{m.group(1)}.shared reads global rules") for m in _SHARED_RULES_RE.finditer(code)]
    return uses


def enclosing_scope(code: str, pos: int) -> str:
    """Best-effort name of the enclosing type/function declaration for diagnostics."""
    best = "<top-level>"
    for m in _TYPE_DECL_RE.finditer(code):
        open_brace = m.end() - 1
        close_brace = matching_brace(code, open_brace)
        if open_brace <= pos <= close_brace:
            best = m.group("name")
    for m in _FUNC_DECL_RE.finditer(code):
        open_brace = m.end() - 1
        close_brace = matching_brace(code, open_brace)
        if open_brace <= pos <= close_brace:
            if best != "<top-level>":
                return f"{best}.{m.group('name')}"
            return m.group("name")
    return best


def is_in_spans(pos: int, spans: list[tuple[int, int]]) -> bool:
    return any(start <= pos <= end for start, end in spans)


def scan_file(rel_path: str, text: str) -> list[Finding]:
    if rel_path in ALLOWED_FILES:
        return []
    code = strip_comments_and_strings(text)
    spans = gated_spans(code)
    findings: list[Finding] = []
    for pos, name in global_rule_uses(code):
        if is_in_spans(pos, spans):
            continue
        line = code.count("\n", 0, pos) + 1
        scope = enclosing_scope(code, pos)
        findings.append(Finding(path=rel_path, line=line, mutator=name, scope=scope))
    return sorted(findings, key=lambda f: (f.path, f.line, f.mutator))


def scan_repo(root: Path) -> list[Finding]:
    tests_dir = root / "Tests"
    if not tests_dir.is_dir():
        return []
    findings: list[Finding] = []
    for path in sorted(tests_dir.rglob("*.swift")):
        rel = path.relative_to(root).as_posix()
        text = path.read_text(encoding="utf-8", errors="replace")
        findings.extend(scan_file(rel, text))
    return findings


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT, help="Repository root directory")
    args = parser.parse_args(argv)

    root = args.root.resolve()
    if not root.is_dir():
        print(f"error: root directory does not exist: {root}", file=sys.stderr)
        return 2

    findings = scan_repo(root)
    if findings:
        print("Global Rules state isolation violations found:")
        for f in findings:
            print(f"  {f}")
        print(f"\nHow to fix: {HOW_TO_FIX}")
        return 1
    print("OK: every use of the global Rules state in Tests/ holds the Rules gate.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
