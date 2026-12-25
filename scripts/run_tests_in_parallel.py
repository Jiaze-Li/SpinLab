#!/usr/bin/env python3
"""Run the whole `swift test` suite in several test processes at once.

Why: one test process runs every @MainActor test on its single main thread and every
`.rulesGlobalState` suite behind one process-wide gate, so a single `swift test` process keeps
well under one CPU core busy for most of the run. Several processes, each with its own main
thread and its own Rules gate, run the same tests on more cores.

What stays the same: every test runs exactly once. The top-level test types listed by
`swift test list` are split into chunks; a pool of worker slots runs one chunk per test
process, each under scripts/swift_test_watchdog.py. At the end the script checks that the chunks
together ran exactly as many tests as `swift test list` lists, and fails otherwise.

No SwiftPM around the chunks: `swift test --skip-build` holds SwiftPM's lock on .build until its tests
end, so several of them run one after the other, and a waiting one looks like a hang. The chunks
therefore start the programs `swift test` itself starts (test_programs). If this Xcode lacks one of
them, one `swift test` at a time runs instead.

Order: the slowest chunk starts first (estimated from this Mac's earlier runs), so no long chunk is
left alone at the end.

After a failed run (state in .build/spinlab-full-run.json, so per worktree):
- Same code: only the chunks that have not passed run; the passes of the earlier run count. "Same
  code" means the same commit, the same content of every file git does not ignore, the same Swift,
  the same SPINLAB_* settings, the same test list, and a failure at most RESUME_MAX_SEC old. The
  caller passes --code, read before its build (scripts/run_full_tests.sh does); without it, or when
  a file changes between the build and the end of the run, nothing is reused. A
  failure that then passes is printed as intermittent: it still has to be recorded.
- Changed code: every chunk runs, the ones that failed first. If one of those fails again, no
  further chunk starts, because the fix did not work.
SPINLAB_TEST_ALL_CHUNKS=1 ignores the earlier run.

Skipped tests are never silent. The end of the run names each one and why (NOT_RUN), unless the reason is
a SPINLAB_ setting that turns the test on. On a GitHub Mac (SPINLAB_ON_GITHUB_MAC=1,
Tests/SpinLabAppTests/Support/JacksMacTrait.swift) only a test marked `.onJacksMac` may be skipped; any other
fails the run.

For each failed test the run prints the record of that moment (scripts/test_failure_record.py), after the lines that
name the failures.

Usage (after `swift build --build-tests`):
    run_tests_in_parallel.py [--workers N] [--skip TYPE ...] [--code FINGERPRINT]
    run_tests_in_parallel.py --print-code
SPINLAB_TEST_WORKERS sets the default worker count (default: half the CPU cores, at most 4).
"""
from __future__ import annotations

import argparse
import collections
import concurrent.futures as cf
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_failure_record  # noqa: E402

REPO = Path(__file__).resolve().parent.parent
WATCHDOG = REPO / "scripts" / "swift_test_watchdog.py"
MODULE = "SpinLabAppTests"
# The built test bundle: one per package in SwiftPM's older build system, one per test target in the newer one.
BUNDLES = ("SpinLabPackageTests", MODULE)
CHUNKS_PER_WORKER = 3
DIAGNOSTIC = os.environ.get("SPINLAB_TEST_DIAGNOSTIC") == "1"
LOG_DIR = REPO / ".build" / ("spinlab-diagnostic-logs" if DIAGNOSTIC else "spinlab-test-logs")
STATE_FILE = REPO / ".build" / "spinlab-full-run.json"
TIMES_FILE = Path.home() / ".cache" / "spinlab" / "swift-test-times.json"
RESUME_MAX_SEC = 2 * 3600
# Settings of this script that change neither the code under test nor how a test runs.
# Each guard invocation allocates a new scratch directory. Its name is never a test input.
RUNNER_SETTINGS = {"SPINLAB_TEST_WORKERS", "SPINLAB_KEEP_TEST_LOGS", "SPINLAB_TEST_ALL_CHUNKS",
                   "SPINLAB_TEST_FILES"}
GATED_RE = re.compile(
    r"@Suite\([^)]*\.rulesGlobalState[^)]*\)\s*(?:@\w+(?:\([^)]*\))?\s*)*(?:final\s+)?(?:struct|class|enum|actor)\s+(\w+)",
    re.S,
)
SWIFT_TESTING_RE = re.compile(r"Test run with (\d+) tests? in \d+ suites? (?:passed|failed)")
XCTEST_RE = re.compile(r"Executed (\d+) tests?, with \d+ failures?")
LISTED_RE = re.compile(rf"(?:^|\.\.\.){MODULE}\.(\S.*)$")  # SwiftPM's lock message ends in "..." without a newline
FAIL_RE = re.compile(r"✘|error:|' failed \(")


def default_workers() -> int:
    env = os.environ.get("SPINLAB_TEST_WORKERS")
    if env:
        return max(1, int(env))
    return max(1, min(4, (os.cpu_count() or 2) // 2))


def listed_tests(skip: set[str]) -> tuple[collections.Counter, set[str]]:
    """Tests per top-level type, from `swift test list` (one line per test), and which of these types
    are XCTest classes: only Swift Testing names end in a parameter list."""
    out = subprocess.run(
        ["swift", "test", "list", "--skip-build"], cwd=REPO, capture_output=True, text=True, check=True
    ).stdout
    per_type: collections.Counter = collections.Counter()
    xctest: set[str] = set()
    for line in out.splitlines():
        match = LISTED_RE.search(line.strip())
        if match:
            name = match.group(1).split("/", 1)[0].split(".", 1)[0]
            if name not in skip:
                per_type[name] += 1
                if not line.rstrip().endswith(")"):
                    xctest.add(name)
    return per_type, xctest


def test_programs() -> dict | None:
    """What `swift test` runs on macOS: the `xctest` tool for XCTest classes and SwiftPM's testing helper for
    Swift Testing suites, both on the built test bundle and with Xcode's test libraries on the search path.
    None when a part is missing."""
    def xcrun(*args: str) -> str:
        return subprocess.run(["xcrun", *args], capture_output=True, text=True, check=True).stdout.strip()

    try:
        xctest = Path(xcrun("--find", "xctest"))
        helper = Path(xcrun("--find", "swift")).parent.parent / "libexec" / "swift" / "pm" / "swiftpm-testing-helper"
        developer = Path(xcrun("--sdk", "macosx", "--show-sdk-platform-path")) / "Developer"
        products = (REPO / ".build" / "debug").resolve(strict=True)
    except (OSError, subprocess.CalledProcessError) as error:
        print(f"[tests] {error}", flush=True)
        return None
    name = next((n for n in BUNDLES if (products / f"{n}.xctest").is_dir()), BUNDLES[0])
    bundle = products / f"{name}.xctest"
    binary = bundle / "Contents" / "MacOS" / name
    missing = [str(p) for p in (xctest, helper, binary) if not os.access(p, os.X_OK)]
    if missing:
        print(f"[tests] not found: {', '.join(missing)}", flush=True)
        return None

    def search(name: str, *paths: Path) -> str:
        return f"{name}=" + ":".join([*filter(None, [os.environ.get(name)]), *map(str, paths)])

    # Set by `env` and not here: macOS removes DYLD_* variables when a system program such as python3 starts.
    env = ["/usr/bin/env", "NO_COLOR=1", search("DYLD_LIBRARY_PATH", developer / "usr" / "lib"),
           search("DYLD_FRAMEWORK_PATH", *(developer / "Library" / d for d in ("Frameworks", "PrivateFrameworks")))]
    return {
        "xctest": lambda names: [*env, "SWIFT_TESTING_ENABLED=0", str(xctest), "-XCTest", names, str(bundle)],
        "swift-testing": lambda regex: [*env, str(helper), "--test-bundle-path", str(binary), "--filter", regex,
                                        str(binary), "--testing-library", "swift-testing"],
    }


def chunk_commands(types: list[str], xctest: set[str], programs: dict | None) -> list[list[str]]:
    suites = [t for t in types if t not in xctest] if programs else types
    regex = "^" + re.escape(MODULE) + r"\.(" + "|".join(re.escape(t) for t in suites) + r")(/|\.|$)"
    if not programs:
        return [["swift", "test", "--skip-build", "--filter", regex]]
    classes = ",".join(f"{MODULE}.{t}" for t in types if t in xctest)
    return ([programs["xctest"](classes)] if classes else []) + ([programs["swift-testing"](regex)] if suites else [])


def rules_gated_types() -> set[str]:
    found: set[str] = set()
    for f in (REPO / "Tests").rglob("*.swift"):
        found.update(GATED_RE.findall(f.read_text(encoding="utf-8", errors="replace")))
    return found


def make_chunks(per_type: collections.Counter, count: int) -> list[list[str]]:
    """Balanced chunks, biggest first. Rules-gated types are spread over all chunks first, because
    inside one process they wait for each other."""
    gated = rules_gated_types()
    chunks: list[list[str]] = [[] for _ in range(count)]
    load = [0] * count
    gated_load = [0] * count
    for t in sorted((t for t in per_type if t in gated), key=lambda t: (-per_type[t], t)):
        i = min(range(count), key=lambda k: (gated_load[k], load[k]))
        chunks[i].append(t)
        gated_load[i] += per_type[t]
        load[i] += per_type[t]
    for t in sorted((t for t in per_type if t not in gated), key=lambda t: (-per_type[t], t)):
        i = min(range(count), key=lambda k: load[k])
        chunks[i].append(t)
        load[i] += per_type[t]
    return [c for c in chunks if c]


SKIP_RE = re.compile(r'Test (?:"(.+)"|(\w+\(.*?\))) skipped(?:: "(.*)")?')
NOT_RUN = "did not run: "


def skipped_tests(log: str) -> list[list[str]]:
    """[test, reason] for each test that a chunk skipped."""
    return [[m.group(1) or m.group(2), m.group(3) or "no reason given"] for m in SKIP_RE.finditer(log)]


def report_skipped(skipped: list[list[str]], on_github: bool) -> int:
    """Name the tests that did not run. Non-zero when a GitHub Mac skipped one that is not marked for Jack's Mac."""
    named = [s for s in skipped if "SPINLAB_" not in s[1]]
    if len(named) < len(skipped):
        print(f"[tests] {len(skipped) - len(named)} opt-in tests skipped: their SPINLAB_ setting is not set", flush=True)
    for name, why in named:
        print(f"[tests] {NOT_RUN}{name} ({why})", flush=True)
    unmarked = [name for name, why in named if not why.startswith("needs Jack's Mac: ")]
    if on_github and unmarked:
        print(f"[tests] ERROR: skipped on a GitHub Mac without `.onJacksMac`: {'; '.join(unmarked)}", flush=True)
        return 1
    return 0


def load_json(path: Path) -> dict:
    """A missing or damaged file is an empty record: the run then does everything."""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def save_json(path: Path, data: dict) -> None:
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_name(f"{path.name}.{os.getpid()}")
        tmp.write_text(json.dumps(data), encoding="utf-8")
        tmp.replace(path)
    except OSError as error:
        print(f"[tests] warning: could not write {path}: {error}", flush=True)


def code_fingerprint() -> str | None:
    """Identifies everything a rerun must share with the earlier run; None when it cannot be read."""
    try:
        with tempfile.TemporaryDirectory() as tmp:
            # A throwaway index: hashes the working files, untracked ones included, and leaves the
            # real index alone.
            env = dict(os.environ, GIT_INDEX_FILE=str(Path(tmp) / "index"))

            def out(*command: str) -> str:
                return subprocess.run(command, cwd=REPO, env=env, capture_output=True, text=True, check=True).stdout

            head = out("git", "rev-parse", "HEAD")
            out("git", "read-tree", "HEAD")
            out("git", "add", "-A")
            parts = [head, out("git", "write-tree"), out("swift", "--version")]
    except (OSError, subprocess.CalledProcessError):
        return None
    parts += [f"{k}={v}" for k, v in sorted(os.environ.items()) if k.startswith("SPINLAB_") and k not in RUNNER_SETTINGS]
    return hashlib.sha256("\n".join(parts).encode()).hexdigest()


def slowest_first(chunks: list[list[str]], times: dict) -> list[list[str]]:
    """Chunks by the summed estimate of their types; an unknown type counts as an average one."""
    known = [v for v in times.values() if isinstance(v, (int, float))]
    average = sum(known) / len(known) if known else 0.0
    return sorted(chunks, key=lambda c: -sum(times.get(t, average) for t in c))


def run_chunk(k: int, commands: list[list[str]], logdir: Path) -> tuple[int, int, int, float, Path]:
    """Run one chunk under the watchdog with its usual limits (SPINLAB_WATCHDOG_MAX_SEC, default
    900 s; SPINLAB_WATCHDOG_IDLE_SEC, default 240 s; both reach the chunk through the inherited
    environment). A chunk holds about 1/(workers*3) of the suite.
    A chunk the watchdog kills returns its non-zero code (124 idle, 125 max time), which main()
    makes the run's status, so a kill always fails the run and is never hidden."""
    log = logdir / f"chunk{k:02d}.log"
    start = time.monotonic()
    status = 0
    with open(log, "w") as fh:
        for command in commands:
            code = subprocess.run([sys.executable, "-u", str(WATCHDOG), "--", *command],
                                  cwd=REPO, stdout=fh, stderr=subprocess.STDOUT).returncode
            status = status or code
    secs = time.monotonic() - start
    text = log.read_text(errors="replace")
    swift_testing = sum(int(m.group(1)) for m in SWIFT_TESTING_RE.finditer(text))
    xctest = max((int(m.group(1)) for m in XCTEST_RE.finditer(text)), default=0)
    return status, swift_testing, xctest, secs, log


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--workers", type=int, default=default_workers())
    ap.add_argument("--skip", action="append", default=[], help="top-level test type to leave out")
    ap.add_argument("--code", default="", help="output of --print-code from before the build")
    ap.add_argument("--print-code", action="store_true", help="print what identifies the current code and stop")
    a = ap.parse_args()
    if a.print_code:
        print(code_fingerprint() or "")
        return 0
    workers = max(1, a.workers)
    count = workers * CHUNKS_PER_WORKER

    per_type, xctest = listed_tests(set(a.skip))
    programs = test_programs()
    if not programs:
        print("[tests] running one `swift test` at a time instead, which takes longer", flush=True)
        workers = 1
    expected = sum(per_type.values())
    # Only code that did not change since before the build is what the test binary holds.
    fingerprint = a.code if a.code and a.code == code_fingerprint() else None
    earlier = {} if DIAGNOSTIC or os.environ.get("SPINLAB_TEST_ALL_CHUNKS") == "1" else load_json(STATE_FILE)
    times = load_json(TIMES_FILE)

    passed: list[dict] = []  # chunks that passed on this code: {"types": [...], "ran": n}
    suspects: list[list[str]] = []  # failed before the code changed: run first, stop if they fail again
    failed_before: list[list[str]] = earlier.get("failed", [])
    attempts = 1
    same_code = (
        fingerprint is not None
        and earlier.get("fingerprint") == fingerprint
        and earlier.get("per_type") == dict(per_type)
        and 0 <= time.time() - earlier.get("saved_at", 0) <= RESUME_MAX_SEC
    )
    if same_code:
        passed = earlier["passed"]
        attempts = earlier["attempts"] + 1
        chunks = failed_before + slowest_first(earlier["not_run"], times)
        print(f"[tests] same code as the failed run at {time.strftime('%H:%M', time.localtime(earlier['saved_at']))}: "
              f"running only the {len(chunks)} chunks that have not passed", flush=True)
    else:
        # Failures all over the place say nothing about one fix: then run everything as usual.
        if len(failed_before) <= count // 2:
            suspects = [c for c in ([t for t in chunk if t in per_type] for chunk in failed_before) if c]
        taken = {t for c in suspects for t in c}
        rest = collections.Counter({t: n for t, n in per_type.items() if t not in taken})
        chunks = suspects + slowest_first(make_chunks(rest, count - len(suspects)), times)
        if suspects:
            print(f"[tests] {len(suspects)} chunks that failed last time go first; the run stops if one fails again", flush=True)
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    logdir = Path(tempfile.mkdtemp(prefix="chunks-", dir=LOG_DIR))
    print(f"[tests] {expected} tests in {len(per_type)} types, {len(chunks)} chunks on {workers} workers; logs in {logdir}", flush=True)

    results: dict[int, tuple[int, int, int, float, Path]] = {}
    stopped = False
    with cf.ThreadPoolExecutor(workers) as pool:
        futures = {pool.submit(run_chunk, k, chunk_commands(c, xctest, programs), logdir): k for k, c in enumerate(chunks)}
        for fut in cf.as_completed(futures):
            if fut.cancelled():
                continue
            k = futures[fut]
            results[k] = fut.result()
            code, st, xc, secs, _ = results[k]
            print(f"[tests] chunk {k:02d}: exit {code}, {st + xc} tests, {secs:.0f}s", flush=True)
            if code != 0 and k < len(suspects) and not stopped:
                stopped = True
                for other in futures:
                    other.cancel()
                print(f"[tests] chunk {k:02d} failed again after the code changed: no further chunk starts", flush=True)

    status = 0
    failures: list[str] = list(earlier["failures"]) if same_code else []  # every failure on this code so far
    for k in sorted(results):
        code, st, xc, secs, log = results[k]
        if code == 0:
            passed = passed + [{"types": chunks[k], "ran": st + xc,
                                "skipped": skipped_tests(log.read_text(errors="replace"))}]
            tests = sum(per_type[t] for t in chunks[k])
            times.update({t: secs * per_type[t] / tests for t in chunks[k]})
        else:
            status = status or code
            text = log.read_text(errors="replace").splitlines()
            mark = test_failure_record.MARK
            lines = [line for line in text if FAIL_RE.search(line) and not line.startswith(mark)]
            for line in lines:
                print(f"[tests] chunk {k:02d}: {test_failure_record.public(line)[:300]}")
            for line in text:
                if line.startswith(mark):
                    print(f"[tests] record: {line[len(mark):]}")
            named = [line[:300] for line in lines if not re.search(r"Suite |Test run with|failed after", line)]
            failures += named or [f"a group that ended (exit {code}) without naming a test: {', '.join(chunks[k])}"]
    save_json(TIMES_FILE, {t: v for t, v in times.items() if t in per_type})

    failed = [chunks[k] for k in sorted(results) if results[k][0] != 0]
    not_run = [c for k, c in enumerate(chunks) if k not in results]
    here = sum(r[1] + r[2] for r in results.values())
    failed_ran = sum(results[k][1] + results[k][2] for k in results if results[k][0] != 0)
    ran = sum(c["ran"] for c in passed) + failed_ran
    if ran != expected:
        print(f"[tests] ERROR: ran {ran} tests but `swift test list` lists {expected}; this run counts as failed.", flush=True)
        status = status or 1

    if status == 0:
        status = report_skipped([s for c in passed for s in c.get("skipped", [])],
                                os.environ.get("SPINLAB_ON_GITHUB_MAC") == "1")

    if failed and not DIAGNOSTIC:
        # A suspect that never started has not been cleared, so it stays first in the next run.
        save_json(STATE_FILE, {
            "fingerprint": fingerprint if fingerprint and fingerprint == code_fingerprint() else None, "saved_at": time.time(), "per_type": dict(per_type), "attempts": attempts,
            "failures": failures, "passed": passed, "failed": failed + [c for c in not_run if c in suspects],
            "not_run": [c for c in not_run if c not in suspects],
        })
        if attempts > 1 or stopped:
            print("[tests] this failed before: find the cause before another run or a longer time limit "
                  "(Failure Classification in docs/architecture/TESTING_STRATEGY.md).", flush=True)
    elif not DIAGNOSTIC:
        STATE_FILE.unlink(missing_ok=True)
        if same_code and status == 0:
            print("[tests] INTERMITTENT: these failed earlier on the same code and pass now; record it before relying on this run "
                  f"(what was going on is in {test_failure_record.mask_home(str(test_failure_record.folder()))}): "
                  + "".join(f"\n[tests]   {line}" for line in dict.fromkeys(failures)), flush=True)
    verdict = "passed" if status == 0 else "failed"
    mark = "✔" if status == 0 else "✘"
    reused = f" ({ran - here} of them passed in the earlier run of the same code)" if same_code else ""
    print(f"[tests] {ran} of {expected} tests ran{reused}, {verdict}", flush=True)
    # Same wording as one `swift test` run, so existing summaries that grep for it keep working.
    processes = len(results) + (len(earlier["passed"]) if same_code else 0)
    print(f"{mark} Test run with {ran} tests in {processes} test processes {verdict}{reused}.", flush=True)
    if status == 0 and os.environ.get("SPINLAB_KEEP_TEST_LOGS") != "1":
        shutil.rmtree(logdir, ignore_errors=True)
    return status


if __name__ == "__main__":
    sys.exit(main())
