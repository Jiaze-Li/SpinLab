#!/usr/bin/env python3
"""Unused-code guard (docs/architecture/INDEX.md rule 6a): code nobody uses is deleted.

What it finds: types, functions, initialisers, properties and enum cases in the product sources
(``Sources/``) that no product code uses. The scan is Periphery (https://github.com/peripheryapp/
periphery), which reads the compiler's index of the product targets. Test targets are not
indexed, so code that only tests call counts as unused as well: product code does not need it.
A property that is set but never read is reported too. Code under ``Tests/`` is not checked.

What it does not report, because the code is used from outside the source: conformances to
system protocols (``NSWindowDelegate`` methods, SwiftUI ``body``, ``Codable`` members and
coding keys), ``@main`` entry points, implementations of protocol requirements that are used,
``@objc`` members reached through selectors, and SwiftUI previews. Unused function parameters
and unused imports are left to the compiler. A file is not reported as such; when everything in
it is unused, each declaration is.

What it cannot see: code reached only by name at run time (``NSClassFromString``, key paths
built from strings) would be reported although it is used; there is none in SpinLab today. A
declaration that only unused code uses is reported together with that code, so delete them
together.

A declaration that is used only from outside Swift (a script reading the source text, for
example) is listed in scripts/unused_code_allowlist.json with the script that reads it
(``read_by``) and the reason; the check fails when that script no longer mentions the
declaration. The list only shrinks: ``--base-allowlist`` is the list on the target branch, no
entry may be new there, and an entry that no longer matches a finding must be removed. New code
that a script needs is reached from Swift instead, so the list does not grow.

Every current finding is recorded in scripts/unused_code_baseline.json (declaration -> count),
which only shrinks: no new declaration may appear, a count may not grow, and a stale entry must
be tightened with ``--update-baseline`` (which writes a missing baseline from scratch, for
the first run only). ``--base-baseline`` is the baseline on the target
branch; no entry may be new or higher than there. Entries are keyed by the compiler's symbol
name (USR), so moving a file does not change them (a private declaration's key names its file
instead of the machine-specific hash, so renaming that file does).

Results can differ between Xcode versions. CI (Controls Contract Guard, Xcode pinned in
.github/workflows/controls-contract-guard.yml) is authoritative; if a local run with another Xcode
disagrees, go by the CI message. Upgrading that Xcode is a pull request of its own that also
brings this check's baseline in line with the new version.

Without ``--results`` the script builds the product targets with an index store
(``swift build --build-system native``; the default build system writes no index store) into
``.build/unused-code`` and runs ``periphery scan``. It needs macOS, Xcode and Periphery
(``PERIPHERY`` or ``periphery`` on ``PATH``); CI installs the pinned release.

Usage: check_unused_code.py [--root DIR] [--results PERIPHERY_JSON] [--baseline FILE]
                            [--base-baseline FILE] [--allowlist FILE] [--base-allowlist FILE]
                            [--update-baseline]
Exit 0 = ok, 1 = violations, 2 = tool error.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BASELINE = "scripts/unused_code_baseline.json"
ALLOWLIST = "scripts/unused_code_allowlist.json"
SCRATCH = ".build/unused-code"

HOW_TO_FIX = ("Delete it (and whatever only it used). If it has a real use, call it from product "
              "code; code that only tests call is unused too. Never add it to the baseline; see "
              "docs/architecture/INDEX.md rule 6a.")

# Periphery options: the single place that says what counts as used.
PERIPHERY_OPTIONS = [
    "--exclude-tests",                      # test-only use does not count as use
    "--retain-codable-properties",          # Codable members belong to the data format
    "--retain-swift-ui-previews",           # previews are used by Xcode
    "--retain-unused-protocol-func-params",
    "--disable-unused-import-analysis",     # imports and parameters are not code to delete
    "--disable-redundant-public-analysis",  # access levels are not unused code
    "--disable-update-check",
    "--relative-results",
    "--format", "json",
    "--quiet",
]

SKIPPED_KINDS = {"var.parameter", "module"}

# A private declaration's symbol name carries a discriminator hashed from the file's absolute
# path (``33_<32 hex digits>LL``), so it differs between machines. It is replaced by the file name.
_PRIVATE_DISCRIMINATOR = re.compile(r"\d+_[0-9A-F]{32}(?=LL)")

KIND_NAMES = {
    "class": "class", "struct": "struct", "enum": "enum", "protocol": "protocol",
    "typealias": "typealias", "associatedtype": "associated type", "enumelement": "enum case",
    "function.constructor": "initialiser", "function.free": "function",
    "function.method.instance": "method", "function.method.static": "static method",
    "function.method.class": "class method", "function.operator": "operator",
    "function.subscript": "subscript", "var.instance": "property", "var.static": "static property",
    "var.class": "class property", "var.global": "global variable",
}


@dataclass(frozen=True)
class Finding:
    key: str
    location: str
    description: str


def describe(item: dict) -> str:
    kind = KIND_NAMES.get(item["kind"], item["kind"])
    if "assignOnlyProperty" in item.get("hints", []):
        kind += " (set but never read)"
    return f"{kind} {item['name']}"


def findings_from(items: list[dict]) -> list[Finding]:
    found = []
    for item in items:
        if item.get("kind") in SKIPPED_KINDS:
            continue
        location = item.get("location", "")
        if not location.startswith("Sources/"):
            continue
        usr = (item.get("ids") or [""])[0]
        if not usr:
            raise ValueError(f"periphery result without a symbol id: {item}")
        file_name = location.split(":", 1)[0].rsplit("/", 1)[-1]
        usr = _PRIVATE_DISCRIMINATOR.sub(f"<{file_name}>", usr)
        description = describe(item)
        found.append(Finding(f"{description} @ {usr}", location, description))
    return sorted(found, key=lambda f: (f.location, f.key))


def counts(found: list[Finding]) -> dict[str, int]:
    result: dict[str, int] = {}
    for finding in found:
        result[finding.key] = result.get(finding.key, 0) + 1
    return dict(sorted(result.items()))


def check(found: list[Finding], baseline: dict[str, int]) -> list[str]:
    problems = []
    current = counts(found)
    for key, count in current.items():
        recorded = baseline.get(key, 0)
        if count > recorded:
            where = ", ".join(f.location for f in found if f.key == key)
            description = next(f.description for f in found if f.key == key)
            problems.append(f"{where}: unused {description}. " + HOW_TO_FIX)
    for key, recorded in baseline.items():
        if current.get(key, 0) < recorded:
            problems.append(f"`{key}` is no longer unused (deleted or now used); tighten the "
                            f"baseline with `python3 scripts/check_unused_code.py "
                            f"--update-baseline`.")
    return problems


def check_not_raised(baseline: dict[str, int], base: dict[str, int]) -> list[str]:
    """The baseline may not gain entries or raise one relative to the target branch."""
    problems = []
    for key, value in baseline.items():
        if key not in base:
            problems.append(f"baseline: new entry `{key}`; the baseline only shrinks. " + HOW_TO_FIX)
        elif value > base[key]:
            problems.append(f"baseline: entry `{key}` raised from {base[key]} to {value}; the "
                            f"baseline only shrinks.")
    return problems


def load_allowlist(path: Path) -> dict[str, dict[str, str]]:
    data = json.loads(path.read_text(encoding="utf-8"))
    ok = isinstance(data, dict) and all(
        isinstance(v, dict) and set(v) == {"read_by", "reason"}
        and all(isinstance(v[f], str) and v[f].strip() for f in v) for v in data.values())
    if not ok:
        raise ValueError(f"{path}: expected a JSON object of declaration -> "
                         f"{{\"read_by\": script path, \"reason\": text}} (both non-empty)")
    return data


def declared_name(key: str) -> str:
    """``method foo(_:) @ s:...`` -> ``foo``."""
    return key.split(" @ ", 1)[0].rsplit(" ", 1)[-1].split("(", 1)[0]


def apply_allowlist(found: list[Finding], allowlist: dict[str, dict[str, str]],
                    base: dict[str, dict[str, str]] | None,
                    root: Path) -> tuple[list[Finding], list[str]]:
    """Drop allowlisted findings. Every entry must still match a finding, the script it names
    must still mention the declaration, and against the target branch the list may not grow."""
    problems = []
    keys = {f.key for f in found}
    for key, entry in allowlist.items():
        if key not in keys:
            problems.append(f"allowlist: `{key}` is no longer reported (deleted, renamed or now "
                            f"used); remove it from {ALLOWLIST}.")
        script = root / entry["read_by"]
        name = declared_name(key)
        if not script.is_file() or name not in script.read_text(encoding="utf-8"):
            problems.append(f"allowlist: `{key}` says {entry['read_by']} reads it, but that file "
                            f"does not mention `{name}`; delete the declaration (and its entry) "
                            f"or correct `read_by`.")
        if base is not None and key not in base:
            problems.append(f"allowlist: new entry `{key}`; the allowlist only shrinks. Reach "
                            f"the code from Swift instead, or delete it.")
    return [f for f in found if f.key not in allowlist], problems


def load(path: Path) -> dict[str, int]:
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict) or not all(isinstance(v, int) for v in data.values()):
        raise ValueError(f"{path}: expected a JSON object of declaration -> count")
    return data


def periphery_binary() -> str:
    binary = os.environ.get("PERIPHERY") or shutil.which("periphery")
    if not binary:
        raise ValueError("periphery not found; install it (`brew install periphery`) or set "
                         "PERIPHERY to its path")
    return binary


def scan(root: Path) -> list[dict]:
    """Build the product targets with an index store and run Periphery on it."""
    binary = periphery_binary()
    scratch = root / SCRATCH
    build = ["swift", "build", "--build-system", "native", "--scratch-path", str(scratch),
             "--enable-index-store"]
    tests = subprocess.run(["swift", "build", "--build-tests"], cwd=root, capture_output=True, text=True)
    lines = [l for l in (tests.stdout + tests.stderr).splitlines() if "error:" in l]
    print("DEBUG build-tests rc", tests.returncode, "errors", len(lines))
    print("\n".join(lines[:200]))
    result = subprocess.run(build, cwd=root, capture_output=True, text=True)
    if result.returncode != 0:
        raise ValueError("swift build failed:\n" + (result.stdout + result.stderr)[-4000:])
    store = scratch / "debug" / "index" / "store"
    if not store.is_dir():
        raise ValueError(f"{store}: no index store after the build")
    command = [binary, "scan", "--project-root", str(root), "--index-store-path", str(store),
               *PERIPHERY_OPTIONS]
    result = subprocess.run(command, cwd=root, capture_output=True, text=True)
    if result.returncode != 0:
        raise ValueError("periphery scan failed:\n" + (result.stdout + result.stderr)[-4000:])
    return json.loads(result.stdout or "[]")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--results", type=Path, help="Periphery JSON results instead of a scan")
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--base-baseline", type=Path)
    parser.add_argument("--allowlist", type=Path)
    parser.add_argument("--base-allowlist", type=Path)
    parser.add_argument("--update-baseline", action="store_true")
    args = parser.parse_args(argv)
    root = args.root.resolve()
    baseline_path = args.baseline or root / BASELINE
    try:
        baseline = load(baseline_path) if baseline_path.exists() else {}
        base = load(args.base_baseline) if args.base_baseline else None
        allowlist_path = args.allowlist or root / ALLOWLIST
        allowlist = load_allowlist(allowlist_path) if allowlist_path.exists() else {}
        base_allowlist = load_allowlist(args.base_allowlist) if args.base_allowlist else None
        if args.results:
            items = json.loads(args.results.read_text(encoding="utf-8"))
        else:
            items = scan(root)
        if not isinstance(items, list):
            raise ValueError("periphery results: expected a JSON list")
        found, allowlist_problems = apply_allowlist(findings_from(items), allowlist,
                                                    base_allowlist, root)
    except (OSError, ValueError, KeyError) as error:
        print(f"check_unused_code: {error}", file=sys.stderr)
        return 2

    current = counts(found)
    if args.update_baseline:
        if allowlist_problems:
            print("Fix the allowlist first:")
            print("\n".join(f"  - {p}" for p in allowlist_problems))
            return 1
        grown = [p for p in check(found, baseline) if "tighten the baseline" not in p]
        if grown and baseline_path.exists():
            print("Refusing to update the baseline; it may only shrink:")
            print("\n".join(f"  - {p}" for p in grown))
            return 1
        baseline_path.write_text(json.dumps(current, indent=2, ensure_ascii=False) + "\n",
                                 encoding="utf-8")
        print(f"Wrote {baseline_path}: {sum(current.values())} recorded unused declarations.")
        return 0

    problems = allowlist_problems + check(found, baseline)
    if base is not None:
        problems += check_not_raised(baseline, base)
    if problems:
        print("Unused-code check failed (rule 6a, docs/architecture/INDEX.md):")
        print("\n".join(f"  - {p}" for p in problems))
        return 1
    print(f"Unused-code check: OK ({sum(current.values())} recorded unused declarations in the "
          f"baseline, none new).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
