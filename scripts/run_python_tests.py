#!/usr/bin/env python3
"""Run the whole Python suite (scripts/tests) with several test files at once.

Every scripts/tests/test_*.py runs once, whole, in a pytest process of its own, so fixtures and
module state behave as in one `python3 -m pytest scripts/tests` run. The slowest file (from this
machine's earlier runs) starts first. The run fails when any file fails or contains no test.

Usage: python3 scripts/run_python_tests.py --final
SPINLAB_PYTHON_TEST_WORKERS sets how many files run at once (default: half the CPU cores, at most
4; 1 runs them one after the other).
"""
from __future__ import annotations

import concurrent.futures as cf
import os
import re
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from run_tests_in_parallel import load_json, save_json, slowest_first  # noqa: E402

TESTS = Path(__file__).resolve().parent / "tests"
TIMES_FILE = Path.home() / ".cache" / "spinlab" / "python-test-times.json"


def default_workers() -> int:
    env = os.environ.get("SPINLAB_PYTHON_TEST_WORKERS")
    if env:
        return max(1, int(env))
    return max(1, min(4, (os.cpu_count() or 2) // 2))


def run_file(path: Path) -> tuple[int, str, float]:
    start = time.monotonic()
    # No cache provider: several processes would write the same .pytest_cache.
    result = subprocess.run(
        [sys.executable, "-m", "pytest", "-q", "-rs", "-p", "no:cacheprovider", str(path)],
        cwd=TESTS.parent.parent, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
    )
    return result.returncode, result.stdout, time.monotonic() - start


def main() -> int:
    files = {p.name: p for p in sorted(TESTS.glob("test_*.py"))}
    if not files:
        print(f"[python-tests] ERROR: no test files in {TESTS}")
        return 1
    workers = default_workers()
    times = load_json(TIMES_FILE)
    order = [name for [name] in slowest_first([[name] for name in files], times)]
    print(f"[python-tests] {len(files)} files, {workers} at a time", flush=True)
    start = time.monotonic()
    failed: list[str] = []
    totals: dict[str, int] = {}
    with cf.ThreadPoolExecutor(workers) as pool:
        futures = {pool.submit(run_file, files[name]): name for name in order}
        for future in cf.as_completed(futures):
            name = futures[future]
            code, output, secs = future.result()
            lines = output.strip().splitlines()
            summary = lines[-1] if lines else "no output"
            for count, kind in re.findall(r"(\d+) (passed|failed|skipped|errors?|xfailed|xpassed)\b", summary):
                totals[kind] = totals.get(kind, 0) + int(count)
            print(f"[python-tests] {name}: {summary}", flush=True)
            if code == 0:
                times[name] = secs
                for line in lines:
                    if line.startswith("SKIPPED"):
                        print(f"  {line}", flush=True)
            else:
                failed.append(name)
                print(output, flush=True)
    save_json(TIMES_FILE, {name: value for name, value in times.items() if name in files})
    if failed:
        print(f"[python-tests] failed files: {', '.join(sorted(failed))}")
    counts = ", ".join(f"{n} {kind}" for kind, n in sorted(totals.items()))
    print(f"[python-tests] {'FAILED' if failed else 'passed'}: {counts} in {time.monotonic() - start:.0f}s", flush=True)
    return 1 if failed else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--spinlab-guarded"]:
        sys.exit(main())
    from test_machine_guard import suite_entry
    sys.exit(suite_entry("python", sys.argv[1:]))
