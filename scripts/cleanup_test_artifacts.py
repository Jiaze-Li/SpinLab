#!/usr/bin/env python3
"""Safely inspect and reclaim abandoned SpinLab test artifacts.

Scope is strictly limited to narrow, ownership-verified SpinLab test artifact
locations:
- $TMPDIR/spinlab-test-logs-*          (scripts/run_tests_in_parallel.py logs)
- $TMPDIR/spinlab-tests-*              (scripts/run_tests_in_parallel.py chunk TMPDIRs)
- $TMPDIR/spinlab-test-watchdog/run-*  (scripts/swift_test_watchdog.py diagnostics)
- ~/Library/Caches/spinlab-gui-work/*  (scripts/gui_validation/workspace.sh workspaces
                                        carrying .spinlab-gui-work-root)

Shared caches (e.g. ~/.cache/spinlab/full-test-run.lock,
~/Library/Caches/spinlab-gui-validation.lock), GUI queue state/evidence
(~/Library/Caches/spinlab-gui-queue), symlinks, active/locked items, unmarked
GUI work directories, and arbitrary spinlab-* temp directories are always
preserved and reported separately.

Never deletes by broad prefix or age alone.
Reports logical file sizes only and explicitly does not equate them with
reclaimed disk free space.
"""
from __future__ import annotations

import argparse
import datetime as dt
import fcntl
import json
import os
import re
import shutil
import stat
import sys
import tempfile
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

ARTIFACT_MARKER_NAME = ".spinlab-test-artifact.json"
ARTIFACT_LOCK_NAME = ".spinlab-test-artifact.lock"
ARTIFACT_MARKER_SCHEMA = 1

GUI_WORK_MARKER_NAME = ".spinlab-gui-work-root"
GUI_WORK_MARKER_VALUE = "spinlab-gui-work-v1"

RE_PARALLEL_LOGS = re.compile(r"^spinlab-test-logs-[A-Za-z0-9_]+$")
RE_PARALLEL_CHUNK_LOG = re.compile(r"^chunk\d+\.log$")
RE_PARALLEL_TMP = re.compile(r"^spinlab-tests-\d+-[A-Za-z0-9_]+$")
RE_TEMP_DIR_CHILD = re.compile(r"^TemporaryDirectory\.[A-Za-z0-9_]+$")
RE_WATCHDOG_RUN = re.compile(r"^run-\d{8}T\d{6}Z-(\d+)-[A-Za-z0-9_]+$")
RE_WATCHDOG_SAMPLE = re.compile(r"^sample_\d+\.txt$")
RE_COM_SPINLAB_TESTS = re.compile(r"^com\.spinlab\.tests\.(\d+)$")

DEFAULT_MIN_AGE_HOURS = 24.0
KNOWN_WATCHDOG_FILES = frozenset({"metadata.json", "output.log"})


@dataclass
class ArtifactItem:
    root_kind: str
    name: str
    category: str  # eligible | live | preserved_shared_cache | preserved_evidence | skipped_unknown
    reason: str
    logical_bytes: int
    ownership: str  # marker | legacy | none
    path: str = field(repr=False, default="")
    dev: int = field(repr=False, default=0)
    ino: int = field(repr=False, default=0)
    mtime_ns: int = field(repr=False, default=0)
    producer_kind: str = field(repr=False, default="")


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


def pgid_is_alive(pgid: int) -> bool:
    if pgid <= 0:
        return False
    try:
        os.killpg(pgid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False


def is_flock_held(path: Path) -> Optional[bool]:
    """Return True if an OS flock is held on path, False if missing/free, None if ambiguous/unreadable."""
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return False
    except OSError:
        return None
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        return None
    try:
        flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
        fd = os.open(str(path), flags)
    except OSError:
        return None
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
        except OSError:
            return None
        fcntl.flock(fd, fcntl.LOCK_UN)
        return False
    finally:
        os.close(fd)


def read_regular_file_nofollow(path: Path, max_bytes: int = 65536) -> Optional[bytes]:
    """Read a regular non-symlink file safely; return None on symlink or error."""
    try:
        st = os.lstat(path)
    except OSError:
        return None
    if not stat.S_ISREG(st.st_mode) or st.st_size > max_bytes:
        return None
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(str(path), flags)
    except OSError:
        return None
    try:
        chunks: List[bytes] = []
        remaining = max_bytes + 1
        while remaining > 0:
            data = os.read(fd, min(remaining, 8192))
            if not data:
                break
            chunks.append(data)
            remaining -= len(data)
        raw = b"".join(chunks)
        if len(raw) > max_bytes:
            return None
        return raw
    except OSError:
        return None
    finally:
        os.close(fd)


def read_artifact_marker_state(directory: Path) -> Tuple[str, Optional[Dict[str, Any]]]:
    """Return ('absent', None), ('valid', payload), or ('invalid', None)."""
    marker_path = directory / ARTIFACT_MARKER_NAME
    try:
        os.lstat(marker_path)
    except FileNotFoundError:
        return "absent", None
    except OSError:
        return "invalid", None
    raw = read_regular_file_nofollow(marker_path)
    if raw is None:
        return "invalid", None
    try:
        data = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return "invalid", None
    if not isinstance(data, dict):
        return "invalid", None
    if data.get("schema") != ARTIFACT_MARKER_SCHEMA:
        return "invalid", None
    if not isinstance(data.get("kind"), str) or not data["kind"]:
        return "invalid", None
    return "valid", data


def read_artifact_marker(directory: Path) -> Optional[Dict[str, Any]]:
    state, data = read_artifact_marker_state(directory)
    return data if state == "valid" else None


def read_gui_work_marker(directory: Path) -> bool:
    raw = read_regular_file_nofollow(directory / GUI_WORK_MARKER_NAME, max_bytes=256)
    if raw is None:
        return False
    try:
        return raw.decode("utf-8").strip() == GUI_WORK_MARKER_VALUE
    except UnicodeDecodeError:
        return False


def dir_stats_nofollow(path: Path) -> Tuple[int, bool, int, bool]:
    """Return (logical_bytes, contains_symlink, max_mtime_ns, scan_ok) without following symlinks."""
    try:
        st = os.lstat(path)
    except OSError:
        return 0, False, 0, False
    if stat.S_ISLNK(st.st_mode):
        return 0, True, st.st_mtime_ns, True
    if stat.S_ISREG(st.st_mode):
        return st.st_size, False, st.st_mtime_ns, True
    if not stat.S_ISDIR(st.st_mode):
        return 0, False, st.st_mtime_ns, True

    total = 0
    has_symlink = False
    max_mtime_ns = st.st_mtime_ns
    scan_ok = True

    def _on_walk_error(_exc: OSError) -> None:
        nonlocal scan_ok
        scan_ok = False

    for root, dirs, files in os.walk(path, followlinks=False, onerror=_on_walk_error):
        for name in dirs:
            p = os.path.join(root, name)
            try:
                est = os.lstat(p)
            except OSError:
                scan_ok = False
                continue
            if est.st_mtime_ns > max_mtime_ns:
                max_mtime_ns = est.st_mtime_ns
            if stat.S_ISLNK(est.st_mode):
                has_symlink = True
        for name in files:
            p = os.path.join(root, name)
            try:
                est = os.lstat(p)
            except OSError:
                scan_ok = False
                continue
            if est.st_mtime_ns > max_mtime_ns:
                max_mtime_ns = est.st_mtime_ns
            if stat.S_ISLNK(est.st_mode):
                has_symlink = True
            elif stat.S_ISREG(est.st_mode):
                total += est.st_size
    return total, has_symlink, max_mtime_ns, scan_ok


def write_artifact_marker(
    directory: Path,
    kind: str,
    pid: Optional[int] = None,
    pgid: Optional[int] = None,
) -> Path:
    """Write an ownership marker file inside a producer-created artifact directory."""
    marker_path = directory / ARTIFACT_MARKER_NAME
    actual_pid = os.getpid() if pid is None else pid
    if pgid is None and pid is None:
        try:
            pgid = os.getpgid(0)
        except OSError:
            pgid = None
    payload: Dict[str, Any] = {
        "schema": ARTIFACT_MARKER_SCHEMA,
        "kind": kind,
        "pid": actual_pid,
        "created_at_utc": dt.datetime.now(dt.timezone.utc).isoformat(),
    }
    if isinstance(pgid, int) and pgid > 0:
        payload["pgid"] = pgid
    tmp_path = directory / f"{ARTIFACT_MARKER_NAME}.tmp.{os.getpid()}"
    tmp_path.write_text(json.dumps(payload, sort_keys=True) + "\n", encoding="utf-8")
    os.replace(tmp_path, marker_path)
    return marker_path


def check_gui_queue_state(gui_queue_dir: Path) -> Tuple[str, str]:
    """Return ('idle'|'active'|'unreadable', detail) for GUI queue tasks."""
    if not gui_queue_dir.exists():
        return "idle", "queue_dir_absent"
    if gui_queue_dir.is_symlink() or not gui_queue_dir.is_dir():
        return "unreadable", "gui_queue_not_regular_dir"
    tasks_dir = gui_queue_dir / "tasks"
    if not tasks_dir.exists():
        return "idle", "tasks_dir_absent"
    if tasks_dir.is_symlink() or not tasks_dir.is_dir():
        return "unreadable", "gui_queue_tasks_not_regular_dir"
    try:
        entries = list(os.scandir(tasks_dir))
    except OSError:
        return "unreadable", "gui_queue_tasks_unreadable"
    for entry in entries:
        if not entry.name.endswith(".json"):
            continue
        raw = read_regular_file_nofollow(Path(entry.path), max_bytes=1024 * 1024)
        if raw is None:
            return "unreadable", "gui_queue_task_unreadable"
        try:
            task = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            return "unreadable", "gui_queue_task_corrupt"
        if not isinstance(task, dict):
            return "unreadable", "gui_queue_task_invalid"
        status = task.get("status")
        if status in ("pending", "running"):
            return "active", f"gui_queue_task_{status}"
    return "idle", "gui_queue_idle"


def is_within_grace_period(max_mtime_ns: int, min_age_hours: float, now_ns: Optional[int] = None) -> bool:
    if min_age_hours <= 0:
        return False
    current_ns = time.time_ns() if now_ns is None else now_ns
    age_ns = current_ns - max_mtime_ns
    return age_ns < int(min_age_hours * 3600 * 1_000_000_000)


def check_marker_liveness(directory: Path, marker: Dict[str, Any]) -> Tuple[Optional[str], Optional[str]]:
    """Return (category, reason) if a marked artifact must be preserved, else (None, None)."""
    lock_state = is_flock_held(directory / ARTIFACT_LOCK_NAME)
    if lock_state is True:
        return "live", "artifact_lock_held"
    if lock_state is None:
        return "skipped_unknown", "artifact_lock_unreadable"

    pid = marker.get("pid")
    if isinstance(pid, bool) or not isinstance(pid, int) or pid <= 0:
        return "skipped_unknown", "marker_invalid_pid"
    if pid_is_alive(pid):
        return "live", "owner_pid_alive"

    pgid = marker.get("pgid")
    if pgid is not None:
        if isinstance(pgid, bool) or not isinstance(pgid, int) or pgid <= 0:
            return "skipped_unknown", "marker_invalid_pgid"
        try:
            my_pgid = os.getpgid(0)
        except OSError:
            my_pgid = -1
        if pgid != my_pgid and pgid_is_alive(pgid):
            return "live", "owner_pgid_alive"

    return None, None


def _is_legacy_parallel_logs(directory: Path) -> bool:
    try:
        entries = list(os.scandir(directory))
    except OSError:
        return False
    if not entries:
        return False
    for entry in entries:
        if entry.is_symlink() or not entry.is_file(follow_symlinks=False):
            return False
        if not RE_PARALLEL_CHUNK_LOG.fullmatch(entry.name):
            return False
    return True


def _is_legacy_parallel_tmp(directory: Path) -> bool:
    try:
        entries = list(os.scandir(directory))
    except OSError:
        return False
    if not entries:
        return False
    saw_watchdog = False
    for entry in entries:
        if entry.is_symlink() or not entry.is_dir(follow_symlinks=False):
            return False
        if entry.name == "spinlab-test-watchdog":
            saw_watchdog = True
            # Every child inside the nested watchdog folder must itself be a provable legacy watchdog run.
            try:
                wd_entries = list(os.scandir(entry.path))
            except OSError:
                return False
            for wd_entry in wd_entries:
                if wd_entry.is_symlink() or not wd_entry.is_dir(follow_symlinks=False):
                    return False
                m = RE_WATCHDOG_RUN.fullmatch(wd_entry.name)
                if not m:
                    return False
                if pid_is_alive(int(m.group(1))):
                    return False
                if not _is_legacy_watchdog_run(Path(wd_entry.path)):
                    return False
        elif RE_TEMP_DIR_CHILD.fullmatch(entry.name):
            continue
        else:
            return False
    return saw_watchdog


def _is_legacy_watchdog_run(directory: Path) -> bool:
    try:
        entries = list(os.scandir(directory))
    except OSError:
        return False
    if not entries:
        return False
    saw_metadata = False
    for entry in entries:
        if entry.is_symlink() or not entry.is_file(follow_symlinks=False):
            return False
        if entry.name in KNOWN_WATCHDOG_FILES:
            if entry.name == "metadata.json":
                saw_metadata = True
        elif RE_WATCHDOG_SAMPLE.fullmatch(entry.name):
            continue
        else:
            return False
    if not saw_metadata:
        return False
    meta_raw = read_regular_file_nofollow(directory / "metadata.json", max_bytes=1024 * 1024)
    if meta_raw is None:
        return False
    try:
        meta = json.loads(meta_raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return False
    return isinstance(meta, dict) and "artifact_dir" in meta and "output_log" in meta


def _make_item(
    root_kind: str,
    entry_path: Path,
    st: os.stat_result,
    category: str,
    reason: str,
    ownership: str,
    logical_bytes: int,
    producer_kind: str = "",
) -> ArtifactItem:
    return ArtifactItem(
        root_kind=root_kind,
        name=entry_path.name,
        category=category,
        reason=reason,
        logical_bytes=logical_bytes,
        ownership=ownership,
        path=str(entry_path),
        dev=st.st_dev,
        ino=st.st_ino,
        mtime_ns=st.st_mtime_ns,
        producer_kind=producer_kind,
    )


def _classify_tmpdir_entry(
    entry_path: Path,
    machine_lock_state: Optional[bool],
    marked_only: bool,
    min_age_hours: float = DEFAULT_MIN_AGE_HOURS,
    now_ns: Optional[int] = None,
) -> Optional[ArtifactItem]:
    name = entry_path.name
    if name.startswith("SpinLab"):
        try:
            st = os.lstat(entry_path)
        except OSError:
            return None
        nbytes, has_symlink, _, scan_ok = dir_stats_nofollow(entry_path)
        if not scan_ok:
            reason = "incomplete_scan"
        elif stat.S_ISLNK(st.st_mode):
            reason = "symlink_skipped"
        elif has_symlink:
            reason = "contains_symlink"
        else:
            reason = "uppercase_spinlab_unverified_owner"
        return _make_item("tmpdir_uppercase_spinlab", entry_path, st, "skipped_unknown", reason, "none", nbytes)

    is_logs_name = bool(RE_PARALLEL_LOGS.fullmatch(name))
    is_tmp_name = bool(RE_PARALLEL_TMP.fullmatch(name))
    if not is_logs_name and not is_tmp_name:
        if name.startswith("spinlab-") and name != "spinlab-test-watchdog":
            try:
                st = os.lstat(entry_path)
            except OSError:
                return None
            nbytes, has_symlink, _, scan_ok = dir_stats_nofollow(entry_path)
            if not scan_ok:
                reason = "incomplete_scan"
            elif stat.S_ISLNK(st.st_mode):
                reason = "symlink_skipped"
            elif has_symlink:
                reason = "contains_symlink"
            else:
                reason = "unrecognized_prefix_only"
            return _make_item("tmpdir_other", entry_path, st, "skipped_unknown", reason, "none", nbytes)
        return None

    root_kind = "parallel_test_logs" if is_logs_name else "parallel_test_tmp"
    expected_marker_kind = "parallel-test-logs" if is_logs_name else "parallel-test-tmp"

    try:
        st = os.lstat(entry_path)
    except OSError:
        return None
    if stat.S_ISLNK(st.st_mode):
        return _make_item(root_kind, entry_path, st, "skipped_unknown", "symlink_target", "none", 0)
    if not stat.S_ISDIR(st.st_mode):
        nbytes, _, _, _ = dir_stats_nofollow(entry_path)
        return _make_item(root_kind, entry_path, st, "skipped_unknown", "not_a_directory", "none", nbytes)

    nbytes, has_symlink, max_mtime_ns, scan_ok = dir_stats_nofollow(entry_path)
    if not scan_ok:
        return _make_item(root_kind, entry_path, st, "skipped_unknown", "incomplete_scan", "none", nbytes)
    if has_symlink:
        return _make_item(root_kind, entry_path, st, "skipped_unknown", "contains_symlink", "none", nbytes)

    marker_state, marker = read_artifact_marker_state(entry_path)
    if marker_state == "invalid":
        return _make_item(root_kind, entry_path, st, "skipped_unknown", "invalid_artifact_marker", "none", nbytes)
    if marker_state == "valid" and marker is not None:
        if marker.get("kind") != expected_marker_kind:
            return _make_item(root_kind, entry_path, st, "skipped_unknown", "marker_kind_mismatch", "none", nbytes)
        live_cat, live_reason = check_marker_liveness(entry_path, marker)
        if live_cat is not None and live_reason is not None:
            return _make_item(root_kind, entry_path, st, live_cat, live_reason, "marker", nbytes, expected_marker_kind)
        if is_within_grace_period(max_mtime_ns, min_age_hours, now_ns=now_ns):
            return _make_item(root_kind, entry_path, st, "live", "within_grace_period", "marker", nbytes, expected_marker_kind)
        return _make_item(root_kind, entry_path, st, "eligible", "marked_abandoned", "marker", nbytes, expected_marker_kind)

    if marked_only:
        return _make_item(root_kind, entry_path, st, "skipped_unknown", "marked_only_mode", "none", nbytes)

    is_legacy = _is_legacy_parallel_logs(entry_path) if is_logs_name else _is_legacy_parallel_tmp(entry_path)
    if not is_legacy:
        return _make_item(root_kind, entry_path, st, "skipped_unknown", "unprovable_legacy_contents", "none", nbytes)

    if machine_lock_state is True:
        return _make_item(root_kind, entry_path, st, "live", "machine_test_lock_held", "legacy", nbytes, expected_marker_kind)
    if machine_lock_state is None:
        return _make_item(root_kind, entry_path, st, "skipped_unknown", "machine_test_lock_unreadable", "legacy", nbytes)

    if is_within_grace_period(max_mtime_ns, min_age_hours, now_ns=now_ns):
        return _make_item(root_kind, entry_path, st, "live", "within_grace_period", "legacy", nbytes, expected_marker_kind)

    return _make_item(root_kind, entry_path, st, "eligible", "legacy_fingerprint_verified", "legacy", nbytes, expected_marker_kind)


def _classify_watchdog_entry(
    entry_path: Path,
    machine_lock_state: Optional[bool],
    marked_only: bool,
    min_age_hours: float = DEFAULT_MIN_AGE_HOURS,
    now_ns: Optional[int] = None,
) -> Optional[ArtifactItem]:
    m = RE_WATCHDOG_RUN.fullmatch(entry_path.name)
    try:
        st = os.lstat(entry_path)
    except OSError:
        return None
    if not m:
        nbytes, _, _, _ = dir_stats_nofollow(entry_path)
        return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "unrecognized_watchdog_entry", "none", nbytes)
    if stat.S_ISLNK(st.st_mode):
        return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "symlink_target", "none", 0)
    if not stat.S_ISDIR(st.st_mode):
        nbytes, _, _, _ = dir_stats_nofollow(entry_path)
        return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "not_a_directory", "none", nbytes)

    nbytes, has_symlink, max_mtime_ns, scan_ok = dir_stats_nofollow(entry_path)
    if not scan_ok:
        return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "incomplete_scan", "none", nbytes)
    if has_symlink:
        return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "contains_symlink", "none", nbytes)

    marker_state, marker = read_artifact_marker_state(entry_path)
    if marker_state == "invalid":
        return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "invalid_artifact_marker", "none", nbytes)
    if marker_state == "valid" and marker is not None:
        if marker.get("kind") != "watchdog-run":
            return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "marker_kind_mismatch", "none", nbytes)
        live_cat, live_reason = check_marker_liveness(entry_path, marker)
        if live_cat is not None and live_reason is not None:
            return _make_item("watchdog_run", entry_path, st, live_cat, live_reason, "marker", nbytes, "watchdog-run")
        if is_within_grace_period(max_mtime_ns, min_age_hours, now_ns=now_ns):
            return _make_item("watchdog_run", entry_path, st, "live", "within_grace_period", "marker", nbytes, "watchdog-run")
        return _make_item("watchdog_run", entry_path, st, "eligible", "marked_abandoned", "marker", nbytes, "watchdog-run")

    if marked_only:
        return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "marked_only_mode", "none", nbytes)

    embedded_pid = int(m.group(1))
    if pid_is_alive(embedded_pid):
        return _make_item("watchdog_run", entry_path, st, "live", "embedded_pid_alive", "legacy", nbytes, "watchdog-run")

    if not _is_legacy_watchdog_run(entry_path):
        return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "unprovable_legacy_contents", "none", nbytes)

    if machine_lock_state is True:
        return _make_item("watchdog_run", entry_path, st, "live", "machine_test_lock_held", "legacy", nbytes, "watchdog-run")
    if machine_lock_state is None:
        return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "machine_test_lock_unreadable", "legacy", nbytes)

    if is_within_grace_period(max_mtime_ns, min_age_hours, now_ns=now_ns):
        return _make_item("watchdog_run", entry_path, st, "live", "within_grace_period", "legacy", nbytes, "watchdog-run")

    return _make_item("watchdog_run", entry_path, st, "eligible", "legacy_fingerprint_verified", "legacy", nbytes, "watchdog-run")


def _classify_gui_work_entry(
    entry_path: Path,
    gui_lock_exists: bool,
    gui_queue_state: str,
    gui_queue_detail: str,
    min_age_hours: float = DEFAULT_MIN_AGE_HOURS,
    now_ns: Optional[int] = None,
) -> Optional[ArtifactItem]:
    try:
        st = os.lstat(entry_path)
    except OSError:
        return None
    if stat.S_ISLNK(st.st_mode):
        return _make_item("gui_work", entry_path, st, "skipped_unknown", "symlink_target", "none", 0)
    if not stat.S_ISDIR(st.st_mode):
        nbytes, _, _, _ = dir_stats_nofollow(entry_path)
        return _make_item("gui_work", entry_path, st, "skipped_unknown", "not_a_directory", "none", nbytes)

    nbytes, has_symlink, max_mtime_ns, scan_ok = dir_stats_nofollow(entry_path)
    if not read_gui_work_marker(entry_path):
        return _make_item("gui_work", entry_path, st, "skipped_unknown", "missing_ownership_marker", "none", nbytes)
    if not scan_ok:
        return _make_item("gui_work", entry_path, st, "skipped_unknown", "incomplete_scan", "marker", nbytes)
    if has_symlink:
        return _make_item("gui_work", entry_path, st, "skipped_unknown", "contains_symlink", "marker", nbytes)
    if gui_lock_exists:
        return _make_item("gui_work", entry_path, st, "live", "gui_validation_lock_present", "marker", nbytes, "gui-work")
    if gui_queue_state == "active":
        return _make_item("gui_work", entry_path, st, "live", gui_queue_detail, "marker", nbytes, "gui-work")
    if gui_queue_state == "unreadable":
        return _make_item("gui_work", entry_path, st, "skipped_unknown", gui_queue_detail, "marker", nbytes, "gui-work")
    if is_within_grace_period(max_mtime_ns, min_age_hours, now_ns=now_ns):
        return _make_item("gui_work", entry_path, st, "live", "within_grace_period", "marker", nbytes, "gui-work")
    return _make_item("gui_work", entry_path, st, "eligible", "gui_work_marker_verified", "marker", nbytes, "gui-work")


def _classify_app_support_test_entry(entry_path: Path) -> Optional[ArtifactItem]:
    if not entry_path.name.startswith("com.spinlab.tests."):
        return None
    try:
        st = os.lstat(entry_path)
    except OSError:
        return None
    if stat.S_ISLNK(st.st_mode):
        return _make_item("app_support_test_storage", entry_path, st, "skipped_unknown", "symlink_target", "none", 0)
    nbytes, has_symlink, _, scan_ok = dir_stats_nofollow(entry_path)
    if not scan_ok:
        return _make_item("app_support_test_storage", entry_path, st, "skipped_unknown", "incomplete_scan", "none", nbytes)
    if has_symlink:
        return _make_item("app_support_test_storage", entry_path, st, "skipped_unknown", "contains_symlink", "none", nbytes)
    return _make_item(
        "app_support_test_storage",
        entry_path,
        st,
        "skipped_unknown",
        "managed_by_swift_test_storage_lifecycle",
        "none",
        nbytes,
    )


def scan_inventory(
    tmpdir: Path,
    gui_work_root: Path,
    gui_queue_dir: Path,
    gui_lock_path: Path,
    machine_lock_path: Path,
    marked_only: bool = False,
    min_age_hours: float = DEFAULT_MIN_AGE_HOURS,
    app_support_dir: Optional[Path] = None,
    now_ns: Optional[int] = None,
    scan_errors_out: Optional[List[str]] = None,
) -> List[ArtifactItem]:
    items: List[ArtifactItem] = []
    scan_errors: List[str] = scan_errors_out if scan_errors_out is not None else []
    machine_lock_state = is_flock_held(machine_lock_path)

    # Preserved shared caches and evidence (read-only reporting only).
    if machine_lock_path.exists() or machine_lock_path.is_symlink():
        try:
            st = os.lstat(machine_lock_path)
            nbytes, _, _, _ = dir_stats_nofollow(machine_lock_path)
            items.append(_make_item("machine_lock", machine_lock_path, st, "preserved_shared_cache", "coordination_lock", "none", nbytes))
        except OSError:
            scan_errors.append("machine_lock_stat_failed")
    if gui_lock_path.exists() or gui_lock_path.is_symlink():
        try:
            st = os.lstat(gui_lock_path)
            nbytes, _, _, _ = dir_stats_nofollow(gui_lock_path)
            items.append(_make_item("gui_lock", gui_lock_path, st, "preserved_shared_cache", "gui_validation_lock", "none", nbytes))
        except OSError:
            scan_errors.append("gui_lock_stat_failed")
    if gui_queue_dir.exists() or gui_queue_dir.is_symlink():
        try:
            st = os.lstat(gui_queue_dir)
            nbytes, _, _, _ = dir_stats_nofollow(gui_queue_dir)
            items.append(_make_item("gui_queue", gui_queue_dir, st, "preserved_evidence", "gui_queue_state_and_evidence", "none", nbytes))
        except OSError:
            scan_errors.append("gui_queue_stat_failed")

    # $TMPDIR entries
    if tmpdir.is_dir() and not tmpdir.is_symlink():
        try:
            for entry in sorted(os.scandir(tmpdir), key=lambda e: e.name):
                item = _classify_tmpdir_entry(
                    Path(entry.path),
                    machine_lock_state,
                    marked_only,
                    min_age_hours=min_age_hours,
                    now_ns=now_ns,
                )
                if item is not None:
                    items.append(item)
        except OSError:
            scan_errors.append("tmpdir_scan_failed")

        watchdog_root = tmpdir / "spinlab-test-watchdog"
        if watchdog_root.is_dir() and not watchdog_root.is_symlink():
            try:
                for entry in sorted(os.scandir(watchdog_root), key=lambda e: e.name):
                    item = _classify_watchdog_entry(
                        Path(entry.path),
                        machine_lock_state,
                        marked_only,
                        min_age_hours=min_age_hours,
                        now_ns=now_ns,
                    )
                    if item is not None:
                        items.append(item)
            except OSError:
                scan_errors.append("watchdog_root_scan_failed")

    # GUI validation workspaces
    gui_lock_exists = os.path.lexists(gui_lock_path)
    gui_queue_state, gui_queue_detail = check_gui_queue_state(gui_queue_dir)
    if gui_work_root.is_dir() and not gui_work_root.is_symlink():
        try:
            for entry in sorted(os.scandir(gui_work_root), key=lambda e: e.name):
                item = _classify_gui_work_entry(
                    Path(entry.path),
                    gui_lock_exists,
                    gui_queue_state,
                    gui_queue_detail,
                    min_age_hours=min_age_hours,
                    now_ns=now_ns,
                )
                if item is not None:
                    items.append(item)
        except OSError:
            scan_errors.append("gui_work_root_scan_failed")

    # Read-only inventory of Application Support/com.spinlab.tests.* (managed by Swift TestStorageLifecycle)
    if app_support_dir is not None and app_support_dir.is_dir() and not app_support_dir.is_symlink():
        try:
            for entry in sorted(os.scandir(app_support_dir), key=lambda e: e.name):
                item = _classify_app_support_test_entry(Path(entry.path))
                if item is not None:
                    items.append(item)
        except OSError:
            scan_errors.append("app_support_scan_failed")

    return items


def revalidate_before_delete(
    item: ArtifactItem,
    machine_lock_path: Path,
    gui_lock_path: Path,
    gui_queue_dir: Path,
    marked_only: bool,
    min_age_hours: float = DEFAULT_MIN_AGE_HOURS,
    now_ns: Optional[int] = None,
) -> Optional[str]:
    """Re-check identity, non-symlink invariant, ownership, grace period, and locks immediately before deletion.

    Returns None when safe to remove, or a skip reason string otherwise.
    """
    p = Path(item.path)
    try:
        st = os.lstat(p)
    except FileNotFoundError:
        return "already_gone"
    except OSError:
        return "stat_failed_before_delete"

    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        return "changed_during_cleanup"
    if st.st_dev != item.dev or st.st_ino != item.ino:
        return "changed_during_cleanup"

    machine_lock_state = is_flock_held(machine_lock_path)
    if item.root_kind in ("parallel_test_logs", "parallel_test_tmp"):
        fresh = _classify_tmpdir_entry(p, machine_lock_state, marked_only, min_age_hours=min_age_hours, now_ns=now_ns)
    elif item.root_kind == "watchdog_run":
        fresh = _classify_watchdog_entry(p, machine_lock_state, marked_only, min_age_hours=min_age_hours, now_ns=now_ns)
    elif item.root_kind == "gui_work":
        gui_lock_exists = os.path.lexists(gui_lock_path)
        gq_state, gq_detail = check_gui_queue_state(gui_queue_dir)
        fresh = _classify_gui_work_entry(p, gui_lock_exists, gq_state, gq_detail, min_age_hours=min_age_hours, now_ns=now_ns)
    else:
        return "unrecognized_root_kind"

    if fresh is None:
        return "changed_during_cleanup"
    if fresh.category != "eligible":
        return fresh.reason
    if fresh.dev != item.dev or fresh.ino != item.ino:
        return "changed_during_cleanup"
    return None


def summarize_items(items: List[ArtifactItem]) -> Dict[str, Any]:
    by_category: Dict[str, Dict[str, int]] = {}
    by_root: Dict[str, Dict[str, int]] = {}
    skipped_reasons: Dict[str, int] = {}

    for it in items:
        cat = by_category.setdefault(it.category, {"count": 0, "logical_bytes": 0})
        cat["count"] += 1
        cat["logical_bytes"] += it.logical_bytes

        rk = by_root.setdefault(f"{it.root_kind}:{it.category}", {"count": 0, "logical_bytes": 0})
        rk["count"] += 1
        rk["logical_bytes"] += it.logical_bytes

        if it.category != "eligible":
            skipped_reasons[it.reason] = skipped_reasons.get(it.reason, 0) + 1

    return {
        "by_category": by_category,
        "by_root": by_root,
        "skipped_reasons": skipped_reasons,
        "eligible_count": by_category.get("eligible", {}).get("count", 0),
        "eligible_logical_bytes": by_category.get("eligible", {}).get("logical_bytes", 0),
        "size_note": "logical_bytes are file sizes only; do not infer reclaimed disk free space from them",
    }


def _rmtree_with_errors(path: Path) -> List[str]:
    errors: List[str] = []

    def _on_error(func: Any, failed_path: str, exc_info: Any) -> None:
        exc = exc_info[1]
        errors.append(f"{Path(failed_path).name}: {type(exc).__name__}")

    shutil.rmtree(path, onerror=_on_error)
    return errors


def execute_clean(
    tmpdir: Path,
    gui_work_root: Path,
    gui_queue_dir: Path,
    gui_lock_path: Path,
    machine_lock_path: Path,
    cleanup_lock_path: Path,
    marked_only: bool = False,
    min_age_hours: float = DEFAULT_MIN_AGE_HOURS,
    max_remove: Optional[int] = None,
    app_support_dir: Optional[Path] = None,
    now_ns: Optional[int] = None,
    before_delete_hook: Optional[Callable[[ArtifactItem], None]] = None,
    remover: Callable[[Path], List[str]] = _rmtree_with_errors,
) -> Tuple[int, Dict[str, Any]]:
    cleanup_lock_path.parent.mkdir(parents=True, exist_ok=True)
    lock_flags = os.O_CREAT | os.O_RDWR | getattr(os, "O_NOFOLLOW", 0)
    try:
        lock_fd = os.open(str(cleanup_lock_path), lock_flags, 0o600)
    except OSError as exc:
        return 1, {
            "mode": "clean",
            "status": "lock_error",
            "skipped_reasons": {"cleanup_lock_unreadable": 1},
            "removed_count": 0,
            "removed_logical_bytes": 0,
            "errors": [{"root_kind": "cleanup_lock", "name": cleanup_lock_path.name, "errors": type(exc).__name__}],
            "remaining_eligible_count": 0,
            "remaining_eligible_logical_bytes": 0,
            "size_note": "logical_bytes are file sizes only; do not infer reclaimed disk free space from them",
        }
    try:
        try:
            lock_st = os.fstat(lock_fd)
            if not stat.S_ISREG(lock_st.st_mode):
                return 1, {
                    "mode": "clean",
                    "status": "lock_error",
                    "skipped_reasons": {"cleanup_lock_not_regular": 1},
                    "removed_count": 0,
                    "removed_logical_bytes": 0,
                    "errors": [{"root_kind": "cleanup_lock", "name": cleanup_lock_path.name, "errors": "NotRegularFile"}],
                    "remaining_eligible_count": 0,
                    "remaining_eligible_logical_bytes": 0,
                    "size_note": "logical_bytes are file sizes only; do not infer reclaimed disk free space from them",
                }
            fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return 0, {
                "mode": "clean",
                "status": "skipped_busy",
                "skipped_reasons": {"cleanup_lock_busy": 1},
                "removed_count": 0,
                "removed_logical_bytes": 0,
                "errors": [],
                "remaining_eligible_count": 0,
                "remaining_eligible_logical_bytes": 0,
                "size_note": "logical_bytes are file sizes only; do not infer reclaimed disk free space from them",
            }
        except OSError as exc:
            return 1, {
                "mode": "clean",
                "status": "lock_error",
                "skipped_reasons": {"cleanup_lock_unreadable": 1},
                "removed_count": 0,
                "removed_logical_bytes": 0,
                "errors": [{"root_kind": "cleanup_lock", "name": cleanup_lock_path.name, "errors": type(exc).__name__}],
                "remaining_eligible_count": 0,
                "remaining_eligible_logical_bytes": 0,
                "size_note": "logical_bytes are file sizes only; do not infer reclaimed disk free space from them",
            }

        scan_errors: List[str] = []
        items = scan_inventory(
            tmpdir=tmpdir,
            gui_work_root=gui_work_root,
            gui_queue_dir=gui_queue_dir,
            gui_lock_path=gui_lock_path,
            machine_lock_path=machine_lock_path,
            marked_only=marked_only,
            min_age_hours=min_age_hours,
            app_support_dir=app_support_dir,
            now_ns=now_ns,
            scan_errors_out=scan_errors,
        )
        summary = summarize_items(items)
        skipped_reasons = dict(summary["skipped_reasons"])

        removed_count = 0
        removed_bytes = 0
        errors: List[Dict[str, str]] = [
            {"root_kind": "scan", "name": err, "errors": err} for err in scan_errors
        ]

        if not scan_errors:
            for item in items:
                if item.category != "eligible":
                    continue
                if max_remove is not None and removed_count >= max_remove:
                    skipped_reasons["max_remove_reached"] = skipped_reasons.get("max_remove_reached", 0) + 1
                    continue
                if before_delete_hook is not None:
                    before_delete_hook(item)
                skip_reason = revalidate_before_delete(
                    item=item,
                    machine_lock_path=machine_lock_path,
                    gui_lock_path=gui_lock_path,
                    gui_queue_dir=gui_queue_dir,
                    marked_only=marked_only,
                    min_age_hours=min_age_hours,
                    now_ns=now_ns,
                )
                if skip_reason is not None:
                    skipped_reasons[skip_reason] = skipped_reasons.get(skip_reason, 0) + 1
                    continue
                rm_errors = remover(Path(item.path))
                if rm_errors:
                    errors.append({"root_kind": item.root_kind, "name": item.name, "errors": "; ".join(rm_errors)})
                else:
                    removed_count += 1
                    removed_bytes += item.logical_bytes

        rem_scan_errors: List[str] = []
        remaining = scan_inventory(
            tmpdir=tmpdir,
            gui_work_root=gui_work_root,
            gui_queue_dir=gui_queue_dir,
            gui_lock_path=gui_lock_path,
            machine_lock_path=machine_lock_path,
            marked_only=marked_only,
            min_age_hours=min_age_hours,
            app_support_dir=app_support_dir,
            now_ns=now_ns,
            scan_errors_out=rem_scan_errors,
        )
        rem_summary = summarize_items(remaining)
        exit_code = 1 if errors or rem_scan_errors else 0
        report = {
            "mode": "clean",
            "status": "partial_failure" if (errors or rem_scan_errors) else "ok",
            "removed_count": removed_count,
            "removed_logical_bytes": removed_bytes,
            "skipped_reasons": skipped_reasons,
            "errors": errors,
            "scan_errors": sorted(set(scan_errors + rem_scan_errors)),
            "remaining_eligible_count": rem_summary["eligible_count"],
            "remaining_eligible_logical_bytes": rem_summary["eligible_logical_bytes"],
            "by_category": rem_summary["by_category"],
            "size_note": summary["size_note"],
        }
        return exit_code, report
    finally:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
        except OSError:
            pass
        os.close(lock_fd)


def _format_bytes(n: int) -> str:
    if n < 1024:
        return f"{n} B"
    if n < 1024 * 1024:
        return f"{n / 1024:.1f} KiB"
    if n < 1024 * 1024 * 1024:
        return f"{n / (1024 * 1024):.1f} MiB"
    return f"{n / (1024 * 1024 * 1024):.2f} GiB"


def _print_report(report: Dict[str, Any], as_json: bool) -> None:
    if as_json:
        print(json.dumps(report, indent=2, sort_keys=True))
        return
    mode = report["mode"]
    if mode in ("status", "dry-run"):
        print(f"[cleanup-test-artifacts] mode={mode}")
        for cat in ("eligible", "live", "preserved_evidence", "preserved_shared_cache", "skipped_unknown"):
            info = report["by_category"].get(cat)
            if info:
                print(f"  {cat}: count={info['count']} logical_size={_format_bytes(info['logical_bytes'])}")
        if report["skipped_reasons"]:
            reasons = ", ".join(f"{k}={v}" for k, v in sorted(report["skipped_reasons"].items()))
            print(f"  skipped_reasons: {reasons}")
        print(f"  note: {report['size_note']}")
    else:
        print(
            f"[cleanup-test-artifacts] mode=clean status={report['status']} "
            f"removed={report['removed_count']} ({_format_bytes(report['removed_logical_bytes'])}) "
            f"remaining_eligible={report['remaining_eligible_count']} "
            f"({_format_bytes(report['remaining_eligible_logical_bytes'])})"
        )
        if report["skipped_reasons"]:
            reasons = ", ".join(f"{k}={v}" for k, v in sorted(report["skipped_reasons"].items()))
            print(f"  skipped_reasons: {reasons}")
        if report["errors"]:
            for err in report["errors"]:
                print(f"  error: {err['root_kind']}/{err['name']}: {err['errors']}", file=sys.stderr)
        print(f"  note: {report['size_note']}")


def parse_args(argv: Optional[List[str]] = None) -> argparse.Namespace:
    ap = argparse.ArgumentParser(description="Inspect and safely reclaim abandoned SpinLab test artifacts.")
    ap.add_argument("command", choices=("status", "dry-run", "clean"))
    ap.add_argument("--json", action="store_true", help="Print JSON output (sanitized, no private paths).")
    ap.add_argument("--quiet-if-empty", action="store_true", help="In clean mode, print nothing if nothing removed and no errors.")
    ap.add_argument("--marked-only", action="store_true", help="Only treat marker-bearing artifacts as eligible.")
    ap.add_argument("--min-age-hours", type=float, default=DEFAULT_MIN_AGE_HOURS, help="Minimum age in hours before abandoned artifacts become eligible (default: 24).")
    ap.add_argument("--max-remove", type=int, default=None, help="Maximum number of eligible items to remove in a single clean run.")
    ap.add_argument("--tmpdir", default=None)
    ap.add_argument("--gui-work-root", default=os.environ.get("SPINLAB_GUI_WORK_ROOT"))
    ap.add_argument("--gui-queue-dir", default=os.environ.get("SPINLAB_GUI_QUEUE_DIR"))
    ap.add_argument("--gui-lock-path", default=os.environ.get("SPINLAB_GUI_LOCK_PATH"))
    ap.add_argument("--machine-lock-path", default=os.environ.get("SPINLAB_TEST_LOCK_FILE"))
    ap.add_argument("--cleanup-lock-path", default=None)
    ap.add_argument("--app-support-dir", default=None, help="Optional Application Support root for read-only com.spinlab.tests.* inventory.")
    return ap.parse_args(argv)


def main(argv: Optional[List[str]] = None) -> int:
    args = parse_args(argv)
    home = Path.home()
    tmpdir = Path(args.tmpdir).expanduser() if args.tmpdir else Path(tempfile.gettempdir())
    gui_work_root = Path(args.gui_work_root).expanduser() if args.gui_work_root else home / "Library" / "Caches" / "spinlab-gui-work"
    gui_queue_dir = Path(args.gui_queue_dir).expanduser() if args.gui_queue_dir else home / "Library" / "Caches" / "spinlab-gui-queue"
    gui_lock_path = Path(args.gui_lock_path).expanduser() if args.gui_lock_path else home / "Library" / "Caches" / "spinlab-gui-validation.lock"
    machine_lock_path = Path(args.machine_lock_path).expanduser() if args.machine_lock_path else home / ".cache" / "spinlab" / "full-test-run.lock"
    cleanup_lock_path = Path(args.cleanup_lock_path).expanduser() if args.cleanup_lock_path else home / ".cache" / "spinlab" / "cleanup-test-artifacts.lock"
    app_support_dir = Path(args.app_support_dir).expanduser() if args.app_support_dir else home / "Library" / "Application Support"

    if args.min_age_hours < 0:
        print("error: --min-age-hours must be non-negative", file=sys.stderr)
        return 2
    if args.max_remove is not None and args.max_remove < 0:
        print("error: --max-remove must be non-negative", file=sys.stderr)
        return 2

    if args.command in ("status", "dry-run"):
        scan_errors: List[str] = []
        items = scan_inventory(
            tmpdir=tmpdir,
            gui_work_root=gui_work_root,
            gui_queue_dir=gui_queue_dir,
            gui_lock_path=gui_lock_path,
            machine_lock_path=machine_lock_path,
            marked_only=args.marked_only,
            min_age_hours=args.min_age_hours,
            app_support_dir=app_support_dir,
            scan_errors_out=scan_errors,
        )
        summary = summarize_items(items)
        report: Dict[str, Any] = {"mode": args.command, "scan_errors": scan_errors, **summary}
        _print_report(report, args.json)
        return 1 if scan_errors else 0

    exit_code, report = execute_clean(
        tmpdir=tmpdir,
        gui_work_root=gui_work_root,
        gui_queue_dir=gui_queue_dir,
        gui_lock_path=gui_lock_path,
        machine_lock_path=machine_lock_path,
        cleanup_lock_path=cleanup_lock_path,
        marked_only=args.marked_only,
        min_age_hours=args.min_age_hours,
        max_remove=args.max_remove,
        app_support_dir=app_support_dir,
    )
    if args.quiet_if_empty and report.get("removed_count", 0) == 0 and not report.get("errors"):
        return exit_code
    _print_report(report, args.json)
    return exit_code


if __name__ == "__main__":
    sys.exit(main())
