#!/usr/bin/env python3
"""External watchdog for Swift test runs with bounded hang evidence capture.

Preserves stdout/stderr, parallelism, arguments, and exit status on normal runs.
Detects prolonged lack of progress (no output AND no meaningful CPU activity)
or an overall hard time bound, captures run metadata, process tree, output log,
and bounded macOS `sample` stacks for owned processes before terminating only
the owned process tree.

Time spent waiting for SwiftPM's lock on the build folder counts toward neither
limit while the process that holds the lock makes progress. A holder that hangs
ends the wait, with a reason that names it.

When tests fail, it saves and prints a record of what was going on at that moment
(scripts/test_failure_record.py).
"""

from __future__ import annotations

import argparse
import fcntl
import collections
import datetime as dt
import json
import os
import re
import selectors
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass, asdict
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Tuple

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_failure_record  # noqa: E402


EXIT_IDLE_TIMEOUT = 124
EXIT_MAX_TIMEOUT = 125

TEST_START_RE = re.compile(r'◇ Test "(.+?)" started\.')
TEST_END_RE = re.compile(r'[✔✘] Test "(.+?)" (?:passed|failed)')
BUILD_PROCESS_HINTS = ("swiftc", "swift-frontend", "clang", "ld", "lld", "swift-build")
# SwiftPM prints this without a newline, then blocks until the lock is free. Whoever has the lock writes its
# process id to <build folder>/.lock.
LOCK_WAIT_RE = re.compile(
    r"Another instance of SwiftPM (?:\(PID: \d+\) )?is already running using '([^']+)', "
    r"waiting until that process has finished execution\.\.\.\s*\Z")
LOCK_REPORT_SEC = 60.0
BUSY_PCPU = 5.0  # a process tree at or above this %CPU is working
TEST_PROCESS_HINTS = ("SpinLabPackageTests", "xctest", "swiftpm-testing-helper")


@dataclass
class ProcessInfo:
    pid: int
    ppid: int
    pgid: int
    stat: str
    pcpu: float
    cpu_seconds: float
    comm: str


def parse_cpu_time(raw: str) -> float:
    """Parse `ps` TIME format ([DD-]HH:MM:SS or MM:SS.cc) into seconds."""
    s = raw.strip()
    if not s:
        return 0.0
    days = 0
    if "-" in s:
        day_part, s = s.split("-", 1)
        try:
            days = int(day_part)
        except ValueError:
            days = 0
    parts = s.split(":")
    try:
        if len(parts) == 3:
            h, m, sec = int(parts[0]), int(parts[1]), float(parts[2])
            return days * 86400 + h * 3600 + m * 60 + sec
        if len(parts) == 2:
            m, sec = int(parts[0]), float(parts[1])
            return days * 86400 + m * 60 + sec
        return float(parts[0])
    except ValueError:
        return 0.0


def list_all_processes() -> List[ProcessInfo]:
    """Return a snapshot of live processes via `ps`."""
    try:
        res = subprocess.run(
            ["ps", "-eo", "pid=,ppid=,pgid=,stat=,pcpu=,time=,comm="],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return []
    if res.returncode != 0:
        return []

    procs: List[ProcessInfo] = []
    for line in res.stdout.splitlines():
        parts = line.strip().split(None, 6)
        if len(parts) < 7:
            continue
        try:
            pid = int(parts[0])
            ppid = int(parts[1])
            pgid = int(parts[2])
            stat = parts[3]
            pcpu = float(parts[4].replace(",", "."))
            cpu_seconds = parse_cpu_time(parts[5])
            comm = parts[6]
        except ValueError:
            continue
        procs.append(
            ProcessInfo(
                pid=pid,
                ppid=ppid,
                pgid=pgid,
                stat=stat,
                pcpu=pcpu,
                cpu_seconds=cpu_seconds,
                comm=comm,
            )
        )
    return procs


def find_owned_processes(root_pid: int, root_pgid: int) -> List[ProcessInfo]:
    """Identify processes belonging strictly to the launched root process tree/group."""
    all_procs = list_all_processes()
    if not all_procs:
        return []

    by_pid = {p.pid: p for p in all_procs}
    children_map: Dict[int, List[int]] = collections.defaultdict(list)
    for p in all_procs:
        children_map[p.ppid].append(p.pid)

    owned_pids = set()
    if root_pid in by_pid:
        owned_pids.add(root_pid)
    for p in all_procs:
        if p.pgid == root_pgid:
            owned_pids.add(p.pid)

    queue = collections.deque(owned_pids)
    while queue:
        curr = queue.popleft()
        for child_pid in children_map.get(curr, ()):
            if child_pid not in owned_pids:
                owned_pids.add(child_pid)
                queue.append(child_pid)

    return sorted((by_pid[pid] for pid in owned_pids if pid in by_pid), key=lambda p: p.pid)


class LockWait:
    """Follows a command that waits for SwiftPM's lock on the build folder."""

    def __init__(self, cpu_active_delta: float) -> None:
        self.cpu_active_delta = cpu_active_delta
        self.output_tail = ""
        self.total_sec = 0.0
        self.holder: Optional[int] = None
        self._holder_cpu = 0.0
        self._active_at = 0.0
        self._last_poll: Optional[float] = None
        self._reported_at = 0.0

    def saw_output(self, text: str) -> None:
        self.output_tail = (self.output_tail + text)[-4096:]

    def poll(self, now: float, owned: Sequence[ProcessInfo]) -> Optional[float]:
        """None when the command is not waiting, else the seconds since the holder last used the CPU."""
        match = LOCK_WAIT_RE.search(self.output_tail)
        holder = None
        if match:
            try:
                holder = int((Path(match.group(1)) / ".lock").read_text(encoding="utf-8"))
            except (OSError, ValueError):
                holder = 0  # unknown
        if holder is None or any(p.pid == holder for p in owned):
            self._last_poll = None
            return None
        holding = find_owned_processes(holder, -1) if holder else []
        cpu = sum(p.cpu_seconds for p in holding)
        if self._last_poll is None:
            self._active_at = self._reported_at = now
        else:
            self.total_sec += now - self._last_poll
        # The CPU time falls when a child of the holder ends, which is progress as well. High %CPU counts too, because
        # `ps` on Linux gives the CPU time in whole seconds.
        if (self._last_poll is None or holder != self.holder or sum(p.pcpu for p in holding) >= BUSY_PCPU
                or abs(cpu - self._holder_cpu) >= self.cpu_active_delta):
            self._active_at, self._holder_cpu = now, cpu
        self._last_poll, self.holder = now, holder
        if now - self._reported_at >= LOCK_REPORT_SEC:
            self._reported_at = now
            sys.stderr.write(f"\n[swift_test_watchdog] waited {self.total_sec:.0f}s for SwiftPM's lock, held by "
                             f"{describe_process(holder)}\n")
            sys.stderr.flush()
        return now - self._active_at


def describe_process(pid: int) -> str:
    try:
        command = subprocess.run(["ps", "-o", "command=", "-p", str(pid)], capture_output=True, text=True,
                                 timeout=5, check=False).stdout.strip() if pid else ""
    except (OSError, subprocess.SubprocessError):
        command = ""
    return f"PID {pid or 'unknown'} ({command[:200] or 'not running'})"


def detect_phase(owned: Sequence[ProcessInfo], saw_test_output: bool) -> str:
    """Distinguish build vs test execution phase."""
    if saw_test_output:
        return "test"
    for p in owned:
        base = os.path.basename(p.comm)
        if any(h in base for h in BUILD_PROCESS_HINTS):
            return "build"
    for p in owned:
        base = os.path.basename(p.comm)
        if any(h in base for h in TEST_PROCESS_HINTS):
            return "test"
    return "build" if owned else "test"


def select_sample_targets(owned: Sequence[ProcessInfo], root_pid: int, max_targets: int = 5) -> List[ProcessInfo]:
    """Prioritize live test/leaf processes for bounded stack sampling."""
    live = [p for p in owned if not p.stat.startswith("Z")]
    if not live:
        return []

    def priority(p: ProcessInfo) -> Tuple[int, int]:
        base = os.path.basename(p.comm)
        if "SpinLabPackageTests" in base or "xctest" in base:
            return (0, p.pid)
        if p.pid != root_pid:
            return (1, p.pid)
        return (2, p.pid)

    return sorted(live, key=priority)[:max_targets]


def capture_samples(
    targets: Sequence[ProcessInfo],
    artifact_dir: Path,
    sample_cmd: str,
    sample_duration_sec: int,
    sample_timeout_sec: float,
) -> Tuple[List[str], List[Dict[str, str]]]:
    """Run bounded `sample` against live targets; record errors without aborting cleanup."""
    sample_files: List[str] = []
    sample_errors: List[Dict[str, str]] = []

    for proc in targets:
        out_path = artifact_dir / f"sample_{proc.pid}.txt"
        cmd = [sample_cmd, str(proc.pid), str(sample_duration_sec), "-file", str(out_path)]
        try:
            res = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                timeout=sample_timeout_sec,
                check=False,
            )
            if res.returncode == 0 and out_path.exists() and out_path.stat().st_size > 0:
                sample_files.append(str(out_path))
            else:
                sample_errors.append(
                    {
                        "pid": str(proc.pid),
                        "comm": proc.comm,
                        "error": f"returncode={res.returncode}: {(res.stderr or res.stdout).strip()[:300]}",
                    }
                )
        except (OSError, subprocess.SubprocessError) as exc:
            sample_errors.append(
                {
                    "pid": str(proc.pid),
                    "comm": proc.comm,
                    "error": f"{type(exc).__name__}: {exc}",
                }
            )
    return sample_files, sample_errors


def terminate_owned_tree(root_pid: int, root_pgid: int, grace_sec: float) -> None:
    """Terminate only the owned process group and any owned descendants, boundedly."""
    def signal_owned(sig: int) -> None:
        try:
            os.killpg(root_pgid, sig)
        except ProcessLookupError:
            pass
        except OSError:
            pass
        for proc in find_owned_processes(root_pid, root_pgid):
            if proc.pid == os.getpid():
                continue
            try:
                os.kill(proc.pid, sig)
            except ProcessLookupError:
                pass
            except OSError:
                pass

    signal_owned(signal.SIGTERM)
    deadline = time.monotonic() + max(0.1, grace_sec)
    while time.monotonic() < deadline:
        remaining = [p for p in find_owned_processes(root_pid, root_pgid) if not p.stat.startswith("Z")]
        if not remaining:
            return
        time.sleep(0.1)

    signal_owned(signal.SIGKILL)
    kill_deadline = time.monotonic() + 2.0
    while time.monotonic() < kill_deadline:
        remaining = [p for p in find_owned_processes(root_pid, root_pgid) if not p.stat.startswith("Z")]
        if not remaining:
            return
        time.sleep(0.05)


def collect_git_head(cwd: str) -> str:
    try:
        res = subprocess.run(
            ["git", "rev-parse", "HEAD"],
            cwd=cwd,
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        return res.stdout.strip() if res.returncode == 0 else "unknown"
    except (OSError, subprocess.SubprocessError):
        return "unknown"


def collect_swift_version(cwd: str) -> str:
    try:
        res = subprocess.run(
            ["swift", "--version"],
            cwd=cwd,
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        return res.stdout.splitlines()[0].strip() if res.returncode == 0 and res.stdout else "unknown"
    except (OSError, subprocess.SubprocessError):
        return "unknown"


def build_artifact_dir(base_dir: Optional[str]) -> Path:
    root = Path(base_dir) if base_dir else Path(__file__).resolve().parent.parent / ".build" / "spinlab-test-logs"
    root.mkdir(parents=True, exist_ok=True)
    stamp = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    return Path(tempfile.mkdtemp(prefix=f"run-{stamp}-{os.getpid()}-", dir=str(root)))


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Run a command under an external hang-diagnostic watchdog."
    )
    parser.add_argument(
        "--idle-sec",
        type=float,
        default=float(os.environ.get("SPINLAB_WATCHDOG_IDLE_SEC", "240")),
        help="Idle threshold in seconds for test execution (default: 240).",
    )
    parser.add_argument(
        "--build-idle-sec",
        type=float,
        default=float(os.environ.get("SPINLAB_WATCHDOG_BUILD_IDLE_SEC", "300")),
        help="Idle threshold in seconds during build phase (default: 300).",
    )
    parser.add_argument(
        "--max-sec",
        type=float,
        default=float(os.environ.get("SPINLAB_WATCHDOG_MAX_SEC", "900")),
        help="Overall max runtime in seconds, 0 to disable (default: 900).",
    )
    parser.add_argument(
        "--poll-sec",
        type=float,
        default=float(os.environ.get("SPINLAB_WATCHDOG_POLL_SEC", "2.0")),
        help="Watchdog poll interval in seconds (default: 2.0).",
    )
    parser.add_argument(
        "--cpu-active-delta",
        type=float,
        default=float(os.environ.get("SPINLAB_WATCHDOG_CPU_DELTA", "0.2")),
        help="Minimum process-tree CPU seconds delta per poll to count as CPU-active (default: 0.2).",
    )
    parser.add_argument(
        "--sample-cmd",
        default=os.environ.get("SPINLAB_WATCHDOG_SAMPLE_CMD", "sample"),
        help="Sampling binary (default: sample).",
    )
    parser.add_argument(
        "--sample-duration-sec",
        type=int,
        default=int(os.environ.get("SPINLAB_WATCHDOG_SAMPLE_DURATION_SEC", "1")),
        help="Duration argument passed to `sample` (default: 1).",
    )
    parser.add_argument(
        "--sample-timeout-sec",
        type=float,
        default=float(os.environ.get("SPINLAB_WATCHDOG_SAMPLE_TIMEOUT_SEC", "10")),
        help="Timeout in seconds for each `sample` invocation (default: 10).",
    )
    parser.add_argument(
        "--term-grace-sec",
        type=float,
        default=float(os.environ.get("SPINLAB_WATCHDOG_TERM_GRACE_SEC", "5")),
        help="Grace period in seconds between SIGTERM and SIGKILL (default: 5).",
    )
    parser.add_argument(
        "--artifact-dir",
        default=os.environ.get("SPINLAB_WATCHDOG_ARTIFACT_DIR"),
        help="Base directory for diagnostic artifacts (default: .build/spinlab-test-logs, emptied by the next full run).",
    )
    parser.add_argument(
        "--keep-artifacts",
        action="store_true",
        default=os.environ.get("SPINLAB_WATCHDOG_KEEP_ARTIFACTS") == "1",
        help="Keep artifact directory even on exit code 0.",
    )
    parser.add_argument(
        "command",
        nargs=argparse.REMAINDER,
        help="Command to execute (prefix with `--` if flags collide).",
    )
    args = parser.parse_args(argv)
    if args.command and args.command[0] == "--":
        args.command = args.command[1:]
    if not args.command:
        parser.error("no command provided")
    return args


def run_watchdog(args: argparse.Namespace) -> int:
    cwd = os.getcwd()
    artifact_dir = build_artifact_dir(args.artifact_dir)
    log_path = artifact_dir / "output.log"
    meta_path = artifact_dir / "metadata.json"
    notes_path = artifact_dir / "notes.tsv"
    # The helper cannot rely on ps or process groups. Closing this file also works on SIGKILL.
    owner = (artifact_dir / "owner").open("xb")
    helpers = (artifact_dir / "helpers").open("xb")
    fcntl.flock(owner, fcntl.LOCK_EX)
    lines_seen: List[Tuple[float, str]] = []
    loads: List[Tuple[float, float]] = []

    start_mono = time.monotonic()
    last_output_mono = start_mono
    last_cpu_mono = start_mono
    prev_cpu_by_pid: Dict[int, float] = {}
    lock_wait = LockWait(args.cpu_active_delta)

    saw_test_output = False
    in_flight_tests: List[str] = []
    last_started_test: Optional[str] = None
    last_finished_test: Optional[str] = None
    stdout_partial = ""
    stderr_partial = ""

    interrupted_sig: Optional[int] = None

    def handle_signal(signum: int, _frame: object) -> None:
        nonlocal interrupted_sig
        interrupted_sig = signum

    # Installed before the child starts: an interrupt in between would end the watchdog and leave the
    # child running. The loop below acts on it as soon as the child exists.
    prev_sigint = signal.signal(signal.SIGINT, handle_signal)
    prev_sigterm = signal.signal(signal.SIGTERM, handle_signal)
    try:
        proc = subprocess.Popen(
            args.command,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            start_new_session=True,
            bufsize=0,
            env=dict(os.environ, SPINLAB_TEST_NOTES=str(notes_path),
                     SPINLAB_WATCHDOG_LEASE=str(artifact_dir.resolve())),
        )
    except BaseException:
        owner.close()
        helpers.close()
        signal.signal(signal.SIGINT, prev_sigint)
        signal.signal(signal.SIGTERM, prev_sigterm)
        raise
    root_pid = proc.pid
    root_pgid = proc.pid  # start_new_session=True guarantees pgid == pid

    sel = selectors.DefaultSelector()
    hang_reason: Optional[str] = None
    exit_code = 0

    def process_lines(text: str, partial: str) -> str:
        nonlocal saw_test_output, last_started_test, last_finished_test
        combined = partial + text
        lines = combined.splitlines(keepends=True)
        remainder = ""
        for line in lines:
            if not line.endswith(("\n", "\r")):
                remainder = line
                continue
            stripped = line.strip()
            lines_seen.append((time.time(), line.rstrip()))
            m_start = TEST_START_RE.search(stripped)
            if m_start:
                saw_test_output = True
                name = m_start.group(1)
                last_started_test = name
                in_flight_tests.append(name)
                continue
            m_end = TEST_END_RE.search(stripped)
            if m_end:
                saw_test_output = True
                name = m_end.group(1)
                last_finished_test = name
                if name in in_flight_tests:
                    in_flight_tests.remove(name)
        return remainder

    owned_snapshot: List[ProcessInfo] = []
    sample_files: List[str] = []
    sample_errors: List[Dict[str, str]] = []

    try:
        assert proc.stdout is not None and proc.stderr is not None
        os.set_blocking(proc.stdout.fileno(), False)
        os.set_blocking(proc.stderr.fileno(), False)
        sel.register(proc.stdout, selectors.EVENT_READ, data="stdout")
        sel.register(proc.stderr, selectors.EVENT_READ, data="stderr")

        with log_path.open("wb") as log_file:
            while True:
                if interrupted_sig is not None:
                    owner.close()
                    terminate_owned_tree(root_pid, root_pgid, args.term_grace_sec)
                    exit_code = 128 + interrupted_sig
                    hang_reason = f"interrupted_by_signal_{interrupted_sig}"
                    break

                events = sel.select(timeout=min(0.5, max(0.05, args.poll_sec)))
                for key, _ in events:
                    stream_name = key.data
                    try:
                        chunk = os.read(key.fileobj.fileno(), 65536)
                    except BlockingIOError:
                        continue
                    except OSError:
                        chunk = b""

                    if not chunk:
                        sel.unregister(key.fileobj)
                        continue

                    last_output_mono = time.monotonic()
                    lock_wait.saw_output(chunk.decode("utf-8", errors="replace"))
                    log_file.write(chunk)
                    log_file.flush()

                    if stream_name == "stdout":
                        sys.stdout.buffer.write(chunk)
                        sys.stdout.buffer.flush()
                        stdout_partial = process_lines(chunk.decode("utf-8", errors="replace"), stdout_partial)
                    else:
                        sys.stderr.buffer.write(chunk)
                        sys.stderr.buffer.flush()
                        stderr_partial = process_lines(chunk.decode("utf-8", errors="replace"), stderr_partial)

                rc = proc.poll()
                if rc is not None and not sel.get_map():
                    exit_code = rc
                    break

                now = time.monotonic()
                if not loads or time.time() - loads[-1][0] >= 1:
                    loads.append((time.time(), os.getloadavg()[0]))
                owned = find_owned_processes(root_pid, root_pgid)
                curr_cpu_by_pid = {p.pid: p.cpu_seconds for p in owned}
                cpu_delta = 0.0
                for pid, cpu_s in curr_cpu_by_pid.items():
                    prev_s = prev_cpu_by_pid.get(pid, 0.0)
                    if cpu_s > prev_s:
                        cpu_delta += cpu_s - prev_s
                prev_cpu_by_pid = curr_cpu_by_pid

                # Also treat high instantaneous %CPU as active in case ps TIME resolution is 1s.
                total_pcpu = sum(p.pcpu for p in owned)
                if cpu_delta >= args.cpu_active_delta or total_pcpu >= BUSY_PCPU:
                    last_cpu_mono = now

                phase = detect_phase(owned, saw_test_output)
                idle_limit = args.build_idle_sec if phase == "build" else args.idle_sec
                idle_output = now - last_output_mono
                idle_cpu = now - last_cpu_mono

                holder_idle = lock_wait.poll(now, owned)
                if holder_idle is not None:
                    last_output_mono = last_cpu_mono = now
                    if args.build_idle_sec > 0 and holder_idle >= args.build_idle_sec:
                        hang_reason = (f"swiftpm_lock_holder_idle ({describe_process(lock_wait.holder)}, "
                                       f"no_cpu={holder_idle:.1f}s, threshold={args.build_idle_sec:.1f}s)")
                        exit_code = EXIT_IDLE_TIMEOUT
                        break
                    continue
                elapsed = now - start_mono - lock_wait.total_sec

                if args.max_sec > 0 and elapsed >= args.max_sec:
                    hang_reason = f"max_runtime_exceeded ({elapsed:.1f}s >= {args.max_sec:.1f}s)"
                    exit_code = EXIT_MAX_TIMEOUT
                    break

                if idle_limit > 0 and idle_output >= idle_limit and idle_cpu >= idle_limit:
                    hang_reason = (
                        f"idle_hang_suspected (phase={phase}, "
                        f"no_output={idle_output:.1f}s, no_cpu={idle_cpu:.1f}s, threshold={idle_limit:.1f}s)"
                    )
                    exit_code = EXIT_IDLE_TIMEOUT
                    break

            if hang_reason and exit_code in (EXIT_IDLE_TIMEOUT, EXIT_MAX_TIMEOUT):
                owned_snapshot = find_owned_processes(root_pid, root_pgid)
                targets = select_sample_targets(owned_snapshot, root_pid)
                sample_files, sample_errors = capture_samples(
                    targets,
                    artifact_dir,
                    args.sample_cmd,
                    args.sample_duration_sec,
                    args.sample_timeout_sec,
                )
                terminate_owned_tree(root_pid, root_pgid, args.term_grace_sec)
                try:
                    proc.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    pass
    finally:
        owner.close()
        if proc.poll() is None or find_owned_processes(root_pid, root_pgid):
            terminate_owned_tree(root_pid, root_pgid, args.term_grace_sec)
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass
        deadline = time.monotonic() + 5
        while True:
            try:
                fcntl.flock(helpers, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    exit_code = EXIT_MAX_TIMEOUT
                    hang_reason = "test_helpers_still_active"
                    break
                time.sleep(.05)
        helpers.close()
        sel.close()
        signal.signal(signal.SIGINT, prev_sigint)
        signal.signal(signal.SIGTERM, prev_sigterm)
        if proc.stdout:
            proc.stdout.close()
        if proc.stderr:
            proc.stderr.close()

    elapsed_total = time.monotonic() - start_mono

    if exit_code == 0 and not args.keep_artifacts:
        shutil.rmtree(artifact_dir, ignore_errors=True)
        return 0

    now_mono = time.monotonic()
    head = collect_git_head(cwd)
    metadata = {
        "timestamp_utc": dt.datetime.now(dt.timezone.utc).isoformat(),
        "head": head,
        "swift_version": collect_swift_version(cwd),
        "command": list(args.command),
        "cwd": cwd,
        "exit_code": exit_code,
        "hang_reason": hang_reason,
        "elapsed_sec": round(elapsed_total, 2),
        "lock_wait_sec": round(lock_wait.total_sec, 2),
        "idle_output_sec": round(now_mono - last_output_mono, 2),
        "idle_cpu_sec": round(now_mono - last_cpu_mono, 2),
        "thresholds": {
            "idle_sec": args.idle_sec,
            "build_idle_sec": args.build_idle_sec,
            "max_sec": args.max_sec,
        },
        "last_started_test": last_started_test,
        "last_finished_test": last_finished_test,
        "in_flight_tests": in_flight_tests[-50:],
        "note": "Last started/printed test is not necessarily the blocked test.",
        "owned_process_tree": [asdict(p) for p in owned_snapshot],
        "sample_files": sample_files,
        "sample_errors": sample_errors,
        "artifact_dir": str(artifact_dir),
        "output_log": str(log_path),
    }
    meta_path.write_text(json.dumps(metadata, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    if exit_code != 0:
        try:
            record = test_failure_record.save(lines_seen, notes_path, loads, head)
        except Exception as error:  # the record must never change how a run ends
            record = [f"no record: {type(error).__name__}: {error}"]
        for text in record:
            sys.stderr.write(f"{test_failure_record.MARK}{text}\n")
        sys.stderr.write(
            f"\n[swift_test_watchdog] exit={exit_code} reason={hang_reason or 'command_failed'} "
            f"elapsed={elapsed_total:.1f}s artifacts={artifact_dir}\n"
        )
        sys.stderr.flush()

    return exit_code


def main(argv: Optional[Sequence[str]] = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    return run_watchdog(args)


if __name__ == "__main__":
    sys.exit(main())
