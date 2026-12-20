#!/usr/bin/env python3
"""Isolated fixture tests for scripts/cleanup_test_artifacts.py and producer hooks."""
from __future__ import annotations

import fcntl
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "scripts"))

import cleanup_test_artifacts as cta  # noqa: E402
import run_tests_in_parallel as rtp  # noqa: E402
import swift_test_watchdog as watchdog  # noqa: E402


DEAD_PID = 999999


def _age_tree(path: Path, hours: float = 48.0) -> None:
    """Set mtime/atime of path and all descendants to `hours` ago."""
    ts = time.time() - hours * 3600.0
    if path.is_symlink():
        return
    if path.is_dir():
        for root, dirs, files in os.walk(path, topdown=False, followlinks=False):
            for name in files:
                p = os.path.join(root, name)
                if not os.path.islink(p):
                    os.utime(p, (ts, ts))
            for name in dirs:
                p = os.path.join(root, name)
                if not os.path.islink(p):
                    os.utime(p, (ts, ts))
    os.utime(path, (ts, ts))


class TestCleanupTestArtifacts(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="cta-fixture-")
        self.root = Path(self._tmp.name)
        self.tmpdir = self.root / "tmp"
        self.gui_work = self.root / "gui-work"
        self.gui_queue = self.root / "gui-queue"
        self.gui_lock = self.root / "gui-validation.lock"
        self.machine_lock = self.root / "full-test-run.lock"
        self.cleanup_lock = self.root / "cleanup.lock"
        self.app_support = self.root / "app-support"
        self.fake_home = self.root / "fake-home"
        self.tmpdir.mkdir()
        self.gui_work.mkdir()
        self.app_support.mkdir()
        self.fake_home.mkdir()

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _cli_env(self, **extra: str) -> dict[str, str]:
        env = dict(
            os.environ,
            HOME=str(self.fake_home),
            TMPDIR=str(self.tmpdir),
            SPINLAB_GUI_WORK_ROOT=str(self.gui_work),
            SPINLAB_GUI_QUEUE_DIR=str(self.gui_queue),
            SPINLAB_GUI_LOCK_PATH=str(self.gui_lock),
            SPINLAB_TEST_LOCK_FILE=str(self.machine_lock),
            SPINLAB_CLEANUP_TMPDIR=str(self.tmpdir),
            SPINLAB_CLEANUP_LOCK_PATH=str(self.cleanup_lock),
            SPINLAB_CLEANUP_APP_SUPPORT_DIR=str(self.app_support),
        )
        env.update(extra)
        return env

    def _cli_args(self, mode: str, *extra: str) -> list[str]:
        return [
            sys.executable,
            str(REPO / "scripts" / "cleanup_test_artifacts.py"),
            mode,
            "--json",
            "--tmpdir", str(self.tmpdir),
            "--gui-work-root", str(self.gui_work),
            "--gui-queue-dir", str(self.gui_queue),
            "--gui-lock-path", str(self.gui_lock),
            "--machine-lock-path", str(self.machine_lock),
            "--cleanup-lock-path", str(self.cleanup_lock),
            "--app-support-dir", str(self.app_support),
            *extra,
        ]

    def _scan(self, marked_only: bool = False, min_age_hours: float = 24.0):
        return cta.scan_inventory(
            tmpdir=self.tmpdir,
            gui_work_root=self.gui_work,
            gui_queue_dir=self.gui_queue,
            gui_lock_path=self.gui_lock,
            machine_lock_path=self.machine_lock,
            marked_only=marked_only,
            min_age_hours=min_age_hours,
            app_support_dir=self.app_support,
        )

    def _clean(
        self,
        marked_only: bool = False,
        min_age_hours: float = 24.0,
        max_remove=None,
        before_delete_hook=None,
        remover=None,
    ):
        kwargs = dict(
            tmpdir=self.tmpdir,
            gui_work_root=self.gui_work,
            gui_queue_dir=self.gui_queue,
            gui_lock_path=self.gui_lock,
            machine_lock_path=self.machine_lock,
            cleanup_lock_path=self.cleanup_lock,
            marked_only=marked_only,
            min_age_hours=min_age_hours,
            max_remove=max_remove,
            app_support_dir=self.app_support,
            before_delete_hook=before_delete_hook,
        )
        if remover is not None:
            kwargs["remover"] = remover
        return cta.execute_clean(**kwargs)

    def _make_marked_dir(
        self,
        parent: Path,
        name: str,
        kind: str,
        pid: int = DEAD_PID,
        pgid=None,
        payload: bytes = b"hello",
        age_hours: float = 48.0,
    ) -> Path:
        d = parent / name
        d.mkdir(parents=True)
        (d / "data.txt").write_bytes(payload)
        cta.write_artifact_marker(d, kind, pid=pid, pgid=pgid)
        if age_hours is not None:
            _age_tree(d, age_hours)
        return d

    def _make_gui_work(
        self,
        name: str,
        with_marker: bool = True,
        payload: bytes = b"ws",
        age_hours: float = 48.0,
    ) -> Path:
        d = self.gui_work / name
        d.mkdir(parents=True)
        (d / "fixture.txt").write_bytes(payload)
        if with_marker:
            (d / cta.GUI_WORK_MARKER_NAME).write_text(cta.GUI_WORK_MARKER_VALUE, encoding="utf-8")
        if age_hours is not None:
            _age_tree(d, age_hours)
        return d

    def test_status_and_dry_run_are_read_only(self) -> None:
        target = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-abc123", "parallel-test-logs")
        for mode in ("status", "dry-run"):
            res = subprocess.run(
                self._cli_args(mode),
                env=self._cli_env(),
                capture_output=True,
                text=True,
                check=True,
            )
            data = json.loads(res.stdout)
            self.assertEqual(data["eligible_count"], 1)
            self.assertTrue(target.exists())
            self.assertFalse(self.cleanup_lock.exists())

    def test_cleans_marked_and_legacy_and_is_idempotent(self) -> None:
        # Marked artifacts (aged > 24h)
        m_logs = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-mark1", "parallel-test-logs")
        m_tmp = self._make_marked_dir(self.tmpdir, "spinlab-tests-0-mark1", "parallel-test-tmp")
        m_wd = self._make_marked_dir(self.tmpdir / "spinlab-test-watchdog", "run-20260101T000000Z-999999-m1", "watchdog-run")
        m_gui = self._make_gui_work("pr123", with_marker=True)

        # Legacy provable artifacts (aged > 24h, no unknown/sentinel entries)
        l_logs = self.tmpdir / "spinlab-test-logs-leg1"
        l_logs.mkdir()
        (l_logs / "chunk0.log").write_bytes(b"log0")
        (l_logs / "chunk01.log").write_bytes(b"log1")
        _age_tree(l_logs, 48.0)

        l_tmp = self.tmpdir / "spinlab-tests-2-leg1"
        wd_sub = l_tmp / "spinlab-test-watchdog" / "run-20260101T000000Z-999999-sub1"
        wd_sub.mkdir(parents=True)
        (wd_sub / "metadata.json").write_text(json.dumps({"artifact_dir": "x", "output_log": "y"}), encoding="utf-8")
        (wd_sub / "output.log").write_bytes(b"ok")
        (l_tmp / "TemporaryDirectory.abc").mkdir()
        _age_tree(l_tmp, 48.0)

        l_wd = self.tmpdir / "spinlab-test-watchdog" / "run-20260101T000000Z-999999-leg1"
        l_wd.mkdir(parents=True)
        (l_wd / "metadata.json").write_text(json.dumps({"artifact_dir": "x", "output_log": "y"}), encoding="utf-8")
        (l_wd / "sample_1234.txt").write_bytes(b"sample")
        _age_tree(l_wd, 48.0)

        rc, report = self._clean()
        self.assertEqual(rc, 0)
        self.assertEqual(report["removed_count"], 7)
        self.assertGreater(report["removed_logical_bytes"], 0)
        self.assertEqual(report["remaining_eligible_count"], 0)
        for p in (m_logs, m_tmp, m_wd, m_gui, l_logs, l_tmp, l_wd):
            self.assertFalse(p.exists(), f"expected removed: {p}")

        # Second clean is idempotent
        rc2, report2 = self._clean()
        self.assertEqual(rc2, 0)
        self.assertEqual(report2["removed_count"], 0)
        self.assertEqual(report2["removed_logical_bytes"], 0)

    def test_recent_artifacts_within_24h_grace_are_preserved(self) -> None:
        # Recent marked artifact (< 24h)
        recent_marked = self._make_marked_dir(
            self.tmpdir, "spinlab-test-logs-recent1", "parallel-test-logs", age_hours=1.0
        )
        # Old directory containing a recently generated diagnostic log file
        old_with_recent_child = self._make_marked_dir(
            self.tmpdir, "spinlab-test-logs-recentchild", "parallel-test-logs", age_hours=72.0
        )
        diag_dir = old_with_recent_child / "diag"
        diag_dir.mkdir()
        (diag_dir / "latest.log").write_bytes(b"fresh diagnostics")
        os.utime(old_with_recent_child, (time.time() - 72 * 3600, time.time() - 72 * 3600))

        rc, report = self._clean()
        self.assertEqual(rc, 0)
        self.assertEqual(report["removed_count"], 0)
        self.assertEqual(report["skipped_reasons"].get("within_grace_period"), 2)
        self.assertTrue(recent_marked.exists())
        self.assertTrue(old_with_recent_child.exists())

    def test_legacy_with_unknown_sentinel_contents_are_preserved(self) -> None:
        # Legacy tmp with watchdog subdir PLUS unknown sentinel file
        tmp_sentinel = self.tmpdir / "spinlab-tests-0-sentinel"
        (tmp_sentinel / "spinlab-test-watchdog").mkdir(parents=True)
        (tmp_sentinel / "sentinel.txt").write_bytes(b"keep me")
        _age_tree(tmp_sentinel, 48.0)

        # Legacy logs with unknown sentinel file
        logs_sentinel = self.tmpdir / "spinlab-test-logs-sentinel"
        logs_sentinel.mkdir()
        (logs_sentinel / "chunk00.log").write_bytes(b"log")
        (logs_sentinel / "sentinel.txt").write_bytes(b"keep me")
        _age_tree(logs_sentinel, 48.0)

        # Legacy watchdog run with unknown sentinel file
        wd_sentinel = self.tmpdir / "spinlab-test-watchdog" / "run-20260101T000000Z-999999-sent1"
        wd_sentinel.mkdir(parents=True)
        (wd_sentinel / "metadata.json").write_text(json.dumps({"artifact_dir": "x", "output_log": "y"}), encoding="utf-8")
        (wd_sentinel / "sentinel.txt").write_bytes(b"keep me")
        _age_tree(wd_sentinel, 48.0)

        rc, report = self._clean()
        self.assertEqual(rc, 0)
        self.assertEqual(report["removed_count"], 0)
        self.assertEqual(report["skipped_reasons"].get("unprovable_legacy_contents"), 3)
        self.assertTrue((tmp_sentinel / "sentinel.txt").exists())
        self.assertTrue((logs_sentinel / "sentinel.txt").exists())
        self.assertTrue((wd_sentinel / "sentinel.txt").exists())

    def test_active_child_with_exited_parent_pid_is_preserved(self) -> None:
        child_pid_file = self.root / "child.pid"
        # Parent starts in a new session (pgid == parent.pid), spawns a real child in that
        # same session/pgid, records child pid, and exits immediately.
        parent_code = (
            "import os, subprocess, sys, pathlib;"
            "p = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(30)']);"
            f"pathlib.Path({str(child_pid_file)!r}).write_text(str(p.pid));"
            "os._exit(0)"
        )
        parent = subprocess.Popen([sys.executable, "-c", parent_code], start_new_session=True)
        parent_pid = parent.pid
        parent.wait(timeout=5)
        self.assertFalse(cta.pid_is_alive(parent_pid), "parent PID should have exited")
        child_pid = int(child_pid_file.read_text(encoding="utf-8").strip())
        self.assertTrue(cta.pid_is_alive(child_pid), "child process should still be running")

        target = self._make_marked_dir(
            self.tmpdir,
            "spinlab-test-logs-activechild",
            "parallel-test-logs",
            pid=parent_pid,
            pgid=parent_pid,
            age_hours=48.0,
        )
        try:
            rc, report = self._clean()
            self.assertEqual(rc, 0)
            self.assertEqual(report["removed_count"], 0)
            self.assertEqual(report["skipped_reasons"].get("owner_pgid_alive"), 1)
            self.assertTrue(target.exists())
        finally:
            try:
                os.killpg(parent_pid, signal.SIGKILL)
            except OSError:
                pass
            for _ in range(50):
                if not cta.pgid_is_alive(parent_pid):
                    break
                time.sleep(0.05)

        # Once the child exits, cleanup succeeds
        rc2, report2 = self._clean()
        self.assertEqual(rc2, 0)
        self.assertEqual(report2["removed_count"], 1)
        self.assertFalse(target.exists())

    def test_preserves_live_pid_and_locked_artifact(self) -> None:
        live_pid_dir = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-livepid", "parallel-test-logs", pid=os.getpid())
        flock_dir = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-locked", "parallel-test-logs", pid=DEAD_PID)
        lock_file = flock_dir / cta.ARTIFACT_LOCK_NAME
        fd = os.open(str(lock_file), os.O_CREAT | os.O_RDWR, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            rc, report = self._clean()
            self.assertEqual(rc, 0)
            self.assertEqual(report["removed_count"], 0)
            self.assertTrue(live_pid_dir.exists())
            self.assertTrue(flock_dir.exists())
            self.assertEqual(report["skipped_reasons"].get("owner_pid_alive"), 1)
            self.assertEqual(report["skipped_reasons"].get("artifact_lock_held"), 1)
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)

    def test_preserves_legacy_when_machine_lock_held_or_ambiguous(self) -> None:
        l_logs = self.tmpdir / "spinlab-test-logs-legbusy"
        l_logs.mkdir()
        (l_logs / "chunk00.log").write_bytes(b"active")
        _age_tree(l_logs, 48.0)

        fd = os.open(str(self.machine_lock), os.O_CREAT | os.O_RDWR, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            rc, report = self._clean()
            self.assertEqual(rc, 0)
            self.assertEqual(report["removed_count"], 0)
            self.assertTrue(l_logs.exists())
            self.assertEqual(report["skipped_reasons"].get("machine_test_lock_held"), 1)
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)

        # Symlinked machine lock is ambiguous and must fail closed
        self.machine_lock.unlink()
        dummy = self.root / "dummy.lock"
        dummy.write_bytes(b"")
        os.symlink(dummy, self.machine_lock)
        rc2, report2 = self._clean()
        self.assertEqual(rc2, 0)
        self.assertEqual(report2["removed_count"], 0)
        self.assertEqual(report2["skipped_reasons"].get("machine_test_lock_unreadable"), 1)
        self.assertTrue(l_logs.exists())

    def test_incomplete_scan_and_invalid_marker_and_cleanup_lock_symlink_fail_closed(self) -> None:
        # Invalid marker JSON does not fall through to legacy
        bad_marker = self.tmpdir / "spinlab-test-logs-badmarker"
        bad_marker.mkdir()
        (bad_marker / "chunk00.log").write_bytes(b"log")
        (bad_marker / cta.ARTIFACT_MARKER_NAME).write_text("{corrupt", encoding="utf-8")
        _age_tree(bad_marker, 48.0)

        rc, report = self._clean()
        self.assertEqual(rc, 0)
        self.assertEqual(report["removed_count"], 0)
        self.assertEqual(report["skipped_reasons"].get("invalid_artifact_marker"), 1)
        self.assertTrue(bad_marker.exists())

        # Incomplete dir scan skips item
        valid = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-incomp", "parallel-test-logs")
        with mock.patch.object(cta, "dir_stats_nofollow", return_value=(10, False, 0, False)):
            items = self._scan()
            incomp = [i for i in items if i.name == "spinlab-test-logs-incomp"][0]
            self.assertEqual(incomp.category, "skipped_unknown")
            self.assertEqual(incomp.reason, "incomplete_scan")
        self.assertTrue(valid.exists())

        # Symlinked cleanup lock fails closed with lock_error
        if self.cleanup_lock.exists():
            self.cleanup_lock.unlink()
        real_lock = self.root / "real-cleanup.lock"
        real_lock.write_bytes(b"")
        os.symlink(real_lock, self.cleanup_lock)
        rc_lock, report_lock = self._clean()
        self.assertEqual(rc_lock, 1)
        self.assertEqual(report_lock["status"], "lock_error")
        self.assertTrue(valid.exists())

    def test_preserves_gui_work_when_locked_or_queue_active_or_unreadable(self) -> None:
        ws = self._make_gui_work("pr456", with_marker=True)

        # Case 1: GUI validation lock exists
        self.gui_lock.mkdir()
        items = self._scan()
        gui_items = [i for i in items if i.name == "pr456"]
        self.assertEqual(gui_items[0].category, "live")
        self.assertEqual(gui_items[0].reason, "gui_validation_lock_present")
        self.gui_lock.rmdir()

        # Case 2: active queue task
        tasks = self.gui_queue / "tasks"
        tasks.mkdir(parents=True)
        (tasks / "t1.json").write_text(json.dumps({"id": "t1", "status": "pending"}), encoding="utf-8")
        items = self._scan()
        gui_items = [i for i in items if i.name == "pr456"]
        self.assertEqual(gui_items[0].category, "live")
        self.assertEqual(gui_items[0].reason, "gui_queue_task_pending")

        # Case 3: corrupt queue task fails closed
        (tasks / "t1.json").write_text("{bad json", encoding="utf-8")
        items = self._scan()
        gui_items = [i for i in items if i.name == "pr456"]
        self.assertEqual(gui_items[0].category, "skipped_unknown")
        self.assertEqual(gui_items[0].reason, "gui_queue_task_corrupt")
        self.assertTrue(ws.exists())

    def test_concurrent_replacement_is_skipped(self) -> None:
        target = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-race1", "parallel-test-logs")
        backup = self.root / "race1-old"

        def replace_with_new(item: cta.ArtifactItem) -> None:
            if item.name == "spinlab-test-logs-race1":
                os.rename(target, backup)
                new_dir = self._make_marked_dir(
                    self.tmpdir, "spinlab-test-logs-race1", "parallel-test-logs", payload=b"new"
                )
                self.assertTrue(new_dir.exists())

        rc, report = self._clean(before_delete_hook=replace_with_new)
        self.assertEqual(rc, 0)
        self.assertEqual(report["removed_count"], 0)
        self.assertEqual(report["skipped_reasons"].get("changed_during_cleanup"), 1)
        self.assertTrue((target / "data.txt").read_bytes() == b"new")

    def test_symlinks_uppercase_spinlab_com_spinlab_tests_and_unrecognized_are_preserved(self) -> None:
        real_outside = self.root / "outside"
        real_outside.mkdir()
        (real_outside / "keep.txt").write_bytes(b"important")

        top_sym = self.tmpdir / "spinlab-test-logs-symlink1"
        os.symlink(real_outside, top_sym)

        ws_sym = self._make_gui_work("pr789", with_marker=True)
        os.symlink(real_outside / "keep.txt", ws_sym / "link.txt")

        unmarked_ws = self._make_gui_work("v2-rehearsal", with_marker=False)

        broad_tmp = self.tmpdir / "spinlab-v213-library-xyz"
        broad_tmp.mkdir()
        (broad_tmp / "keep.txt").write_bytes(b"legacy")

        upper_tmp = self.tmpdir / "SpinLab_Task5A_src_abc"
        upper_tmp.mkdir()
        (upper_tmp / "fixture.ibw").write_bytes(b"ibw")

        app_sup_entry = self.app_support / "com.spinlab.tests.999999"
        app_sup_entry.mkdir()
        (app_sup_entry / "locks").mkdir()
        _age_tree(app_sup_entry, 48.0)

        unrelated = self.tmpdir / "other-project-dir"
        unrelated.mkdir()

        self.gui_queue.mkdir()
        (self.gui_queue / "state.lock").write_bytes(b"")

        rc, report = self._clean()
        self.assertEqual(rc, 0)
        self.assertEqual(report["removed_count"], 0)
        self.assertTrue(real_outside.exists())
        self.assertTrue(top_sym.is_symlink())
        self.assertTrue(ws_sym.exists())
        self.assertTrue(unmarked_ws.exists())
        self.assertTrue(broad_tmp.exists())
        self.assertTrue(upper_tmp.exists())
        self.assertTrue(app_sup_entry.exists())
        self.assertTrue(unrelated.exists())
        self.assertTrue(self.gui_queue.exists())
        self.assertEqual(report["skipped_reasons"].get("uppercase_spinlab_unverified_owner"), 1)
        self.assertEqual(report["skipped_reasons"].get("managed_by_swift_test_storage_lifecycle"), 1)
        self.assertEqual(report["by_category"].get("preserved_evidence", {}).get("count"), 1)

    def test_partial_failure_is_visible(self) -> None:
        good = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-good1", "parallel-test-logs")
        bad = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-bad1", "parallel-test-logs")

        def flaky_remover(path: Path):
            if path.name == "spinlab-test-logs-bad1":
                return ["data.txt: PermissionError"]
            shutil.rmtree(path)
            return []

        rc, report = self._clean(remover=flaky_remover)
        self.assertEqual(rc, 1)
        self.assertEqual(report["status"], "partial_failure")
        self.assertEqual(report["removed_count"], 1)
        self.assertEqual(report["remaining_eligible_count"], 1)
        self.assertEqual(len(report["errors"]), 1)
        self.assertFalse(good.exists())
        self.assertTrue(bad.exists())

    def test_nonblocking_cleanup_lock(self) -> None:
        target = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-busy1", "parallel-test-logs")
        fd = os.open(str(self.cleanup_lock), os.O_CREAT | os.O_RDWR, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            rc, report = self._clean()
            self.assertEqual(rc, 0)
            self.assertEqual(report["status"], "skipped_busy")
            self.assertEqual(report["skipped_reasons"].get("cleanup_lock_busy"), 1)
            self.assertTrue(target.exists())
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)

    def test_real_producers_write_markers_and_watchdog_cleans_on_success(self) -> None:
        wd_base = self.tmpdir / "spinlab-test-watchdog"
        kept = watchdog.build_artifact_dir(str(wd_base))
        marker = cta.read_artifact_marker(kept)
        self.assertIsNotNone(marker)
        self.assertEqual(marker["kind"], "watchdog-run")
        self.assertEqual(marker["pid"], os.getpid())

        log_dir = self.tmpdir / "spinlab-test-logs-prod1"
        log_dir.mkdir()
        rtp._write_marker(log_dir, "parallel-test-logs")
        p_marker = cta.read_artifact_marker(log_dir)
        self.assertIsNotNone(p_marker)
        self.assertEqual(p_marker["kind"], "parallel-test-logs")

        before = set(wd_base.iterdir())
        res = subprocess.run(
            [
                sys.executable,
                str(REPO / "scripts" / "swift_test_watchdog.py"),
                "--artifact-dir", str(wd_base),
                "--",
                sys.executable, "-c", "pass",
            ],
            env=self._cli_env(),
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertEqual(res.returncode, 0)
        after = set(wd_base.iterdir())
        self.assertEqual(before, after)

    def test_machine_guard_auto_cleanup_hook_is_bounded_marked_only(self) -> None:
        old_marked_1 = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-hook1", "parallel-test-logs", age_hours=48.0)
        old_marked_2 = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-hook2", "parallel-test-logs", age_hours=48.0)
        recent_marked = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-hook3", "parallel-test-logs", age_hours=1.0)
        old_legacy = self.tmpdir / "spinlab-test-logs-hooklegacy"
        old_legacy.mkdir()
        (old_legacy / "chunk00.log").write_bytes(b"legacy")
        _age_tree(old_legacy, 48.0)

        env = self._cli_env(
            SPINLAB_GAME_MODE_CMD="echo off",
            SPINLAB_CLEANUP_MAX_REMOVE="1",
        )
        res = subprocess.run(
            [
                sys.executable,
                str(REPO / "scripts" / "test_machine_guard.py"),
                "--",
                sys.executable, "-c", "print('ok')",
            ],
            env=env,
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertEqual(res.returncode, 0)
        # Bounded: exactly 1 of the 2 old marked dirs removed
        removed_marked = sum(1 for p in (old_marked_1, old_marked_2) if not p.exists())
        self.assertEqual(removed_marked, 1)
        # Recent marked and legacy dirs must survive unattended hook
        self.assertTrue(recent_marked.exists())
        self.assertTrue(old_legacy.exists())

    def test_sanitized_output_omits_private_paths(self) -> None:
        self._make_marked_dir(self.tmpdir, "spinlab-test-logs-san1", "parallel-test-logs")
        res = subprocess.run(
            self._cli_args("dry-run"),
            env=self._cli_env(),
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertNotIn(str(self.root), res.stdout)
        self.assertIn("size_note", res.stdout)


if __name__ == "__main__":
    unittest.main()
