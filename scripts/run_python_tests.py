#!/usr/bin/env python3
"""Run the whole Python suite (scripts/tests) with several test files at once.

Each scheduled file runs whole, in a pytest process of its own, so fixtures and
module state behave as in one `python3 -m pytest scripts/tests` run. The slowest file (from this
machine's earlier runs) starts first. The run fails when any file fails or contains no test.

Usage: python3 scripts/run_python_tests.py --final   (after the review passed; see TESTING_STRATEGY.md)
SPINLAB_PYTHON_TEST_WORKERS sets how many files run at once (default: half the CPU cores, at most
4; 1 runs them one after the other).
"""
from __future__ import annotations

import concurrent.futures as cf
import hashlib
import importlib.metadata
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_machine_guard import format_loadavg  # noqa: E402
from run_tests_in_parallel import RESUME_MAX_SEC, load_json, save_json, slowest_first  # noqa: E402

TESTS = Path(__file__).resolve().parent / "tests"
TIMES_FILE = Path.home() / ".cache" / "spinlab" / "python-test-times.json"


# These slow suites use local Git repositories, temporary books and local sites.
# Files with unknown inputs (including private data and installed apps) always run.
LOCAL_WEB = {"test_publish_research_topics.py", "test_research_topics_page.py"}


def snapshot(head: str, files: list[str]) -> str | None:
    """Credit a prior web run only on the same clean checkout and toolchain."""
    root = TESTS.parent.parent
    try:
        def git(*args):
            return subprocess.check_output(["git", *args], cwd=root, text=True).strip()

        if git("rev-parse", "HEAD") != head or git("status", "--porcelain", "--untracked-files=normal"):
            return None
        if os.getenv("PYTEST_ADDOPTS") or os.getenv("SPINLAB_RESEARCH_CAPTURES"):
            return None  # possible selection or requested side effects
        chrome = os.getenv("SPINLAB_CHROME", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        binaries = []
        for exe in (sys.executable, chrome, shutil.which("git"), shutil.which("node"), shutil.which("openssl")):
            if not exe or not Path(exe).is_file() or not os.access(exe, os.X_OK):
                return None
            path = Path(exe).resolve(strict=True)
            stat = path.stat()
            binaries.append((str(path), stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns))
        packages = sorted((d.metadata["Name"], d.version) for d in importlib.metadata.distributions())
        scratch = {"TMPDIR", "DIRHELPER_USER_DIR_SUFFIX", "SPINLAB_TEST_FILES", "SPINLAB_TEST_ALL_CHUNKS",
                   "_", "SHLVL", "OLDPWD"}
        env = {k: v for k, v in os.environ.items() if k not in scratch}
        inputs = [head, str(root), files, sys.version, os.uname(), binaries, packages,
                  git("config", "--list", "-z"), env]
        return hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()
    except (OSError, subprocess.CalledProcessError, ValueError, TypeError, KeyError, RuntimeError):
        return None


def prior_run(state: Path, key: str | None, files: list[str]) -> dict:
    data = load_json(state)
    try:
        if (key and data["key"] == key and 0 <= time.time() - data["started"] <= RESUME_MAX_SEC
                and isinstance(data["failed"], list) and data["failed"] and set(data["failed"]) <= set(files)
                and isinstance(data["passed"], dict)
                and set(data["passed"]) <= LOCAL_WEB.intersection(files) - set(data["failed"])
                and all(type(n) is int and n > 0 for n in data["passed"].values())):
            return data
    except (KeyError, TypeError, OverflowError):
        pass
    return {}


def default_workers() -> int:
    env = os.environ.get("SPINLAB_PYTHON_TEST_WORKERS")
    if env:
        return max(1, int(env))
    return max(1, min(4, (os.cpu_count() or 2) // 2))


def run_file(path: Path) -> tuple[int, str, float]:
    start = time.monotonic()
    # No cache provider: several processes would write the same .pytest_cache.
    result = subprocess.run(
        [sys.executable, "-m", "pytest", "-q", "-rfs", "--durations=10", "-p", "no:cacheprovider", str(path)],
        cwd=TESTS.parent.parent, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
    )
    return result.returncode, result.stdout, time.monotonic() - start


def failure_context(code: int, secs: float, output: str) -> dict:
    """Retain bounded clues without saving captured output, parameters or assertion values."""
    tests = re.findall(r"^(?:FAILED|ERROR) [^\n ]*?::([\w.:]+)", output, re.M)
    places = re.findall(r"^(?:.*?/)?(test_\w+\.py:\d+):", output, re.M)
    return {"exit": code, "seconds": round(secs, 2), "load": format_loadavg(),
            "tests": tests[:20], "locations": places[:20],
            "timeout": bool(re.search(r"TimeoutExpired|TimeoutError|timed out|not answered in time|NOT VERIFIED: Chrome", output, re.I)),
            "chrome_exit": "Chrome exited" in output}


def main(head: str = "") -> int:
    files = {p.name: p for p in sorted(TESTS.glob("test_*.py"))}
    build = TESTS.parent.parent / ".build"
    state = build / "spinlab-python-run.json"
    if not files:
        if head:
            state.unlink(missing_ok=True)
        print(f"[python-tests] ERROR: no test files in {TESTS}")
        return 1
    started = time.time()
    key = snapshot(head, list(files)) if head else None
    earlier = prior_run(state, key, list(files)) if head else {}
    if head:
        # Consume before launching. An interruption must not leave old passes available.
        state.unlink(missing_ok=True)
    passed = {} if os.getenv("SPINLAB_TEST_ALL_CHUNKS") == "1" else dict(earlier.get("passed", {}))
    reused = sum(passed.values())
    if passed:
        print(f"[python-tests] {reused} earlier passes on the same inputs: {', '.join(sorted(passed))}", flush=True)
    workers = default_workers()
    times = load_json(TIMES_FILE)
    order = [name for [name] in slowest_first([[name] for name in files if name not in passed], times)]
    print(f"[python-tests] {len(order)} of {len(files)} files running, {workers} at a time", flush=True)
    start = time.monotonic()
    failed = {}
    report = build / ("spinlab-python-failure.json" if head else "spinlab-python-diagnostic.json")
    initial_load = format_loadavg()
    totals = {"passed": reused} if reused else {}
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
            clean = re.fullmatch(r"([1-9]\d*) passed in .+", summary)
            previously_failed = name in earlier.get("failed", [])
            incomplete = re.search(r"\d+ (skipped|xfailed|deselected|xpassed)", summary)
            if code == 0 and not (previously_failed and incomplete):
                if clean and name in LOCAL_WEB:
                    passed[name] = int(clean[1])
                times[name] = secs
                for line in lines:
                    if line.startswith("SKIPPED"):
                        print(f"  {line}", flush=True)
                if previously_failed and clean:
                    print(f"[python-tests] INTERMITTENT: {name} failed earlier on these inputs", flush=True)
            else:
                failed[name] = failure_context(code, secs, output)
                if not code:
                    failed[name]["incomplete"] = True
                    print(f"[python-tests] {name} previously failed and now has incomplete coverage", flush=True)
                print(output, flush=True)
                save_json(report, {"head": head, "started": started, "elapsed": round(time.monotonic() - start, 2),
                                   "workers": workers, "initial_load": initial_load, "failed": failed})
                print(f"[python-tests] failure context: {report}", flush=True)
    save_json(TIMES_FILE, {name: value for name, value in times.items() if name in files})
    if head and key and (failed or reused):
        if snapshot(head, sorted(p.name for p in TESTS.glob("test_*.py"))) != key:
            print("[python-tests] inputs changed during verification; discard prior credit", flush=True)
            if reused:
                return 1
        elif failed:
            save_json(state, {"key": key, "started": earlier.get("started", started),
                              "failed": sorted(failed), "passed": passed})
    if failed:
        if set(failed).intersection(earlier.get("failed", [])):
            print("[python-tests] repeated failure on these inputs. Investigate before retrying.")
        print(f"[python-tests] failed files: {', '.join(sorted(failed))}")
    counts = ", ".join(f"{n} {kind}" for kind, n in sorted(totals.items()))
    print(f"[python-tests] {'FAILED' if failed else 'passed'}: {counts} in {time.monotonic() - start:.0f}s", flush=True)
    return 1 if failed else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--spinlab-guarded"]:
        final = os.environ.pop("SPINLAB_PYTHON_FINAL", "") == "1"
        head = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip() if final else ""
        sys.exit(main(head))
    from test_machine_guard import suite_entry
    # Carry intent only across the guard. Never pass it on to pytest or nested runners.
    os.environ["SPINLAB_PYTHON_FINAL"] = "1" if sys.argv[1:2] == ["--final"] else "0"
    sys.exit(suite_entry("python", sys.argv[1:]))
