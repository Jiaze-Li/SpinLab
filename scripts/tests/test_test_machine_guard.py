"""Tests for scripts/test_machine_guard.py.

Covers:
- Machine-wide flock serialization (second waiter waits, prints holder metadata, then runs).
- Stale lock metadata (dead PID, unlocked file) never blocks.
- Injected Game Mode detection: on -> waits and says so -> off -> starts;
  off -> starts immediately; detection failure -> warns and starts (fail-open).
- gamepolicyd log parser (on/off/paused, exec'd game exit with dead vs live PID).
- SPINLAB_SKIP_MACHINE_GUARD=1 escape hatch.
- nice wrapping (default 10, 0 disables).
- Start/end machine context output and exit code propagation.
"""
from __future__ import annotations

import fcntl
import importlib.util
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "test_machine_guard.py"
SPEC = importlib.util.spec_from_file_location("test_machine_guard", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)


def run_guard(
    args: list[str],
    env_extra: dict[str, str] | None = None,
    timeout: float = 30.0,
) -> subprocess.CompletedProcess[str]:
    env = dict(os.environ)
    env.pop("SPINLAB_SKIP_MACHINE_GUARD", None)
    env.pop("SPINLAB_GAME_MODE_CMD", None)
    env.pop("SPINLAB_TEST_LOCK_FILE", None)
    if env_extra:
        env.update(env_extra)
    return subprocess.run(
        [sys.executable, "-u", str(SCRIPT), *args],
        capture_output=True,
        text=True,
        env=env,
        timeout=timeout,
        check=False,
    )


class ParseGamePolicyLogTests(unittest.TestCase):
    def test_empty_log_is_off(self):
        state, _ = mod.parse_gamepolicyd_log("")
        self.assertEqual(state, "off")

    def test_status_on_then_off(self):
        log = (
            "2026-12-14 16:13:52 Df gamepolicyd: Game mode status is now on.\n"
            "2026-12-14 16:33:28 Df gamepolicyd: Game mode status is now off.\n"
        )
        state, detail = mod.parse_gamepolicyd_log(log)
        self.assertEqual(state, "off")
        self.assertIn("off", detail)

    def test_status_paused_is_off(self):
        log = (
            "2026-12-14 16:13:52 Df gamepolicyd: Game mode status is now on.\n"
            "2026-12-14 16:15:00 Df gamepolicyd: Game mode status is now paused.\n"
        )
        state, detail = mod.parse_gamepolicyd_log(log)
        self.assertEqual(state, "off")
        self.assertIn("paused", detail)

    def test_status_on_without_found_game_is_stale_off(self):
        log = "2026-12-14 16:35:55 Df gamepolicyd: Game mode status is now on.\n"
        state, detail = mod.parse_gamepolicyd_log(log, is_pid_alive=lambda _pid: True)
        self.assertEqual(state, "off")
        self.assertIn("stale", detail)

    def test_found_game_paused_then_on_with_live_pid_is_on(self):
        log = (
            '2026-12-14 16:35:47 Df gamepolicyd: Found game GameProcess(Optional("LeagueofLegends"), pid=21945, euid=501, labelReason=Plist category type)\n'
            "2026-12-14 16:35:47 Df gamepolicyd: Game mode status is now paused.\n"
            "2026-12-14 16:35:55 Df gamepolicyd: Game mode status is now on.\n"
        )
        state, detail = mod.parse_gamepolicyd_log(log, is_pid_alive=lambda pid: pid == 21945)
        self.assertEqual(state, "on")
        self.assertIn("21945", detail)

    def test_found_game_on_with_dead_pid_without_exit_log_is_off(self):
        log = (
            '2026-12-14 16:35:47 Df gamepolicyd: Found game GameProcess(Optional("LeagueofLegends"), pid=21945, euid=501, labelReason=Plist category type)\n'
            "2026-12-14 16:35:55 Df gamepolicyd: Game mode status is now on.\n"
        )
        state, detail = mod.parse_gamepolicyd_log(log, is_pid_alive=lambda _pid: False)
        self.assertEqual(state, "off")
        self.assertIn("21945", detail)

    def test_exec_game_exit_clears_matching_game_even_if_pid_reused(self):
        log = (
            '2026-12-14 16:35:47 Df gamepolicyd: Found game GameProcess(Optional("LeagueofLegends"), pid=21945, euid=501, labelReason=Plist category type)\n'
            "2026-12-14 16:35:55 Df gamepolicyd: Game mode status is now on.\n"
            '2026-12-14 16:53:44 Df gamepolicyd: Exec\'d game process exited (detected via dispatch source): GameProcess(Optional("LeagueofLegends"), pid=21945, euid=501)\n'
        )
        state, detail = mod.parse_gamepolicyd_log(log, is_pid_alive=lambda _pid: True)
        self.assertEqual(state, "off")
        self.assertIn("21945", detail)

    def test_exec_game_exit_for_old_pid_does_not_clear_new_live_game(self):
        log = (
            '2026-12-14 16:35:47 Df gamepolicyd: Found game GameProcess(Optional("LeagueofLegends"), pid=21945, euid=501, labelReason=Plist category type)\n'
            "2026-12-14 16:35:55 Df gamepolicyd: Game mode status is now on.\n"
            '2026-12-14 16:36:00 Df gamepolicyd: Exec\'d game process exited (detected via dispatch source): GameProcess(Optional("OldGame"), pid=11111, euid=501)\n'
        )
        state, detail = mod.parse_gamepolicyd_log(log, is_pid_alive=lambda pid: pid == 21945)
        self.assertEqual(state, "on")
        self.assertIn("21945", detail)


class CandidateTests(unittest.TestCase):
    def test_head_moved_in_queue_never_launches_tests(self):
        with tempfile.TemporaryDirectory() as tmp, \
             mock.patch.dict(os.environ, {"SPINLAB_SKIP_MACHINE_GUARD": "0"}), \
             mock.patch.object(mod, "candidate", return_value="new"), \
             mock.patch.object(mod, "run_child") as child:
            with self.assertRaisesRegex(ValueError, "changed while queued"):
                mod.main(["--lock-file", str(Path(tmp) / "lock"), "--game-mode-cmd", "echo off",
                          "--", "true"], expected="old")
            child.assert_not_called()


class WhereAFullRunCanPassTests(unittest.TestCase):
    """Without Swift, and inside a sandbox, a full run on this machine can only fail (#1027)."""

    def final(self, swift, sandboxed, status=0, args=("--final",)):
        import cloud_full_run

        with mock.patch.object(mod, "candidate", return_value="head"), mock.patch.object(mod, "require_review"), \
             mock.patch.object(mod.shutil, "which", return_value=swift), \
             mock.patch.object(mod, "sandboxed", return_value=sandboxed), \
             mock.patch.object(mod, "main", return_value=status) as here, mock.patch.dict(os.environ), \
             mock.patch.object(mod, "print_record") as self.record, \
             mock.patch.object(cloud_full_run, "SecondQueue", return_value=mock.Mock(look=mock.Mock(return_value=False))), \
             mock.patch.object(cloud_full_run, "run", return_value=0) as github:
            os.environ.pop("SPINLAB_MACHINE_GUARDED", None)
            self.assertEqual(mod.run_suite("swift", list(args)), status)
        return "github" if github.called else "here" if here.called else None

    def test_only_an_unrestricted_mac_does_the_full_run_itself(self):
        for expected, swift, sandboxed in (("here", "/usr/bin/swift", False), ("github", "/usr/bin/swift", True), ("github", None, False)):
            with self.subTest(swift=swift, sandboxed=sandboxed):
                self.assertEqual(self.final(swift, sandboxed), expected)

    def test_a_run_that_github_does_not_know_leaves_a_record(self):
        """Without one, a full run on Jack's Mac and a forgotten one look the same (#1031)."""
        for status in (0, 1):
            self.final("/usr/bin/swift", False, status)
            self.record.assert_called_once_with("full-swift", "head", status, None)
        self.final("/usr/bin/swift", True)
        self.record.assert_not_called()  # GitHub has the run of this commit
        self.final("/usr/bin/swift", True, args=("--final", "--without-review", "one run of #1 and #2"))
        self.record.assert_called_once_with("full-swift", "head", 0, "github")

    @unittest.skipUnless(sys.platform == "darwin", "sandboxes of macOS")
    def test_a_sandbox_is_recognised(self):
        ask = [sys.executable, "-c", f"import sys; sys.path.insert(0, {str(SCRIPT.parent)!r}); import test_machine_guard as m; print(m.sandboxed())"]
        if mod.sandboxed():  # a sandbox cannot start another one
            self.assertNotEqual(subprocess.run(["sandbox-exec", "-p", "(version 1)(allow default)", "true"], capture_output=True).returncode, 0)
            return
        out = subprocess.run(["sandbox-exec", "-p", "(version 1)(allow default)", *ask], capture_output=True, text=True, check=True).stdout
        self.assertEqual(out.strip(), "True")


class SecondQueueTests(unittest.TestCase):
    """A final Swift run that waits for this Mac and for a GitHub Mac (scripts/cloud_full_run.py)."""

    def wait(self, second_queue, game_mode="echo off", busy=False):
        with tempfile.TemporaryDirectory() as tmp, open(Path(tmp) / "lock", "w") as holder, \
             mock.patch.dict(os.environ, {"SPINLAB_SKIP_MACHINE_GUARD": "0"}), \
             mock.patch.object(mod, "candidate", return_value="head"), \
             mock.patch.object(mod, "run_child", return_value=0) as child:
            os.environ.pop("SPINLAB_MACHINE_GUARDED", None)
            if busy:
                fcntl.flock(holder, fcntl.LOCK_EX)
            try:
                return mod.main(["--lock-file", holder.name, "--lock-poll-sec", "0", "--game-mode-poll-sec", "0",
                                 "--game-mode-cmd", game_mode, "--", "true"], expected="head", second_queue=second_queue)
            finally:
                self.started_here = child.called
                fcntl.flock(holder, fcntl.LOCK_UN)
                with open(holder.name) as released:
                    fcntl.flock(released, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_it_stops_waiting_once_the_run_started_elsewhere(self):
        for reason in ({"busy": True}, {"game_mode": "echo on"}):
            queue = mock.Mock()
            queue.poll.side_effect = [False, True]
            with self.subTest(**reason), self.assertRaises(mod.StartedElsewhere):
                self.wait(queue, **reason)
            self.assertFalse(self.started_here)

    def test_a_free_mac_gives_up_the_other_place_before_it_starts(self):
        queue = mock.Mock()
        self.assertEqual(self.wait(queue), 0)
        self.assertTrue(self.started_here)
        self.assertEqual(queue.method_calls, [mock.call.give_up()])


class HeavyTaskTests(unittest.TestCase):
    def test_nested_task_uses_one_lock_and_restores_environment_after_error(self):
        with tempfile.TemporaryDirectory() as td, mock.patch.dict(os.environ):
            lock = Path(td) / "slot"
            os.environ.update(SPINLAB_TEST_LOCK_FILE=str(lock), SPINLAB_GAME_MODE_CMD="echo off",
                              SPINLAB_SKIP_MACHINE_GUARD="0")
            os.environ.pop("SPINLAB_MACHINE_GUARDED", None)
            with mock.patch.object(mod, "acquire_lock", wraps=mod.acquire_lock) as acquire:
                with self.assertRaisesRegex(ValueError, "fixture"):
                    with mod.machine_slot("research-e2e"), mod.machine_slot("browser-pytest"):
                        self.assertEqual(os.environ["SPINLAB_MACHINE_GUARDED"], "1")
                        self.assertEqual(json.loads(lock.read_text())["task"], "research-e2e")
                        raise ValueError("fixture")
                self.assertEqual(acquire.call_count, 1)
            self.assertNotIn("SPINLAB_MACHINE_GUARDED", os.environ)
            with lock.open() as released:
                fcntl.flock(released, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_only_selected_browser_files_take_the_build_lock(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            tests = root / "scripts/tests"
            tests.mkdir(parents=True)
            for name in ("test_machine_guard.py", "test_files.py", "tests/conftest.py"):
                shutil.copy(SCRIPT.parent / name, root / "scripts" / name)
            (tests / "test_fast.py").write_text("def test_fast(): pass")
            (tests / "test_research_topics_page.py").write_text(
                "import os\ndef test_browser(): assert os.environ['SPINLAB_MACHINE_GUARDED'] == '1'")
            lock = root / "build.lock"
            env = dict(os.environ, SPINLAB_TEST_LOCK_FILE=str(lock), SPINLAB_GAME_MODE_CMD="echo off",
                       SPINLAB_SKIP_MACHINE_GUARD="0", SPINLAB_LOCK_POLL_SEC="0.05")
            env.pop("SPINLAB_MACHINE_GUARDED", None)
            command = [sys.executable, "-m", "pytest", "-q", "-s", "scripts/tests"]
            with lock.open("w") as holder:
                fcntl.flock(holder, fcntl.LOCK_EX)
                for flags in (["-k", "fast"], ["--collect-only"]):
                    out = subprocess.check_output(command + flags, cwd=root, env=env, text=True, timeout=15)
                    self.assertNotIn("[machine-guard]", out)
                with subprocess.Popen(command, cwd=root, env=env, text=True, stdout=subprocess.PIPE,
                                      stderr=subprocess.STDOUT) as process:
                    try:
                        import select
                        self.assertTrue(select.select([process.stdout], [], [], 15)[0])
                        first = process.stdout.readline()
                        self.assertIn("waiting for another heavy task", first)
                        fcntl.flock(holder, fcntl.LOCK_UN)
                        out = process.communicate(timeout=15)[0]
                        self.assertEqual(process.returncode, 0, out)
                        self.assertEqual(out.count("[machine-guard] start:"), 1, out)
                        self.assertIn("task=browser-pytest", out)
                    finally:
                        if process.poll() is None:
                            process.kill()


class NiceWrapperTests(unittest.TestCase):
    def test_default_wraps_with_nice(self):
        self.assertEqual(mod.wrap_with_nice(["echo", "hi"], 10), ["nice", "-n", "10", "echo", "hi"])

    def test_zero_disables_nice(self):
        self.assertEqual(mod.wrap_with_nice(["echo", "hi"], 0), ["echo", "hi"])


class InterruptTests(unittest.TestCase):
    def test_interrupt_while_the_child_starts_reaches_the_child(self) -> None:
        real_popen = subprocess.Popen
        started = []

        def interrupted_start(*args, **kwargs):
            child = real_popen(*args, **kwargs)
            started.append(child)
            os.kill(os.getpid(), signal.SIGINT)
            return child

        try:
            with mock.patch.object(mod.subprocess, "Popen", interrupted_start):
                rc = mod.run_child(["sleep", "20"])
            self.assertEqual(rc, -signal.SIGINT)
        finally:
            for child in started:
                if child.poll() is None:
                    child.kill()
                    child.wait()


class GameModeWaitTests(unittest.TestCase):
    def test_game_mode_off_starts_immediately(self):
        with tempfile.TemporaryDirectory() as td:
            lock = Path(td) / "test.lock"
            res = run_guard(
                [
                    "--lock-file", str(lock),
                    "--game-mode-cmd", f"{sys.executable} -c 'print(\"off\")'",
                    "--", sys.executable, "-c", "print('ran-ok')",
                ]
            )
            self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
            self.assertIn("ran-ok", res.stdout)
            self.assertIn("[machine-guard] start:", res.stdout)
            self.assertIn("game_mode=off", res.stdout)
            self.assertIn("[machine-guard] end: exit=0", res.stdout)
            self.assertNotIn("waiting for Game Mode", res.stdout)

    def test_game_mode_on_waits_then_starts_when_off(self):
        with tempfile.TemporaryDirectory() as td:
            lock = Path(td) / "test.lock"
            flag = Path(td) / "gm_state"
            # "on" until the guard has read it once, then "off": no race with a slow start.
            read_state = Path(td) / "read_state.sh"
            read_state.write_text(f'cat "{flag}" 2>/dev/null || echo on\necho off > "{flag}"\n', encoding="utf-8")
            res = run_guard(
                [
                    "--lock-file", str(lock),
                    "--game-mode-poll-sec", "0.1",
                    "--game-mode-cmd", f"sh {read_state}",
                    "--", sys.executable, "-c", "print('ran-after-wait')",
                ]
            )
            self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
            self.assertIn("waiting for Game Mode", res.stdout)
            self.assertIn("ran-after-wait", res.stdout)
            self.assertIn("[machine-guard] end: exit=0", res.stdout)

    def test_detection_failure_fails_open_with_warning(self):
        with tempfile.TemporaryDirectory() as td:
            lock = Path(td) / "test.lock"
            res = run_guard(
                [
                    "--lock-file", str(lock),
                    "--game-mode-cmd", f"{sys.executable} -c 'import sys; sys.exit(2)'",
                    "--", sys.executable, "-c", "print('ran-fail-open')",
                ]
            )
            self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
            self.assertIn("warning: could not detect Game Mode", res.stdout)
            self.assertIn("game_mode=unknown", res.stdout)
            self.assertIn("ran-fail-open", res.stdout)


class LockCoordinationTests(unittest.TestCase):
    def test_stale_lock_metadata_never_blocks(self):
        with tempfile.TemporaryDirectory() as td:
            lock = Path(td) / "test.lock"
            lock.write_text(
                json.dumps({"pid": 999999, "worktree": "dead-wt", "branch": "old"}),
                encoding="utf-8",
            )
            res = run_guard(
                [
                    "--lock-file", str(lock),
                    "--game-mode-cmd", f"{sys.executable} -c 'print(\"off\")'",
                    "--", sys.executable, "-c", "print('ran-stale-ok')",
                ]
            )
            self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
            self.assertIn("ran-stale-ok", res.stdout)
            self.assertNotIn("waiting for another heavy task", res.stdout)

    def test_second_run_waits_for_first_and_prints_holder(self):
        with tempfile.TemporaryDirectory() as td:
            lock = Path(td) / "test.lock"
            events = Path(td) / "events.log"
            gm_cmd = f"{sys.executable} -c 'print(\"off\")'"
            writer_1 = (
                f"import time; open({str(events)!r}, 'a').write('1:start\\n'); "
                f"time.sleep(0.6); open({str(events)!r}, 'a').write('1:end\\n')"
            )
            writer_2 = f"open({str(events)!r}, 'a').write('2:start\\n')"

            p1 = subprocess.Popen(
                [
                    sys.executable, "-u", str(SCRIPT),
                    "--lock-file", str(lock),
                    "--lock-poll-sec", "0.1",
                    "--game-mode-cmd", gm_cmd,
                    "--", sys.executable, "-c", writer_1,
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            time.sleep(0.2)
            p2 = subprocess.Popen(
                [
                    sys.executable, "-u", str(SCRIPT),
                    "--lock-file", str(lock),
                    "--lock-poll-sec", "0.1",
                    "--game-mode-cmd", gm_cmd,
                    "--", sys.executable, "-c", writer_2,
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            out1, err1 = p1.communicate(timeout=15)
            out2, err2 = p2.communicate(timeout=15)
            self.assertEqual(p1.returncode, 0, out1 + err1)
            self.assertEqual(p2.returncode, 0, out2 + err2)
            self.assertIn("waiting for another heavy task", out2)
            self.assertIn(f"pid={p1.pid}", out2)
            lines = events.read_text(encoding="utf-8").splitlines()
            self.assertEqual(lines, ["1:start", "1:end", "2:start"])

    def test_skip_env_var_bypasses_lock_and_game_mode(self):
        with tempfile.TemporaryDirectory() as td:
            lock = Path(td) / "test.lock"
            res = run_guard(
                [
                    "--lock-file", str(lock),
                    "--game-mode-cmd", f"{sys.executable} -c 'print(\"on\")'",
                    "--", sys.executable, "-c", "print('ran-skipped')",
                ],
                env_extra={"SPINLAB_SKIP_MACHINE_GUARD": "1"},
            )
            self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
            self.assertIn("skipped (SPINLAB_SKIP_MACHINE_GUARD=1)", res.stdout)
            self.assertIn("ran-skipped", res.stdout)
            self.assertNotIn("waiting for Game Mode", res.stdout)

    def test_preserves_nonzero_exit_code(self):
        with tempfile.TemporaryDirectory() as td:
            lock = Path(td) / "test.lock"
            res = run_guard(
                [
                    "--lock-file", str(lock),
                    "--game-mode-cmd", f"{sys.executable} -c 'print(\"off\")'",
                    "--", sys.executable, "-c", "import sys; sys.exit(7)",
                ]
            )
            self.assertEqual(res.returncode, 7, res.stdout + res.stderr)
            self.assertIn("[machine-guard] end: exit=7", res.stdout)


if __name__ == "__main__":
    unittest.main()
