#!/usr/bin/env python3
"""Isolated fixture tests for scripts/cleanup_test_artifacts.py and producer hooks."""
from __future__ import annotations

import fcntl
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "scripts"))

import cleanup_test_artifacts as cta  # noqa: E402
import run_tests_in_parallel as rtp  # noqa: E402
import swift_test_watchdog as watchdog  # noqa: E402


DEAD_PID = 999999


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
        self.tmpdir.mkdir()
        self.gui_work.mkdir()

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _scan(self, marked_only: bool = False):
        return cta.scan_inventory(
            tmpdir=self.tmpdir,
            gui_work_root=self.gui_work,
            gui_queue_dir=self.gui_queue,
            gui_lock_path=self.gui_lock,
            machine_lock_path=self.machine_lock,
            marked_only=marked_only,
        )

    def _clean(self, marked_only: bool = False, before_delete_hook=None, remover=None):
        kwargs = dict(
            tmpdir=self.tmpdir,
            gui_work_root=self.gui_work,
            gui_queue_dir=self.gui_queue,
            gui_lock_path=self.gui_lock,
            machine_lock_path=self.machine_lock,
            cleanup_lock_path=self.cleanup_lock,
            marked_only=marked_only,
            before_delete_hook=before_delete_hook,
        )
        if remover is not None:
            kwargs["remover"] = remover
        return cta.execute_clean(**kwargs)

    def _make_marked_dir(self, parent: Path, name: str, kind: str, pid: int = DEAD_PID, payload: bytes = b"hello") -> Path:
        d = parent / name
        d.mkdir(parents=True)
        (d / "data.txt").write_bytes(payload)
        cta.write_artifact_marker(d, kind, pid=pid)
        return d

    def _make_gui_work(self, name: str, with_marker: bool = True, payload: bytes = b"ws") -> Path:
        d = self.gui_work / name
        d.mkdir(parents=True)
        (d / "fixture.txt").write_bytes(payload)
        if with_marker:
            (d / cta.GUI_WORK_MARKER_NAME).write_text(cta.GUI_WORK_MARKER_VALUE, encoding="utf-8")
        return d

    def test_status_and_dry_run_are_read_only(self) -> None:
        target = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-abc123", "parallel-test-logs")
        for mode in ("status", "dry-run"):
            res = subprocess.run(
                [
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
                ],
                capture_output=True,
                text=True,
                check=True,
            )
            data = json.loads(res.stdout)
            self.assertEqual(data["eligible_count"], 1)
            self.assertTrue(target.exists())
            self.assertFalse(self.cleanup_lock.exists())

    def test_cleans_marked_and_legacy_and_is_idempotent(self) -> None:
        # Marked artifacts
        m_logs = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-mark1", "parallel-test-logs")
        m_tmp = self._make_marked_dir(self.tmpdir, "spinlab-tests-0-mark1", "parallel-test-tmp")
        m_wd = self._make_marked_dir(self.tmpdir / "spinlab-test-watchdog", "run-20260101T000000Z-999999-m1", "watchdog-run")
        m_gui = self._make_gui_work("pr123", with_marker=True)

        # Legacy provable artifacts
        l_logs = self.tmpdir / "spinlab-test-logs-leg1"
        l_logs.mkdir()
        (l_logs / "chunk0.log").write_bytes(b"log0")
        (l_logs / "chunk01.log").write_bytes(b"log1")

        l_tmp = self.tmpdir / "spinlab-tests-2-leg1"
        (l_tmp / "spinlab-test-watchdog").mkdir(parents=True)
        (l_tmp / "TemporaryDirectory.abc").mkdir()

        l_wd = self.tmpdir / "spinlab-test-watchdog" / "run-20260101T000000Z-999999-leg1"
        l_wd.mkdir(parents=True)
        (l_wd / "metadata.json").write_text(json.dumps({"artifact_dir": "x", "output_log": "y"}), encoding="utf-8")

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

    def test_preserves_legacy_when_machine_lock_held(self) -> None:
        l_logs = self.tmpdir / "spinlab-test-logs-legbusy"
        l_logs.mkdir()
        (l_logs / "chunk00.log").write_bytes(b"active")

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
                new_dir = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-race1", "parallel-test-logs", payload=b"new")
                self.assertTrue(new_dir.exists())

        rc, report = self._clean(before_delete_hook=replace_with_new)
        self.assertEqual(rc, 0)
        self.assertEqual(report["removed_count"], 0)
        self.assertEqual(report["skipped_reasons"].get("changed_during_cleanup"), 1)
        self.assertTrue((target / "data.txt").read_bytes() == b"new")

    def test_symlinks_and_unrecognized_paths_are_preserved(self) -> None:
        real_outside = self.root / "outside"
        real_outside.mkdir()
        (real_outside / "keep.txt").write_bytes(b"important")

        # Top-level symlink matching producer pattern
        top_sym = self.tmpdir / "spinlab-test-logs-symlink1"
        os.symlink(real_outside, top_sym)

        # Nested symlink inside GUI work dir
        ws_sym = self._make_gui_work("pr789", with_marker=True)
        os.symlink(real_outside / "keep.txt", ws_sym / "link.txt")

        # Unmarked GUI work dir
        unmarked_ws = self._make_gui_work("v2-rehearsal", with_marker=False)

        # Arbitrary spinlab-* temp dir (broad prefix only)
        broad_tmp = self.tmpdir / "spinlab-v213-library-xyz"
        broad_tmp.mkdir()
        (broad_tmp / "keep.txt").write_bytes(b"legacy")

        # Unrelated directory
        unrelated = self.tmpdir / "other-project-dir"
        unrelated.mkdir()

        # Queue evidence
        self.gui_queue.mkdir()
        (self.gui_queue / "state.lock").write_bytes(b"")

        rc, report = self._clean()
        self.assertEqual(rc, 0)
        self.assertEqual(report["removed_count"], 0)
        self.assertTrue(real_outside.exists())
        self.assertTrue((real_outside / "keep.txt").exists())
        self.assertTrue(top_sym.is_symlink())
        self.assertTrue(ws_sym.exists())
        self.assertTrue(unmarked_ws.exists())
        self.assertTrue(broad_tmp.exists())
        self.assertTrue(unrelated.exists())
        self.assertTrue(self.gui_queue.exists())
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
        # Watchdog writes marker and keeps on --keep-artifacts
        kept = watchdog.build_artifact_dir(str(wd_base))
        marker = cta.read_artifact_marker(kept)
        self.assertIsNotNone(marker)
        self.assertEqual(marker["kind"], "watchdog-run")
        self.assertEqual(marker["pid"], os.getpid())

        # Parallel runner helper writes marker
        log_dir = self.tmpdir / "spinlab-test-logs-prod1"
        log_dir.mkdir()
        rtp._write_marker(log_dir, "parallel-test-logs")
        p_marker = cta.read_artifact_marker(log_dir)
        self.assertIsNotNone(p_marker)
        self.assertEqual(p_marker["kind"], "parallel-test-logs")

        # Watchdog removes artifact dir on exit 0 without --keep-artifacts
        before = set(wd_base.iterdir())
        res = subprocess.run(
            [
                sys.executable,
                str(REPO / "scripts" / "swift_test_watchdog.py"),
                "--artifact-dir", str(wd_base),
                "--",
                sys.executable, "-c", "pass",
            ],
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertEqual(res.returncode, 0)
        after = set(wd_base.iterdir())
        self.assertEqual(before, after)

    def test_machine_guard_auto_cleanup_hook_runs(self) -> None:
        target = self._make_marked_dir(self.tmpdir, "spinlab-test-logs-hook1", "parallel-test-logs")
        fake_home = self.root / "fake-home"
        fake_home.mkdir()
        env = dict(
            os.environ,
            HOME=str(fake_home),
            SPINLAB_GAME_MODE_CMD="echo off",
            SPINLAB_TEST_LOCK_FILE=str(self.machine_lock),
            SPINLAB_CLEANUP_TMPDIR=str(self.tmpdir),
            SPINLAB_CLEANUP_LOCK_PATH=str(self.cleanup_lock),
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
        self.assertFalse(target.exists(), "expected machine-guard auto-cleanup to reclaim abandoned artifact")

    def test_sanitized_output_omits_private_paths(self) -> None:
        self._make_marked_dir(self.tmpdir, "spinlab-test-logs-san1", "parallel-test-logs")
        res = subprocess.run(
            [
                sys.executable,
                str(REPO / "scripts" / "cleanup_test_artifacts.py"),
                "dry-run",
                "--json",
                "--tmpdir", str(self.tmpdir),
                "--gui-work-root", str(self.gui_work),
                "--gui-queue-dir", str(self.gui_queue),
                "--gui-lock-path", str(self.gui_lock),
                "--machine-lock-path", str(self.machine_lock),
                "--cleanup-lock-path", str(self.cleanup_lock),
            ],
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertNotIn(str(self.root), res.stdout)
        self.assertIn("size_note", res.stdout)


if __name__ == "__main__":
    unittest.main()
