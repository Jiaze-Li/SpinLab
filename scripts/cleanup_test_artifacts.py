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
RE_WATCHDOG_RUN = re.compile(r"^run-\d{8}T\d{6}Z-(\d+)-[A-Za-z0-9_]+$")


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


def is_flock_held(path: Path) -> Optional[bool]:
    """Return True if an OS flock is held on path, False if free/missing, None if unreadable."""
    if not path.exists() or path.is_symlink():
        return False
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


def read_artifact_marker(directory: Path) -> Optional[Dict[str, Any]]:
    raw = read_regular_file_nofollow(directory / ARTIFACT_MARKER_NAME)
    if raw is None:
        return None
    try:
        data = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return None
    if not isinstance(data, dict):
        return None
    if data.get("schema") != ARTIFACT_MARKER_SCHEMA:
        return None
    if not isinstance(data.get("kind"), str) or not data["kind"]:
        return None
    return data


def read_gui_work_marker(directory: Path) -> bool:
    raw = read_regular_file_nofollow(directory / GUI_WORK_MARKER_NAME, max_bytes=256)
    if raw is None:
        return False
    try:
        return raw.decode("utf-8").strip() == GUI_WORK_MARKER_VALUE
    except UnicodeDecodeError:
        return False


def dir_stats_nofollow(path: Path) -> Tuple[int, bool]:
    """Return (logical_bytes, contains_symlink) without following symlinks."""
    try:
        st = os.lstat(path)
    except OSError:
        return 0, False
    if stat.S_ISLNK(st.st_mode):
        return 0, True
    if stat.S_ISREG(st.st_mode):
        return st.st_size, False
    if not stat.S_ISDIR(st.st_mode):
        return 0, False

    total = 0
    has_symlink = False
    for root, dirs, files in os.walk(path, followlinks=False):
        for name in dirs:
            p = os.path.join(root, name)
            try:
                est = os.lstat(p)
            except OSError:
                continue
            if stat.S_ISLNK(est.st_mode):
                has_symlink = True
        for name in files:
            p = os.path.join(root, name)
            try:
                est = os.lstat(p)
            except OSError:
                continue
            if stat.S_ISLNK(est.st_mode):
                has_symlink = True
            elif stat.S_ISREG(est.st_mode):
                total += est.st_size
    return total, has_symlink


def write_artifact_marker(directory: Path, kind: str, pid: Optional[int] = None) -> Path:
    """Write an ownership marker file inside a producer-created artifact directory."""
    marker_path = directory / ARTIFACT_MARKER_NAME
    payload = {
        "schema": ARTIFACT_MARKER_SCHEMA,
        "kind": kind,
        "pid": os.getpid() if pid is None else pid,
        "created_at_utc": dt.datetime.now(dt.timezone.utc).isoformat(),
    }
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


def check_marker_liveness(directory: Path, marker: Dict[str, Any]) -> Optional[str]:
    """Return a skip reason if a marked artifact is still live/locked, else None."""
    lock_state = is_flock_held(directory / ARTIFACT_LOCK_NAME)
    if lock_state is True:
        return "artifact_lock_held"
    if lock_state is None:
        return "artifact_lock_unreadable"
    pid = marker.get("pid")
    if isinstance(pid, int) and pid > 0 and pid_is_alive(pid):
        return "owner_pid_alive"
    return None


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
    watchdog_sub = directory / "spinlab-test-watchdog"
    try:
        st = os.lstat(watchdog_sub)
    except OSError:
        return False
    return stat.S_ISDIR(st.st_mode) and not stat.S_ISLNK(st.st_mode)


def _is_legacy_watchdog_run(directory: Path) -> bool:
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
) -> Optional[ArtifactItem]:
    name = entry_path.name
    is_logs_name = bool(RE_PARALLEL_LOGS.fullmatch(name))
    is_tmp_name = bool(RE_PARALLEL_TMP.fullmatch(name))
    if not is_logs_name and not is_tmp_name:
        if name.startswith("spinlab-") and name != "spinlab-test-watchdog":
            try:
                st = os.lstat(entry_path)
            except OSError:
                return None
            nbytes, has_symlink = dir_stats_nofollow(entry_path)
            reason = "symlink_skipped" if stat.S_ISLNK(st.st_mode) else (
                "contains_symlink" if has_symlink else "unrecognized_prefix_only"
            )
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
        nbytes, _ = dir_stats_nofollow(entry_path)
        return _make_item(root_kind, entry_path, st, "skipped_unknown", "not_a_directory", "none", nbytes)

    nbytes, has_symlink = dir_stats_nofollow(entry_path)
    if has_symlink:
        return _make_item(root_kind, entry_path, st, "skipped_unknown", "contains_symlink", "none", nbytes)

    marker = read_artifact_marker(entry_path)
    if marker is not None:
        if marker.get("kind") != expected_marker_kind:
            return _make_item(root_kind, entry_path, st, "skipped_unknown", "marker_kind_mismatch", "none", nbytes)
        live_reason = check_marker_liveness(entry_path, marker)
        if live_reason is not None:
            return _make_item(root_kind, entry_path, st, "live", live_reason, "marker", nbytes, expected_marker_kind)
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

    return _make_item(root_kind, entry_path, st, "eligible", "legacy_fingerprint_verified", "legacy", nbytes, expected_marker_kind)


def _classify_watchdog_entry(
    entry_path: Path,
    machine_lock_state: Optional[bool],
    marked_only: bool,
) -> Optional[ArtifactItem]:
    m = RE_WATCHDOG_RUN.fullmatch(entry_path.name)
    try:
        st = os.lstat(entry_path)
    except OSError:
        return None
    if not m:
        nbytes, _ = dir_stats_nofollow(entry_path)
        return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "unrecognized_watchdog_entry", "none", nbytes)
    if stat.S_ISLNK(st.st_mode):
        return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "symlink_target", "none", 0)
    if not stat.S_ISDIR(st.st_mode):
        nbytes, _ = dir_stats_nofollow(entry_path)
        return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "not_a_directory", "none", nbytes)

    nbytes, has_symlink = dir_stats_nofollow(entry_path)
    if has_symlink:
        return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "contains_symlink", "none", nbytes)

    marker = read_artifact_marker(entry_path)
    if marker is not None:
        if marker.get("kind") != "watchdog-run":
            return _make_item("watchdog_run", entry_path, st, "skipped_unknown", "marker_kind_mismatch", "none", nbytes)
        live_reason = check_marker_liveness(entry_path, marker)
        if live_reason is not None:
            return _make_item("watchdog_run", entry_path, st, "live", live_reason, "marker", nbytes, "watchdog-run")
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

    return _make_item("watchdog_run", entry_path, st, "eligible", "legacy_fingerprint_verified", "legacy", nbytes, "watchdog-run")


def _classify_gui_work_entry(
    entry_path: Path,
    gui_lock_exists: bool,
    gui_queue_state: str,
    gui_queue_detail: str,
) -> Optional[ArtifactItem]:
    try:
        st = os.lstat(entry_path)
    except OSError:
        return None
    if stat.S_ISLNK(st.st_mode):
        return _make_item("gui_work", entry_path, st, "skipped_unknown", "symlink_target", "none", 0)
    if not stat.S_ISDIR(st.st_mode):
        nbytes, _ = dir_stats_nofollow(entry_path)
        return _make_item("gui_work", entry_path, st, "skipped_unknown", "not_a_directory", "none", nbytes)

    nbytes, has_symlink = dir_stats_nofollow(entry_path)
    if not read_gui_work_marker(entry_path):
        return _make_item("gui_work", entry_path, st, "skipped_unknown", "missing_ownership_marker", "none", nbytes)
    if has_symlink:
        return _make_item("gui_work", entry_path, st, "skipped_unknown", "contains_symlink", "marker", nbytes)
    if gui_lock_exists:
        return _make_item("gui_work", entry_path, st, "live", "gui_validation_lock_present", "marker", nbytes, "gui-work")
    if gui_queue_state == "active":
        return _make_item("gui_work", entry_path, st, "live", gui_queue_detail, "marker", nbytes, "gui-work")
    if gui_queue_state == "unreadable":
        return _make_item("gui_work", entry_path, st, "skipped_unknown", gui_queue_detail, "marker", nbytes, "gui-work")
    return _make_item("gui_work", entry_path, st, "eligible", "gui_work_marker_verified", "marker", nbytes, "gui-work")


def scan_inventory(
    tmpdir: Path,
    gui_work_root: Path,
    gui_queue_dir: Path,
    gui_lock_path: Path,
    machine_lock_path: Path,
    marked_only: bool = False,
) -> List[ArtifactItem]:
    items: List[ArtifactItem] = []
    machine_lock_state = is_flock_held(machine_lock_path)

    # Preserved shared caches and evidence (read-only reporting only).
    if machine_lock_path.exists() or machine_lock_path.is_symlink():
        try:
            st = os.lstat(machine_lock_path)
            nbytes, _ = dir_stats_nofollow(machine_lock_path)
            items.append(_make_item("machine_lock", machine_lock_path, st, "preserved_shared_cache", "coordination_lock", "none", nbytes))
        except OSError:
            pass
    if gui_lock_path.exists() or gui_lock_path.is_symlink():
        try:
            st = os.lstat(gui_lock_path)
            nbytes, _ = dir_stats_nofollow(gui_lock_path)
            items.append(_make_item("gui_lock", gui_lock_path, st, "preserved_shared_cache", "gui_validation_lock", "none", nbytes))
        except OSError:
            pass
    if gui_queue_dir.exists() or gui_queue_dir.is_symlink():
        try:
            st = os.lstat(gui_queue_dir)
            nbytes, _ = dir_stats_nofollow(gui_queue_dir)
            items.append(_make_item("gui_queue", gui_queue_dir, st, "preserved_evidence", "gui_queue_state_and_evidence", "none", nbytes))
        except OSError:
            pass

    # $TMPDIR entries
    if tmpdir.is_dir() and not tmpdir.is_symlink():
        try:
            for entry in sorted(os.scandir(tmpdir), key=lambda e: e.name):
                item = _classify_tmpdir_entry(Path(entry.path), machine_lock_state, marked_only)
                if item is not None:
                    items.append(item)
        except OSError:
            pass

        watchdog_root = tmpdir / "spinlab-test-watchdog"
        if watchdog_root.is_dir() and not watchdog_root.is_symlink():
            try:
                for entry in sorted(os.scandir(watchdog_root), key=lambda e: e.name):
                    item = _classify_watchdog_entry(Path(entry.path), machine_lock_state, marked_only)
                    if item is not None:
                        items.append(item)
            except OSError:
                pass

    # GUI validation workspaces
    gui_lock_exists = os.path.lexists(gui_lock_path)
    gui_queue_state, gui_queue_detail = check_gui_queue_state(gui_queue_dir)
    if gui_work_root.is_dir() and not gui_work_root.is_symlink():
        try:
            for entry in sorted(os.scandir(gui_work_root), key=lambda e: e.name):
                item = _classify_gui_work_entry(Path(entry.path), gui_lock_exists, gui_queue_state, gui_queue_detail)
                if item is not None:
                    items.append(item)
        except OSError:
            pass

    return items


def revalidate_before_delete(
    item: ArtifactItem,
    machine_lock_path: Path,
    gui_lock_path: Path,
    gui_queue_dir: Path,
    marked_only: bool,
) -> Optional[str]:
    """Re-check identity, non-symlink invariant, ownership, and locks immediately before deletion.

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
        fresh = _classify_tmpdir_entry(p, machine_lock_state, marked_only)
    elif item.root_kind == "watchdog_run":
        fresh = _classify_watchdog_entry(p, machine_lock_state, marked_only)
    elif item.root_kind == "gui_work":
        gui_lock_exists = os.path.lexists(gui_lock_path)
        gq_state, gq_detail = check_gui_queue_state(gui_queue_dir)
        fresh = _classify_gui_work_entry(p, gui_lock_exists, gq_state, gq_detail)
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
    before_delete_hook: Optional[Callable[[ArtifactItem], None]] = None,
    remover: Callable[[Path], List[str]] = _rmtree_with_errors,
) -> Tuple[int, Dict[str, Any]]:
    cleanup_lock_path.parent.mkdir(parents=True, exist_ok=True)
    lock_fd = os.open(str(cleanup_lock_path), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        try:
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

        items = scan_inventory(
            tmpdir=tmpdir,
            gui_work_root=gui_work_root,
            gui_queue_dir=gui_queue_dir,
            gui_lock_path=gui_lock_path,
            machine_lock_path=machine_lock_path,
            marked_only=marked_only,
        )
        summary = summarize_items(items)
        skipped_reasons = dict(summary["skipped_reasons"])

        removed_count = 0
        removed_bytes = 0
        errors: List[Dict[str, str]] = []

        for item in items:
            if item.category != "eligible":
                continue
            if before_delete_hook is not None:
                before_delete_hook(item)
            skip_reason = revalidate_before_delete(
                item=item,
                machine_lock_path=machine_lock_path,
                gui_lock_path=gui_lock_path,
                gui_queue_dir=gui_queue_dir,
                marked_only=marked_only,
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

        remaining = scan_inventory(
            tmpdir=tmpdir,
            gui_work_root=gui_work_root,
            gui_queue_dir=gui_queue_dir,
            gui_lock_path=gui_lock_path,
            machine_lock_path=machine_lock_path,
            marked_only=marked_only,
        )
        rem_summary = summarize_items(remaining)
        exit_code = 1 if errors else 0
        report = {
            "mode": "clean",
            "status": "partial_failure" if errors else "ok",
            "removed_count": removed_count,
            "removed_logical_bytes": removed_bytes,
            "skipped_reasons": skipped_reasons,
            "errors": errors,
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
    ap.add_argument("--tmpdir", default=None)
    ap.add_argument("--gui-work-root", default=os.environ.get("SPINLAB_GUI_WORK_ROOT"))
    ap.add_argument("--gui-queue-dir", default=os.environ.get("SPINLAB_GUI_QUEUE_DIR"))
    ap.add_argument("--gui-lock-path", default=None)
    ap.add_argument("--machine-lock-path", default=os.environ.get("SPINLAB_TEST_LOCK_FILE"))
    ap.add_argument("--cleanup-lock-path", default=None)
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

    if args.command in ("status", "dry-run"):
        items = scan_inventory(
            tmpdir=tmpdir,
            gui_work_root=gui_work_root,
            gui_queue_dir=gui_queue_dir,
            gui_lock_path=gui_lock_path,
            machine_lock_path=machine_lock_path,
            marked_only=args.marked_only,
        )
        summary = summarize_items(items)
        report: Dict[str, Any] = {"mode": args.command, **summary}
        _print_report(report, args.json)
        return 0

    exit_code, report = execute_clean(
        tmpdir=tmpdir,
        gui_work_root=gui_work_root,
        gui_queue_dir=gui_queue_dir,
        gui_lock_path=gui_lock_path,
        machine_lock_path=machine_lock_path,
        cleanup_lock_path=cleanup_lock_path,
        marked_only=args.marked_only,
    )
    if args.quiet_if_empty and report.get("removed_count", 0) == 0 and not report.get("errors"):
        return exit_code
    _print_report(report, args.json)
    return exit_code


if __name__ == "__main__":
    sys.exit(main())
