#!/usr/bin/env python3
"""Run the Python suite (scripts/tests), split between GitHub's Linux machines and a Mac.

Almost every test runs on GitHub (`.github/workflows/python-suite.yml`). MAC_ONLY names the few that
need Jack's Mac, and says which changed files call for each. Most changes call for none, so `--final` then
needs no Mac at all. ELSEWHERE names the tests that other jobs already run. No test can drop out: a skipped test,
and a name in the lists that no longer exists, fails the place that is responsible for it.

Usage: python3 scripts/run_python_tests.py --final   (after the review passed)
           asks for GitHub's result for this commit, then runs what this change needs from the Mac
           (a session without Swift stops there and names the tests that still have to run on Jack's Mac)
       python3 scripts/run_python_tests.py --linux   (the GitHub part)
       ... --final --without-review "<why>", --diagnostic --reason "<why>"   (the whole suite here)
See TESTING_STRATEGY.md. Each test file runs in a pytest process of its own, several at once.
SPINLAB_PYTHON_TEST_WORKERS sets how many files run at once (default: half the CPU cores, at most
4; 1 runs them one after the other).
"""
from __future__ import annotations

import concurrent.futures as cf
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from run_tests_in_parallel import load_json, save_json, slowest_first  # noqa: E402


def format_loadavg() -> str:
    try:
        one, five, fifteen = os.getloadavg()
        return f"{one:.2f}/{five:.2f}/{fifteen:.2f}"
    except (OSError, AttributeError):
        return "unknown"

TESTS = Path(__file__).resolve().parent / "tests"
TIMES_FILE = Path.home() / ".cache" / "spinlab" / "python-test-times.json"

# What the phone page tests load: the page, the desktop's side of a phone entry, the export and the harnesses.
PHONE = re.compile(r"phone|mobile|photo|new.?sample|op-crypto|growth-form|WebLibraryTemplate/(app|index|sw|site-nav|raw-plots|overview|combined-figures)"
                   r"|WebLibraryBackend/|export_static_library|web_library_export/|start_chrome|run_python_tests\.py|python-suite\.yml", re.I)
GITHUB_MAC = "runs Swift and Chrome on GitHub Mac"
OLD_BASH = "the app runs the publish script in macOS's own, older bash"
# Test -> (why it needs Jack's Mac, the changed files that call for it).
MAC_ONLY: dict[str, tuple[str, re.Pattern[str]]] = {}
# The 3 Swift+Chrome mobile E2E tests run on GitHub's Mac inside .github/workflows/python-suite.yml.
MOBILE_E2E = {
    "test_mobile_browser_e2e.py::test_mobile_phase1_chrome_e2e_and_fault_injection": (GITHUB_MAC, PHONE),
    "test_mobile_note_e2e.py::test_mobile_phase3_note_chrome_e2e": (GITHUB_MAC, PHONE),
    "test_mobile_result_e2e.py::test_mobile_phase2_result_chrome_e2e": (GITHUB_MAC, PHONE),
}
# These run on GitHub Linux too, and on GitHub's Mac (`.github/workflows/python-suite.yml`, job `mac-python`) when a
# changed file calls for them.
MAC_PYTHON = {
    "test_test_files.py": (
        "deleting test files has a macOS branch",
        re.compile(r"scripts/(tests/test_)?test_files|run_python_tests\.py|python-suite\.yml"),
    ),
    "test_web_library_publish_guards.py::test_publish_script_pushes_to_local_remote_then_reports_no_changes": (
        OLD_BASH,
        re.compile(r"scripts/publish_web_library\.sh|run_python_tests\.py|python-suite\.yml"),
    ),
}
# These need a Mac, and a job on GitHub's Mac runs them (.github/workflows/controls-contract-guard.yml).
ELSEWHERE = {
    "test_check_unused_code.py::FixtureScanTests::test_only_unused_and_test_only_code_is_reported":
        "Controls Contract, on every pull request that changes code",
    "test_swift_test_watchdog.py::SwiftTestWatchdogTests::"
    "test_stuck_child_and_descendant_captures_live_mac_sample_and_cleans_up":
        "daily, and scripts/delivery_checks asks for it when its script changes",
}
# These run `swift build` or `swift test` in this checkout. SwiftPM lets one of them at a time use .build,
# until its tests end, and the others would use up their own time limits waiting. So they run in turn.
SWIFTPM = {"test_mobile_browser_e2e.py", "test_mobile_note_e2e.py",
           "test_mobile_result_e2e.py"}


def changed_files(base: str | None = None) -> list[str]:
    def git(*args: str) -> str:
        return subprocess.check_output(["git", *args], text=True)
    ref = base if base is not None else git("merge-base", "origin/main", "HEAD").strip()
    return git("diff", "--name-only", "--no-renames", ref, "HEAD").splitlines()


def needed_on_mac(changed: list[str]) -> list[str]:
    """The Mac's tests that one of the changed files calls for."""
    code = [path for path in changed if not path.endswith(".md")]
    return [test for test, (_, calls) in MAC_ONLY.items() if any(map(calls.search, code))]


def needed_mac_python(changed: list[str]) -> list[str]:
    """The GitHub Mac macOS Python tests that one of the changed files calls for."""
    code = [path for path in changed if not path.endswith(".md")]
    return [test for test, (_, calls) in MAC_PYTHON.items() if any(map(calls.search, code))]


def needed_mobile_e2e(changed: list[str]) -> list[str]:
    """The GitHub Mac mobile E2E tests that one of the changed files calls for."""
    code = [path for path in changed if not path.endswith(".md")]
    return [test for test, (_, calls) in MOBILE_E2E.items() if any(map(calls.search, code))]


def pytest_targets(part: str, files: dict[str, Path], needed: list[str]) -> dict[str, list[str]]:
    """What pytest gets for each file: the whole file, or only what this place is responsible for."""
    if part == "all":
        return {name: [str(path)] for name, path in files.items()}
    targets: dict[str, list[str]] = {}
    if part in ("mac", "mobile-e2e", "mac-python"):
        for test in needed:
            targets.setdefault(test.split("::")[0], []).append(str(TESTS / test))
        return targets
    for name, path in files.items():
        away = [f"--deselect=scripts/tests/{test}" for test in [*MAC_ONLY, *MOBILE_E2E, *ELSEWHERE] if test.startswith(name + "::")]
        targets[name] = [str(path), *away]
    return targets


def shortfall(targets: list[str], code: int, counts: dict[str, int]) -> str | None:
    """Why a file did not run every test this place is responsible for, or None."""
    away = sum(t.startswith("--deselect=") for t in targets)
    # pytest counts the tests it really left out, not the arguments: a renamed test is not among them.
    if counts.get("deselected", 0) != away:
        return f"MAC_ONLY, MOBILE_E2E and ELSEWHERE name {away} of its tests, pytest found {counts.get('deselected', 0)}"
    if counts.get("skipped") or counts.get("xfailed") or counts.get("xpassed"):
        return "a test was skipped here, and nothing else runs it"
    if code == 0 and not counts.get("passed"):
        return "no test ran"
    return None


def default_workers() -> int:
    env = os.environ.get("SPINLAB_PYTHON_TEST_WORKERS")
    if env:
        return max(1, int(env))
    return max(1, min(4, (os.cpu_count() or 2) // 2))


def run_file(targets: list[str]) -> tuple[int, str, float]:
    start = time.monotonic()
    # No cache provider: several processes would write the same .pytest_cache.
    result = subprocess.run(
        [sys.executable, "-m", "pytest", "-q", "-rfs", "--durations=10", "-p", "no:cacheprovider", *targets],
        cwd=TESTS.parent.parent, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
    )
    return result.returncode, result.stdout, time.monotonic() - start


def run_in_turn(targets: list[list[str]]) -> list[tuple[int, str, float]]:
    return [run_file(t) for t in targets]


def build_first(tests: list[str]) -> bool:
    """The tests that run Swift have time limits that fit a built checkout, not a first build."""
    if not SWIFTPM & {test.split("::")[0] for test in tests}:
        return True
    print("[python-tests] building first: some of these tests run Swift", flush=True)
    return subprocess.run(["swift", "build", "--build-tests"]).returncode == 0


def failure_context(code: int, secs: float, output: str) -> dict:
    """Retain bounded clues without saving captured output, parameters or assertion values."""
    tests = re.findall(r"^(?:FAILED|ERROR) [^\n ]*?::([\w.:]+)", output, re.M)
    places = re.findall(r"^(?:.*?/)?(test_\w+\.py:\d+):", output, re.M)
    return {"exit": code, "seconds": round(secs, 2), "load": format_loadavg(),
            "tests": tests[:20], "locations": places[:20],
            "timeout": bool(re.search(r"TimeoutExpired|TimeoutError|timed out|not answered in time|NOT VERIFIED: Chrome", output, re.I)),
            "chrome_exit": "Chrome exited" in output}


def main(part: str = "all", head: str = "", needed: list[str] | None = None) -> int:
    """Run ``part`` of the suite: "linux", "mac" (the ``needed`` tests) or "all". ``head`` marks a final run."""
    files = {p.name: p for p in sorted(TESTS.glob("test_*.py"))}
    if not files:
        print(f"[python-tests] ERROR: no test files in {TESTS}")
        return 1
    if part == "mac" and not needed:
        print("[python-tests] ERROR: nothing in this change needs Jack's Mac, so nothing ran")
        return 1
    if part == "mobile-e2e" and not needed:
        print("[python-tests] ERROR: no mobile E2E test selected, so nothing ran")
        return 1
    if part == "mac-python" and not needed:
        print("[python-tests] ERROR: no mac-python test selected, so nothing ran")
        return 1
    should_build = part == "mac" or (part == "mobile-e2e" and os.environ.get("SPINLAB_SKIP_BUILD") != "1")
    if should_build and not build_first(needed):
        print("[python-tests] ERROR: the build failed, so no test ran")
        return 1
    started = time.time()
    targets = pytest_targets(part, files, needed or [])
    workers = default_workers()
    times = load_json(TIMES_FILE)
    order = [name for [name] in slowest_first([[name] for name in targets], times)]
    what = {"all": "whole suite", "linux": "GitHub part", "mac": "Mac part",
            "mobile-e2e": "GitHub Mac mobile E2E part", "mac-python": "GitHub Mac Python part"}[part]
    print(f"[python-tests] {what}: {len(order)} of {len(files)} files running, {workers} at a time", flush=True)
    if part == "linux":
        left_out = {**{test: why for test, (why, _) in MAC_ONLY.items()},
                    **{test: why for test, (why, _) in MOBILE_E2E.items()},
                    **ELSEWHERE}
        print(f"[python-tests] left to others ({len(left_out)} tests):", flush=True)
        for test, why in left_out.items():
            print(f"  {test}: {why}", flush=True)
    start = time.monotonic()
    failed = {}
    build = TESTS.parent.parent / ".build"
    report = build / ("spinlab-python-failure.json" if head else "spinlab-python-diagnostic.json")
    initial_load = format_loadavg()
    totals: dict[str, int] = {}
    with cf.ThreadPoolExecutor(workers) as pool:
        in_turn = [] if part == "linux" else [name for name in order if name in SWIFTPM]
        groups = [g for g in [in_turn, *([name] for name in order if name not in in_turn)] if g]
        futures = {pool.submit(run_in_turn, [targets[name] for name in group]): group for group in groups}
        for name, (code, output, secs) in (
                pair for future in cf.as_completed(futures) for pair in zip(futures[future], future.result())):
            lines = output.strip().splitlines()
            # Something may print after pytest's summary line, so it is not always the last one.
            summary = next((line for line in reversed(lines) if re.search(r"\d+ \w+.* in [\d.]+s", line)),
                           lines[-1] if lines else "no output")
            counts = {kind.replace("errors", "error"): int(count) for count, kind in re.findall(
                r"(\d+) (passed|failed|skipped|errors?|xfailed|xpassed|deselected)\b", summary)}
            for kind, count in counts.items():
                totals[kind] = totals.get(kind, 0) + count
            print(f"[python-tests] {name}: {summary}", flush=True)
            for line in lines:
                if line.startswith("SKIPPED"):
                    print(f"  {line}", flush=True)
            missing = None if part == "all" else shortfall(targets[name], code, counts)
            if missing:
                print(f"[python-tests] {name}: INCOMPLETE, {missing}", flush=True)
            # pytest exits 5 when every test of the file is left to others.
            only_away = code == 5 and set(counts) == {"deselected"}
            if (code == 0 or only_away) and not missing:
                times[name] = secs
                continue
            failed[name] = failure_context(code, secs, output)
            if missing:
                failed[name]["incomplete"] = missing
            print(output, flush=True)
            save_json(report, {"head": head, "part": part, "started": started,
                               "elapsed": round(time.monotonic() - start, 2),
                               "workers": workers, "initial_load": initial_load, "failed": failed})
            print(f"[python-tests] failure context: {report}", flush=True)
    if part not in ("mac", "mobile-e2e", "mac-python"):
        save_json(TIMES_FILE, {name: value for name, value in times.items() if name in files})
    if failed:
        print(f"[python-tests] failed files: {', '.join(sorted(failed))}")
    counted = ", ".join(f"{n} {kind}" for kind, n in sorted(totals.items()))
    print(f"[python-tests] {what} {'FAILED' if failed else 'passed'}: {counted} in {time.monotonic() - start:.0f}s", flush=True)
    return 1 if failed else 0


def run_cli(args: list[str]) -> int:
    os.chdir(TESTS.parent.parent)
    if args == ["--linux"]:
        return main("linux")
    if args == ["--mobile-e2e"]:
        return main("mobile-e2e", needed=list(MOBILE_E2E))
    if args == ["--mac-python"]:
        return main("mac-python", needed=list(MAC_PYTHON))
    if args == ["--final"] or (len(args) == 3 and args[:2] == ["--final", "--without-review"] and args[2].strip()):
        import delivery_evidence

        expected = delivery_evidence.candidate()
        reason = args[2] if len(args) == 3 else None
        delivery_evidence.require_review(expected, reason)
        if reason is None:
            delivery_evidence.require_github_python(expected)
            needed = needed_on_mac(changed_files())
            if not needed:
                print(f"[python-tests] nothing in this change needs Jack's Mac: passed at {expected}", flush=True)
                return 0
            if shutil.which("swift") is None:
                raise ValueError("GitHub cannot run these tests, and there is no Swift here. NOT VERIFIED until "
                                 "`python3 scripts/run_python_tests.py --final` has passed for this commit on Jack's Mac:\n  "
                                 + "\n  ".join(needed))
            print(f"[tests] final python verification at {expected}", flush=True)
            status = main("mac", expected, needed)
            if status == 0 and delivery_evidence.candidate() != expected:
                raise ValueError("HEAD changed during verification. Discard this result.")
            delivery_evidence.print_record("python-mac", expected, status)
            return status
        print(f"[tests] final python verification at {expected}", flush=True)
        status = main("all", expected)
        if status == 0 and delivery_evidence.candidate() != expected:
            raise ValueError("HEAD changed during verification. Discard this result.")
        delivery_evidence.print_record("python-suite", expected, status)
        return status
    if len(args) == 3 and args[:2] == ["--diagnostic", "--reason"] and args[2].strip():
        print(f"[tests] diagnostic only (python): {args[2]}", flush=True)
        return main("all")
    print("Full python suite not started. During development use python3 -m pytest <test-file>. "
          "After the review passed, use --final once on that commit. "
          "For full diagnostics use --diagnostic --reason '<why>'.", file=sys.stderr)
    return 2


if __name__ == "__main__":
    if sys.argv[1:] == ["--needs-mobile-e2e"]:
        print("true" if needed_mobile_e2e(changed_files()) else "false")
        sys.exit(0)
    if len(sys.argv) == 4 and sys.argv[1] == "--needs-mobile-e2e" and sys.argv[2] == "--base":
        print("true" if needed_mobile_e2e(changed_files(sys.argv[3])) else "false")
        sys.exit(0)
    if sys.argv[1:] == ["--needs-mac-python"]:
        print("true" if needed_mac_python(changed_files()) else "false")
        sys.exit(0)
    if len(sys.argv) == 4 and sys.argv[1] == "--needs-mac-python" and sys.argv[2] == "--base":
        print("true" if needed_mac_python(changed_files(sys.argv[3])) else "false")
        sys.exit(0)
    try:
        sys.exit(run_cli(sys.argv[1:]))
    except (OSError, subprocess.CalledProcessError, ValueError) as error:
        print(f"[tests] Cannot verify this candidate: {error}", file=sys.stderr)
        sys.exit(2)
