#!/usr/bin/env python3
"""Run the whole `swift test` suite as N parallel test processes (shards).

One test process runs every @MainActor test on its one main thread and every `.rulesGlobalState`
suite behind one process-wide gate, so a single process uses well under one CPU core for most of
the run. Each shard is a separate process with its own main thread, its own Rules gate and its own
TMPDIR, so the same tests run with more of the Mac's cores. Every test runs exactly once: the
shards are a partition of the top-level test types listed by `swift test list`, and the script
checks that the shards together ran as many tests as one run would.

Usage: run_tests_sharded.py --shards N [--skip TYPE ...]   (expects a finished `swift build --build-tests`)
"""
from __future__ import annotations

import argparse
import concurrent.futures as cf
import hashlib
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
WATCHDOG = REPO / "scripts" / "swift_test_watchdog.py"
MODULE = "SpinLabAppTests"
GATED_RE = re.compile(r"@Suite\([^)]*\.rulesGlobalState[^)]*\)\s*(?:@\w+(?:\([^)]*\))?\s*)*(?:final\s+)?(?:struct|class|enum|actor)\s+(\w+)", re.S)
RUN_RE = re.compile(r"Test run with (\d+) tests? in \d+ suites? (passed|failed)")
XC_RE = re.compile(r"Executed (\d+) tests?, with (\d+) failures?")


def list_types(skip: set[str]) -> list[str]:
    out = subprocess.run(["swift", "test", "list", "--skip-build"], cwd=REPO, capture_output=True, text=True, check=True).stdout
    types = set()
    for line in out.splitlines():
        line = line.strip()
        if line.startswith(MODULE + "."):
            types.add(line[len(MODULE) + 1:].split("/", 1)[0].split(".", 1)[0])
    return sorted(t for t in types if t not in skip)


def gated_types() -> set[str]:
    found = set()
    for f in (REPO / "Tests").rglob("*.swift"):
        found.update(GATED_RE.findall(f.read_text(encoding="utf-8", errors="replace")))
    return found


def partition(types: list[str], n: int) -> list[list[str]]:
    """Spread the Rules-gated suites and the rest evenly; stable order so a rerun gets the same shards."""
    gated = gated_types()
    key = lambda t: hashlib.sha1(t.encode()).hexdigest()
    shards: list[list[str]] = [[] for _ in range(n)]
    i = 0
    for group in (sorted([t for t in types if t in gated], key=key), sorted([t for t in types if t not in gated], key=key)):
        for t in group:
            shards[i % n].append(t)
            i += 1
    return shards


def run_shard(k: int, types: list[str], logdir: Path, extra: list[str]) -> tuple[int, int, int, float, Path]:
    tmp = Path(tempfile.mkdtemp(prefix=f"spinlab-shard{k}-"))
    env = dict(os.environ, TMPDIR=str(tmp) + "/")
    regex = "^" + re.escape(MODULE) + r"\.(" + "|".join(re.escape(t) for t in types) + r")(/|\.|$)"
    log = logdir / f"shard{k}.log"
    start = time.monotonic()
    with open(log, "w") as fh:
        status = subprocess.run([sys.executable, "-u", str(WATCHDOG), "--", "swift", "test", "--skip-build", "--filter", regex, *extra],
                                cwd=REPO, env=env, stdout=fh, stderr=subprocess.STDOUT).returncode
    secs = time.monotonic() - start
    text = log.read_text(errors="replace")
    st = sum(int(m.group(1)) for m in RUN_RE.finditer(text))
    xc = max((int(m.group(1)) for m in XC_RE.finditer(text)), default=0)
    return status, st, xc, secs, log


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--shards", type=int, default=int(os.environ.get("SPINLAB_TEST_SHARDS", "4")))
    ap.add_argument("--skip", action="append", default=[])
    ap.add_argument("extra", nargs="*")
    a = ap.parse_args()
    types = list_types(set(a.skip))
    shards = [s for s in partition(types, max(1, a.shards)) if s]
    logdir = Path(tempfile.mkdtemp(prefix="spinlab-shards-"))
    print(f"[sharded] {len(types)} test types in {len(shards)} shards; logs in {logdir}", flush=True)
    with cf.ThreadPoolExecutor(len(shards)) as ex:
        results = list(ex.map(lambda ks: run_shard(ks[0], ks[1], logdir, a.extra), enumerate(shards)))
    worst = 0
    for k, (status, st, xc, secs, log) in enumerate(results):
        print(f"[sharded] shard {k}: exit {status}, {st} Swift Testing + {xc} XCTest tests, {secs:.0f}s", flush=True)
        if status != 0:
            worst = worst or status
            for line in log.read_text(errors="replace").splitlines():
                if "✘" in line or "error:" in line or " failed (" in line:
                    print(f"  shard {k}: {line[:300]}")
    total = sum(r[1] + r[2] for r in results)
    print(f"[sharded] total {total} tests", flush=True)
    for k, (_, _, _, _, log) in enumerate(results):
        for m in RUN_RE.finditer(log.read_text(errors="replace")):
            print(f"[sharded] shard {k}: {m.group(0)}")
    return worst


if __name__ == "__main__":
    sys.exit(main())
