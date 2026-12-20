#!/usr/bin/env python3
"""Run the whole `swift test` suite in several test processes at once.

Why: one test process runs every @MainActor test on its single main thread and every
`.rulesGlobalState` suite behind one process-wide gate, so a single `swift test` process keeps
well under one CPU core busy for most of the run. Several processes, each with its own main
thread, its own Rules gate and its own TMPDIR, run the same tests on more cores.

What stays the same: every test runs exactly once. The top-level test types listed by
`swift test list` are split into chunks; a pool of worker slots runs one chunk per `swift test`
process, each under scripts/swift_test_watchdog.py. At the end the script checks that the chunks
together ran exactly as many tests as `swift test list` lists, and fails otherwise.

Usage (after `swift build --build-tests`):
    run_tests_in_parallel.py [--workers N] [--skip TYPE ...]
SPINLAB_TEST_WORKERS sets the default worker count (default: half the CPU cores, at most 4).
"""
from __future__ import annotations

import argparse
import collections
import concurrent.futures as cf
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
WATCHDOG = REPO / "scripts" / "swift_test_watchdog.py"
MODULE = "SpinLabAppTests"
CHUNKS_PER_WORKER = 3
GATED_RE = re.compile(
    r"@Suite\([^)]*\.rulesGlobalState[^)]*\)\s*(?:@\w+(?:\([^)]*\))?\s*)*(?:final\s+)?(?:struct|class|enum|actor)\s+(\w+)",
    re.S,
)
SWIFT_TESTING_RE = re.compile(r"Test run with (\d+) tests? in \d+ suites? (?:passed|failed)")
XCTEST_RE = re.compile(r"Executed (\d+) tests?, with \d+ failures?")
FAIL_RE = re.compile(r"✘|error:|' failed \(")


def default_workers() -> int:
    env = os.environ.get("SPINLAB_TEST_WORKERS")
    if env:
        return max(1, int(env))
    return max(1, min(4, (os.cpu_count() or 2) // 2))


def listed_tests(skip: set[str]) -> collections.Counter:
    """Tests per top-level type, from `swift test list` (one line per test)."""
    out = subprocess.run(
        ["swift", "test", "list", "--skip-build"], cwd=REPO, capture_output=True, text=True, check=True
    ).stdout
    per_type: collections.Counter = collections.Counter()
    for line in out.splitlines():
        line = line.strip()
        if line.startswith(MODULE + "."):
            name = line[len(MODULE) + 1:].split("/", 1)[0].split(".", 1)[0]
            if name not in skip:
                per_type[name] += 1
    return per_type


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


def _write_marker(directory: Path, kind: str) -> None:
    try:
        from cleanup_test_artifacts import write_artifact_marker
        write_artifact_marker(directory, kind)
    except Exception:
        pass


def run_chunk(k: int, types: list[str], logdir: Path) -> tuple[int, int, int, float, Path]:
    """Run one chunk under the watchdog with its usual limits (SPINLAB_WATCHDOG_MAX_SEC, default
    900 s; SPINLAB_WATCHDOG_IDLE_SEC, default 240 s; both reach the chunk through the inherited
    environment). Before chunking, the whole suite ran as one process under the same limits;
    a chunk holds about 1/(workers*3) of it (the full parallel run took 185-188 s on a GitHub Mac).
    A chunk the watchdog kills returns its non-zero code (124 idle, 125 max time), which main()
    makes the run's status, so a kill always fails the run and is never hidden."""
    tmp = Path(tempfile.mkdtemp(prefix=f"spinlab-tests-{k}-"))
    _write_marker(tmp, "parallel-test-tmp")
    env = dict(os.environ, TMPDIR=str(tmp) + "/")
    regex = "^" + re.escape(MODULE) + r"\.(" + "|".join(re.escape(t) for t in types) + r")(/|\.|$)"
    log = logdir / f"chunk{k:02d}.log"
    start = time.monotonic()
    with open(log, "w") as fh:
        status = subprocess.run(
            [sys.executable, "-u", str(WATCHDOG), "--", "swift", "test", "--skip-build", "--filter", regex],
            cwd=REPO, env=env, stdout=fh, stderr=subprocess.STDOUT,
        ).returncode
    secs = time.monotonic() - start
    text = log.read_text(errors="replace")
    swift_testing = sum(int(m.group(1)) for m in SWIFT_TESTING_RE.finditer(text))
    xctest = max((int(m.group(1)) for m in XCTEST_RE.finditer(text)), default=0)
    if status == 0:
        shutil.rmtree(tmp, ignore_errors=True)
    else:
        print(f"[tests] chunk {k:02d}: keeping temp dir for diagnostics: {tmp}", flush=True)
    return status, swift_testing, xctest, secs, log


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--workers", type=int, default=default_workers())
    ap.add_argument("--skip", action="append", default=[], help="top-level test type to leave out")
    a = ap.parse_args()
    workers = max(1, a.workers)

    per_type = listed_tests(set(a.skip))
    expected = sum(per_type.values())
    chunks = make_chunks(per_type, workers * CHUNKS_PER_WORKER)
    logdir = Path(tempfile.mkdtemp(prefix="spinlab-test-logs-"))
    _write_marker(logdir, "parallel-test-logs")
    print(f"[tests] {expected} tests in {len(per_type)} types, {len(chunks)} chunks on {workers} workers; logs in {logdir}", flush=True)

    results: dict[int, tuple[int, int, int, float, Path]] = {}
    with cf.ThreadPoolExecutor(workers) as pool:
        futures = {pool.submit(run_chunk, k, c, logdir): k for k, c in enumerate(chunks)}
        for fut in cf.as_completed(futures):
            k = futures[fut]
            results[k] = fut.result()
            code, st, xc, secs, _ = results[k]
            print(f"[tests] chunk {k:02d}: exit {code}, {st + xc} tests, {secs:.0f}s", flush=True)

    status = 0
    for k in sorted(results):
        code, _, _, _, log = results[k]
        if code != 0:
            status = status or code
            for line in log.read_text(errors="replace").splitlines():
                if FAIL_RE.search(line):
                    print(f"[tests] chunk {k:02d}: {line[:300]}")
    ran = sum(r[1] + r[2] for r in results.values())
    if ran != expected:
        print(f"[tests] ERROR: ran {ran} tests but `swift test list` lists {expected}; this run counts as failed.", flush=True)
        status = status or 1
    verdict = "passed" if status == 0 else "failed"
    mark = "✔" if status == 0 else "✘"
    print(f"[tests] {ran} of {expected} tests ran, {verdict}", flush=True)
    # Same wording as one `swift test` run, so existing summaries that grep for it keep working.
    print(f"{mark} Test run with {ran} tests in {len(chunks)} test processes {verdict}.", flush=True)
    if status == 0 and os.environ.get("SPINLAB_KEEP_TEST_LOGS") != "1":
        shutil.rmtree(logdir, ignore_errors=True)
    return status


if __name__ == "__main__":
    sys.exit(main())
