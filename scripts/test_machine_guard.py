#!/usr/bin/env python3
"""Coordinate heavy local tests and builds on a shared Mac.

Responsibilities:
- One heavy task at a time via an OS lock (`fcntl.flock`) so concurrent runs
  across worktrees serialize instead of thrashing the machine. The kernel releases
  `flock` automatically on process exit or crash, so stale metadata never blocks.
- Wait before starting while macOS Game Mode is on. Detection is cheap and
  fails open with a printed warning if it cannot be read.
- Behavior once a run has started: do not kill or pause mid-run if Game Mode
  turns on later (killing discards valid progress; pausing trips wall-clock waits).
  Instead, print the end Game Mode state and load average so any slowdown or
  failure can be classified immediately.
- Run the child command at lower scheduling priority (`nice -n 10` by default)
  so foreground apps win CPU without confining tests to efficiency cores.
- Print machine context at start and end (HEAD, load average, Game Mode state,
  time spent waiting, nice level, elapsed time, exit code).

Environment variables:
- SPINLAB_SKIP_MACHINE_GUARD=1  Skip lock and Game Mode wait (still prints context).
- SPINLAB_TEST_LOCK_FILE        Override the lock file path.
- SPINLAB_GAME_MODE_CMD         Override Game Mode detection (shell command printing
                                "on" or "off"; non-zero exit = detection failure).
- SPINLAB_GAME_MODE_POLL_SEC    Seconds between Game Mode rechecks (default: 15).
- SPINLAB_LOCK_POLL_SEC         Seconds between lock rechecks (default: 5).
- SPINLAB_TEST_NICE             `nice` adjustment for the child (default: 10; 0 disables).
"""

from __future__ import annotations

from contextlib import contextmanager
import argparse
import datetime as dt
import fcntl
import json
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Callable, Optional, Sequence, Tuple

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_files  # noqa: E402

FOUND_GAME_RE = re.compile(r"Found game\b.*?\bpid=(\d+)")
GAME_MODE_STATUS_RE = re.compile(r"Game mode status is now (on|off|paused)\.")
EXEC_GAME_EXIT_RE = re.compile(r"Exec'd game process exited.*?\bpid=(\d+)")

DEFAULT_LOCK_POLL_SEC = 5.0
DEFAULT_GAME_MODE_POLL_SEC = 15.0
DEFAULT_NICE = 10
DEFAULT_LOG_WINDOW = "120m"
WAIT_LOG_INTERVAL_SEC = 30.0


def default_lock_path() -> Path:
    override = os.environ.get("SPINLAB_TEST_LOCK_FILE")
    if override:
        return Path(override).expanduser()
    return Path.home() / ".cache" / "spinlab" / "full-test-run.lock"


def format_loadavg() -> str:
    try:
        one, five, fifteen = os.getloadavg()
        return f"{one:.2f}/{five:.2f}/{fifteen:.2f}"
    except (OSError, AttributeError):
        return "unknown"


def git_info(cwd: Path) -> Tuple[str, str]:
    def _run(args: Sequence[str]) -> str:
        try:
            res = subprocess.run(
                list(args), cwd=str(cwd), capture_output=True, text=True, timeout=5, check=False
            )
            return res.stdout.strip() if res.returncode == 0 else "unknown"
        except (OSError, subprocess.SubprocessError):
            return "unknown"

    head = _run(["git", "rev-parse", "--short", "HEAD"])
    branch = _run(["git", "branch", "--show-current"]) or "detached"
    return head, branch


def pid_is_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False


def parse_gamepolicyd_log(
    text: str,
    is_pid_alive: Callable[[int], bool] = pid_is_alive,
) -> Tuple[str, str]:
    """Parse `gamepolicyd` compact unified log output into (state, detail).

    Returns ("on", ...) only when the latest status transition is `on` AND the
    game process gamepolicyd last reported (`Found game ... pid=N`) has not
    exited and is still alive. Stale log lines never block a run.
    """
    state = "off"
    detail = "no active Game Mode transition in log window"
    last_game_pid: Optional[int] = None
    for line in text.splitlines():
        m_found = FOUND_GAME_RE.search(line)
        if m_found:
            last_game_pid = int(m_found.group(1))
            continue
        m_status = GAME_MODE_STATUS_RE.search(line)
        if m_status:
            raw = m_status.group(1)
            if raw == "on":
                state = "on"
                detail = "gamepolicyd: status is now on"
            elif raw == "paused":
                state = "off"
                detail = "gamepolicyd: status is now paused"
            else:
                state = "off"
                last_game_pid = None
                detail = f"gamepolicyd: status is now {raw}"
            continue
        m_exit = EXEC_GAME_EXIT_RE.search(line)
        if m_exit:
            pid = int(m_exit.group(1))
            if last_game_pid == pid:
                last_game_pid = None
                if state == "on":
                    state = "off"
                    detail = f"gamepolicyd: game pid {pid} exited"
    if state == "on":
        if last_game_pid is None:
            return "off", "gamepolicyd: status on without live game process (stale log)"
        if not is_pid_alive(last_game_pid):
            return "off", f"gamepolicyd: game pid {last_game_pid} is no longer running"
        return "on", f"gamepolicyd: status is now on (pid {last_game_pid} alive)"
    return state, detail


def detect_game_mode(
    game_mode_cmd: Optional[str] = None,
    log_window: str = DEFAULT_LOG_WINDOW,
) -> Tuple[str, str]:
    """Detect whether macOS Game Mode is active via gamepolicyd logs.

    Returns (state, detail) where state is one of: "on", "off", "unknown".
    """
    cmd = game_mode_cmd if game_mode_cmd is not None else os.environ.get("SPINLAB_GAME_MODE_CMD")
    if cmd:
        try:
            res = subprocess.run(
                shlex.split(cmd), capture_output=True, text=True, timeout=10, check=False
            )
        except (OSError, subprocess.SubprocessError, ValueError) as exc:
            return "unknown", f"injected command failed: {exc}"
        if res.returncode != 0:
            reason = (res.stderr or res.stdout).strip()[:200] or f"exit {res.returncode}"
            return "unknown", f"injected command returned {res.returncode}: {reason}"
        out = res.stdout.strip().lower()
        first = out.splitlines()[0].strip() if out else ""
        if first in ("on", "true", "1", "yes"):
            return "on", f"injected: {first}"
        if first in ("off", "false", "0", "no", "paused"):
            return "off", f"injected: {first}"
        return "unknown", f"unexpected injected output: {first!r}"

    if sys.platform != "darwin":
        return "off", "not macOS"

    try:
        res = subprocess.run(
            [
                "/usr/bin/log",
                "show",
                "--last",
                log_window,
                "--style",
                "compact",
                "--predicate",
                'subsystem == "com.apple.gamepolicyd"',
            ],
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        return "unknown", f"/usr/bin/log failed: {exc}"
    if res.returncode != 0:
        reason = (res.stderr or res.stdout).strip()[:200] or f"exit {res.returncode}"
        return "unknown", f"/usr/bin/log returned {res.returncode}: {reason}"
    return parse_gamepolicyd_log(res.stdout)


def read_lock_metadata(lock_path: Path) -> str:
    try:
        raw = lock_path.read_text(encoding="utf-8", errors="replace").strip()
        if not raw:
            return "unknown holder"
        meta = json.loads(raw)
        pid = meta.get("pid", "?")
        worktree = meta.get("worktree") or meta.get("cwd") or "?"
        branch = meta.get("branch", "?")
        phase = meta.get("phase", "running")
        started = meta.get("started_at_utc", "?")
        task = meta.get("task", "test")
        source = meta.get("source", "unknown")
        return f"pid={pid} worktree={worktree} branch={branch} phase={phase} since={started} task={task} source={source}"
    except (OSError, json.JSONDecodeError, ValueError):
        return "unknown holder"


def write_lock_metadata(fd: int, meta: dict) -> None:
    payload = (json.dumps(meta, indent=2) + "\n").encode("utf-8")
    os.lseek(fd, 0, os.SEEK_SET)
    os.ftruncate(fd, 0)
    os.write(fd, payload)
    os.fsync(fd)


class StartedElsewhere(Exception):
    """The task that waits for this Mac has started on another one."""


def look_elsewhere(second_queue) -> None:
    if second_queue is not None and second_queue.poll():
        raise StartedElsewhere


def acquire_lock(
    lock_path: Path,
    poll_sec: float,
    meta: dict,
    second_queue=None,
) -> Tuple[int, float]:
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o600)
    wait_start = time.monotonic()
    last_log = 0.0
    announced = False
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except BlockingIOError:
            now = time.monotonic()
            waited = now - wait_start
            if not announced or (now - last_log) >= WAIT_LOG_INTERVAL_SEC:
                holder = read_lock_metadata(lock_path)
                print(
                    f"[machine-guard] waiting for another heavy task ({waited:.0f}s): {holder}",
                    flush=True,
                )
                announced = True
                last_log = now
            try:
                look_elsewhere(second_queue)
                time.sleep(max(0.05, poll_sec))
            except BaseException:
                os.close(fd)
                raise
        except BaseException:
            os.close(fd)
            raise

    write_lock_metadata(fd, meta)
    waited_total = time.monotonic() - wait_start if announced else 0.0
    return fd, waited_total


def wait_for_game_mode(
    poll_sec: float,
    detector: Callable[[], Tuple[str, str]],
    second_queue=None,
) -> Tuple[str, str, float]:
    wait_start = time.monotonic()
    last_log = 0.0
    announced = False
    while True:
        state, detail = detector()
        if state == "off":
            waited = time.monotonic() - wait_start if announced else 0.0
            return state, detail, waited
        if state == "unknown":
            print(
                f"[machine-guard] warning: could not detect Game Mode ({detail}); continuing",
                flush=True,
            )
            waited = time.monotonic() - wait_start if announced else 0.0
            return state, detail, waited
        now = time.monotonic()
        waited = now - wait_start
        if not announced or (now - last_log) >= WAIT_LOG_INTERVAL_SEC:
            print(
                f"[machine-guard] waiting for Game Mode to end ({waited:.0f}s): {detail}",
                flush=True,
            )
            announced = True
            last_log = now
        look_elsewhere(second_queue)
        time.sleep(max(0.05, poll_sec))


def wrap_with_nice(command: Sequence[str], nice_level: int) -> list[str]:
    if nice_level <= 0:
        return list(command)
    return ["nice", "-n", str(nice_level), *command]


def run_child(command: Sequence[str]) -> int:
    proc: Optional[subprocess.Popen] = None
    received_sig: Optional[int] = None

    def _forward(signum: int, _frame: object) -> None:
        nonlocal received_sig
        received_sig = signum
        if proc is None:
            return
        try:
            os.killpg(proc.pid, signum)
        except OSError:
            pass

    # The tools around the tests leave files too: each `swift test` leaves about five folders.
    test_files.enter()

    # Installed before the child starts: an interrupt in between would end the guard and leave the
    # child running.
    prev_int = signal.signal(signal.SIGINT, _forward)
    prev_term = signal.signal(signal.SIGTERM, _forward)
    try:
        proc = subprocess.Popen(list(command), start_new_session=True)
        if received_sig is not None:
            _forward(received_sig, None)
        rc = proc.wait()
        if received_sig is not None and rc == 0:
            return 128 + received_sig
        return rc
    finally:
        signal.signal(signal.SIGINT, prev_int)
        signal.signal(signal.SIGTERM, prev_term)


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Coordinate a heavy task with other runs and macOS Game Mode."
    )
    parser.add_argument("--lock-file", default=None, help="Override lock file path.")
    parser.add_argument(
        "--lock-poll-sec",
        type=float,
        default=float(os.environ.get("SPINLAB_LOCK_POLL_SEC", str(DEFAULT_LOCK_POLL_SEC))),
    )
    parser.add_argument(
        "--game-mode-poll-sec",
        type=float,
        default=float(
            os.environ.get("SPINLAB_GAME_MODE_POLL_SEC", str(DEFAULT_GAME_MODE_POLL_SEC))
        ),
    )
    parser.add_argument("--game-mode-cmd", default=None, help="Injected Game Mode check command.")
    parser.add_argument(
        "--nice",
        type=int,
        default=int(os.environ.get("SPINLAB_TEST_NICE", str(DEFAULT_NICE))),
        help="Nice level for child command (0 disables; default: 10).",
    )
    parser.add_argument(
        "command",
        nargs=argparse.REMAINDER,
        help="Command to execute (prefix with `--`).",
    )
    args = parser.parse_args(list(argv))
    if args.command and args.command[0] == "--":
        args.command = args.command[1:]
    if not args.command:
        parser.error("no command provided")
    return args


def sandboxed() -> bool:
    """Whether macOS confines this process, as it does an AI session on Jack's Mac. A full run fails there."""
    if sys.platform != "darwin":
        return False
    import ctypes

    return ctypes.CDLL(None).sandbox_check(os.getpid(), None, 0) != 0


def candidate() -> str:
    """Check the local snapshot. Fetching and changing branches belong to the caller."""
    def git(*args: str) -> str:
        return subprocess.check_output(["git", *args], text=True).strip()

    head = git("rev-parse", "--verify", "HEAD")
    if git("status", "--porcelain", "--untracked-files=normal"):
        raise ValueError("Uncommitted changes. Finish the candidate before --final.")
    base = git("rev-parse", "--verify", "origin/main")
    if git("merge-base", base, head) != base:
        # A newer main alone is harmless. Only stop for an actual conflict.
        probe = subprocess.run(["git", "merge-tree", "--write-tree", base, head], capture_output=True)
        if probe.returncode == 1:
            raise ValueError("Resolve conflicts with origin/main before --final.")
        if probe.returncode:
            raise ValueError("Cannot check the merge with origin/main: " + probe.stderr.decode(errors="replace"))
    return head


def clean_head() -> Optional[str]:
    """HEAD when the checkout holds exactly that commit, else None."""
    try:
        return candidate()
    except (ValueError, OSError, subprocess.CalledProcessError):
        return None


def require_review(head: str, reason: Optional[str] = None) -> None:
    """A full run is the last step: it starts only after the review of this commit passed.

    ``reason`` replaces a result that does not exist, never one that asks for changes.
    """
    import delivery_evidence

    try:
        number = delivery_evidence.require_ready_review(head)
    except delivery_evidence.ReviewPending as error:
        raise ValueError(f"{error}. The full suite runs once, after the review passed.") from error
    except delivery_evidence.RecordsError as error:
        if reason:
            print(f"[tests] WITHOUT REVIEW ({error}), record this in the PR: {reason}", flush=True)
            return
        raise ValueError(f"{error}. The full suite runs once, after the review passed. If there can be "
                         "no review result, use --final --without-review '<why>'.") from error
    print(f"[tests] review of #{number} is READY", flush=True)


def require_linux_python(head: str) -> None:
    """The Mac runs only its own Python tests, so GitHub must have passed the others for this commit."""
    import delivery_evidence

    try:
        delivery_evidence.require_linux_python(head)
    except delivery_evidence.RecordsError as error:
        raise ValueError(f"{error}. If GitHub cannot run it, use --final --without-review '<why>', "
                         "which runs the whole suite here.") from error
    print("[tests] GitHub's part of the Python suite passed", flush=True)


def print_record(test: str, head: str, status: int, env: Optional[str] = None) -> None:
    """The line for the acceptance map (scripts/required_tests.py). GitHub knows nothing of a run on this machine."""
    import delivery_evidence

    print("[tests] put this line into the acceptance map, also in that of every other pull request this commit contains:\n"
          + delivery_evidence.test_record(test, head, status == 0, env), flush=True)


def run_suite(suite: str, args: Sequence[str]) -> int:
    root = Path(__file__).resolve().parent.parent
    os.chdir(root)
    swift = suite == "swift"
    command = (["./scripts/run_full_tests.sh"] if swift else [sys.executable, "scripts/run_python_tests.py"])
    command.append("--spinlab-guarded")
    expected = None

    def recorded(status: int, env: Optional[str] = None) -> int:
        # A GitHub run of the pull request's own commit is found without a record.
        if expected and (env is None or len(args) == 3):
            print_record("full-swift" if swift else "python-mac" if len(args) == 1 else "python-suite", expected, status, env)
        return status

    if list(args) == ["--final"] or (
            len(args) == 3 and list(args[:2]) == ["--final", "--without-review"] and args[2].strip()):
        expected = candidate()
        require_review(expected, args[2] if len(args) == 3 else None)
        if not swift and len(args) == 1:
            require_linux_python(expected)
            import run_python_tests

            needed = run_python_tests.needed_on_mac(run_python_tests.changed_files())
            if not needed:
                print(f"[python-tests] nothing in this change needs Jack's Mac: passed at {expected}", flush=True)
                return 0
            if shutil.which("swift") is None:
                raise ValueError("GitHub cannot run these tests, and there is no Swift here. NOT VERIFIED until "
                                 "`python3 scripts/run_python_tests.py --final` has passed for this commit on Jack's Mac:\n  "
                                 + "\n  ".join(needed))
        print(f"[tests] final {suite} verification at {expected}", flush=True)
        if swift and (shutil.which("swift") is None or sandboxed()):
            import cloud_full_run

            if sandboxed():
                print("[tests] this session runs in a sandbox, where Chrome and folder bookmarks fail: a GitHub Mac does the run", flush=True)
            return recorded(cloud_full_run.run(expected), "github")
    elif len(args) == 3 and list(args[:2]) == ["--diagnostic", "--reason"] and args[2].strip():
        if swift:
            os.environ["SPINLAB_TEST_DIAGNOSTIC"] = "1"
        print(f"[tests] diagnostic only ({suite}): {args[2]}", flush=True)
    elif swift and len(args) == 2 and args[0] == "--filter" and args[1].strip():
        command.extend(args)
    else:
        target = "--filter <suite>" if swift else "python3 -m pytest <test-file>"
        print(f"Full {suite} suite not started. During development use {target}. "
              "After the review passed, use --final once on that commit. "
              "For full diagnostics use --diagnostic --reason '<why>'.", file=sys.stderr)
        return 2

    # An existing explicit guard already owns the machine lock.
    if os.environ.get("SPINLAB_MACHINE_GUARDED") == "1":
        status = subprocess.call(command)
        if expected and status == 0 and candidate() != expected:
            raise ValueError("HEAD changed during verification. Discard this result.")
        return recorded(status)
    if not (swift and expected):  # only the full Swift run has a second queue
        return recorded(main(["--", *command], expected=expected))
    import cloud_full_run

    second_queue = cloud_full_run.SecondQueue(expected)
    if second_queue.look(start=False):  # an earlier command was cut off
        return recorded(second_queue.result(), "github")
    try:
        return recorded(main(["--", *command], expected=expected, second_queue=second_queue))
    except StartedElsewhere:
        return recorded(second_queue.result(), "github")
    except BaseException:
        second_queue.give_up()
        raise


def suite_entry(suite: str, args: Sequence[str]) -> int:
    try:
        return run_suite(suite, args)
    except (OSError, subprocess.CalledProcessError, ValueError) as error:
        print(f"[tests] Cannot verify this candidate: {error}", file=sys.stderr)
        return 2


def main(argv: Optional[Sequence[str]] = None, *, expected: Optional[str] = None, second_queue=None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    task = Path(args.command[0]).name
    if task == "swift" and args.command[1:2] in (["build"], ["test"]):
        task += "-" + args.command[1]
    elif task.startswith("python") and "scripts/run_python_tests.py" in args.command:
        task = "python-suite"
    with machine_slot(task, args, second_queue) as result:
        if second_queue is not None:
            second_queue.give_up()
        if expected and candidate() != expected:
            raise ValueError("HEAD changed while queued. Replan verification on the current commit.")
        rc = run_child(wrap_with_nice(args.command, args.nice))
        if expected and rc == 0 and candidate() != expected:
            raise ValueError("HEAD changed during verification. Discard this result.")
        result["exit"] = rc
        return rc


@contextmanager
def machine_slot(task: str, args: Optional[argparse.Namespace] = None, second_queue=None):
    """Share the process lock with in-process tasks, including their children."""
    result = {"exit": "interrupted"}
    if args is None:
        args = parse_args(["--nice", "0", "--", task])
    if not args.lock_file and os.environ.get("SPINLAB_MACHINE_GUARDED") == "1":
        yield result
        return
    cwd = Path.cwd()
    head, branch = git_info(cwd)
    skip = os.environ.get("SPINLAB_SKIP_MACHINE_GUARD") == "1"
    lock_path = Path(args.lock_file).expanduser() if args.lock_file else default_lock_path()
    detector: Callable[[], Tuple[str, str]] = lambda: detect_game_mode(args.game_mode_cmd)
    source = "ci" if os.getenv("GITHUB_ACTIONS") == "true" else "local"
    meta = {
        "task": task,
        "source": source,
        "pid": os.getpid(),
        "worktree": cwd.name,
        "cwd": str(cwd),
        "branch": branch,
        "head": head,
        "phase": "waiting_for_game_mode",
        "started_at_utc": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }

    lock_fd: Optional[int] = None
    try:
        if skip:
            gm_state, gm_detail = detector()
            lock_wait = game_wait = 0.0
            label = "skipped (SPINLAB_SKIP_MACHINE_GUARD=1)"
        else:
            lock_fd, lock_wait = acquire_lock(lock_path, args.lock_poll_sec, meta, second_queue)
            gm_state, gm_detail, game_wait = wait_for_game_mode(args.game_mode_poll_sec, detector, second_queue)
            meta["phase"] = "running"
            meta["started_at_utc"] = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
            write_lock_metadata(lock_fd, meta)
            label = "start"
        print(
            f"[machine-guard] {label}: head={head} load={format_loadavg()} "
            f"game_mode={gm_state} ({gm_detail}) lock_wait={lock_wait:.1f}s "
            f"game_wait={game_wait:.1f}s nice={args.nice} task={task} source={source}",
            flush=True,
        )
        previous = os.environ.get("SPINLAB_MACHINE_GUARDED")
        os.environ["SPINLAB_MACHINE_GUARDED"] = "1"
        t0 = time.monotonic()
        try:
            yield result
        finally:
            if previous is None:
                os.environ.pop("SPINLAB_MACHINE_GUARDED", None)
            else:
                os.environ["SPINLAB_MACHINE_GUARDED"] = previous
            elapsed = time.monotonic() - t0
            end_gm, end_detail = detector()
            print(
                f"[machine-guard] end: exit={result['exit']} elapsed={elapsed:.1f}s "
                f"(wait={lock_wait + game_wait:.1f}s: lock={lock_wait:.1f}s game={game_wait:.1f}s) "
                f"load={format_loadavg()} game_mode={end_gm} ({end_detail}) task={task} source={source}",
                flush=True,
            )
    finally:
        if lock_fd is not None:
            try:
                fcntl.flock(lock_fd, fcntl.LOCK_UN)
            except OSError:
                pass
            os.close(lock_fd)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--swift-suite"]:
        sys.exit(suite_entry("swift", sys.argv[2:]))
    sys.exit(main())
