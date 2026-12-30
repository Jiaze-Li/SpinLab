import json
import os
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[2]
WATCHDOG = REPO_ROOT / "scripts" / "swift_test_watchdog.py"
sys.path.insert(0, str(REPO_ROOT / "scripts"))
import swift_test_watchdog as wd  # noqa: E402

REAL_POPEN = subprocess.Popen
BUSY_HOLDER = ("import pathlib, sys, time\nend = time.monotonic() + 4\nwhile time.monotonic() < end: pass\n"
               "pathlib.Path(sys.argv[1]).touch()\ntime.sleep(60)")
IDLE_HOLDER = "import time; time.sleep(60)"


def is_pid_alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


class SwiftTestWatchdogTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.tmp_path = Path(self.tmp.name)
        self.artifact_root = self.tmp_path / "artifacts"
        self.artifact_root.mkdir()

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_normal_pass_preserves_output_and_cleans_artifacts(self) -> None:
        cmd = [
            sys.executable,
            str(WATCHDOG),
            "--artifact-dir",
            str(self.artifact_root),
            "--",
            sys.executable,
            "-c",
            "import sys; print('hello-out'); print('hello-err', file=sys.stderr)",
        ]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
        self.assertEqual(res.returncode, 0)
        self.assertIn("hello-out", res.stdout)
        self.assertIn("hello-err", res.stderr)
        self.assertEqual(list(self.artifact_root.iterdir()), [])

    def test_ordinary_failure_preserves_exit_code_and_logs(self) -> None:
        cmd = [
            sys.executable,
            str(WATCHDOG),
            "--artifact-dir",
            str(self.artifact_root),
            "--",
            sys.executable,
            "-c",
            "import sys; print('failing-output'); sys.exit(42)",
        ]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
        self.assertEqual(res.returncode, 42)
        self.assertIn("failing-output", res.stdout)
        runs = list(self.artifact_root.iterdir())
        self.assertEqual(len(runs), 1)
        meta = json.loads((runs[0] / "metadata.json").read_text(encoding="utf-8"))
        self.assertEqual(meta["exit_code"], 42)
        self.assertIn("failing-output", (runs[0] / "output.log").read_text(encoding="utf-8"))

    def test_stuck_child_and_descendant_captures_live_mac_sample_and_cleans_up(self) -> None:
        pid_file = self.tmp_path / "pids.json"
        stuck_script = (
            "import json, subprocess, sys, time\n"
            f"p = subprocess.Popen([{sys.executable!r}, '-c', 'import time; time.sleep(60)'])\n"
            f"open({str(pid_file)!r}, 'w').write(json.dumps({{'parent': __import__('os').getpid(), 'child': p.pid}}))\n"
            "print('◇ Test \"ControlledHangTests/stuckCase\" started.', flush=True)\n"
            "time.sleep(60)\n"
        )
        cmd = [
            sys.executable,
            str(WATCHDOG),
            "--idle-sec",
            "1.5",
            "--build-idle-sec",
            "1.5",
            "--poll-sec",
            "0.2",
            "--term-grace-sec",
            "0.5",
            "--sample-duration-sec",
            "1",
            "--sample-timeout-sec",
            "10",
            "--artifact-dir",
            str(self.artifact_root),
            "--",
            sys.executable,
            "-c",
            stuck_script,
        ]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
        self.assertEqual(res.returncode, 124, msg=res.stderr)
        self.assertIn("artifacts=", res.stderr)

        pids = json.loads(pid_file.read_text(encoding="utf-8"))
        time.sleep(0.2)
        self.assertFalse(is_pid_alive(pids["parent"]), "parent process leaked")
        self.assertFalse(is_pid_alive(pids["child"]), "descendant process leaked")

        runs = list(self.artifact_root.iterdir())
        self.assertEqual(len(runs), 1)
        meta = json.loads((runs[0] / "metadata.json").read_text(encoding="utf-8"))
        self.assertIn("idle_hang_suspected", meta["hang_reason"])
        self.assertEqual(meta["last_started_test"], "ControlledHangTests/stuckCase")
        self.assertIn("ControlledHangTests/stuckCase", meta["in_flight_tests"])
        self.assertTrue(meta["sample_files"], f"expected live macOS sample files, got errors={meta['sample_errors']}")
        for sf in meta["sample_files"]:
            self.assertGreater(Path(sf).stat().st_size, 0)

    def test_sample_failure_still_cleans_up_owned_processes(self) -> None:
        pid_file = self.tmp_path / "pids_sample_fail.json"
        stuck_script = (
            "import json, subprocess, sys, time\n"
            f"p = subprocess.Popen([{sys.executable!r}, '-c', 'import time; time.sleep(60)'])\n"
            f"open({str(pid_file)!r}, 'w').write(json.dumps({{'parent': __import__('os').getpid(), 'child': p.pid}}))\n"
            "time.sleep(60)\n"
        )
        cmd = [
            sys.executable,
            str(WATCHDOG),
            "--idle-sec",
            "1.0",
            "--build-idle-sec",
            "1.0",
            "--poll-sec",
            "0.2",
            "--term-grace-sec",
            "0.5",
            "--sample-cmd",
            "/usr/bin/false",
            "--artifact-dir",
            str(self.artifact_root),
            "--",
            sys.executable,
            "-c",
            stuck_script,
        ]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
        self.assertEqual(res.returncode, 124)

        pids = json.loads(pid_file.read_text(encoding="utf-8"))
        time.sleep(0.2)
        self.assertFalse(is_pid_alive(pids["parent"]))
        self.assertFalse(is_pid_alive(pids["child"]))

        runs = list(self.artifact_root.iterdir())
        meta = json.loads((runs[0] / "metadata.json").read_text(encoding="utf-8"))
        self.assertTrue(meta["sample_errors"], "expected recorded sample_errors")

    def test_quiet_cpu_active_command_is_not_prematurely_killed(self) -> None:
        # Busy-loop for 2.2s with zero output while idle-sec is 1.0s.
        # CPU activity must prevent false hang classification.
        busy_script = (
            "import time\n"
            "end = time.monotonic() + 2.2\n"
            "x = 0\n"
            "while time.monotonic() < end:\n"
            "    x = (x + 1) % 1000003\n"
            "print('done', x)\n"
        )
        cmd = [
            sys.executable,
            str(WATCHDOG),
            "--idle-sec",
            "1.0",
            "--build-idle-sec",
            "1.0",
            "--poll-sec",
            "0.2",
            "--artifact-dir",
            str(self.artifact_root),
            "--",
            sys.executable,
            "-c",
            busy_script,
        ]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
        self.assertEqual(res.returncode, 0, msg=res.stderr)
        self.assertIn("done ", res.stdout)

    def test_sigint_interruption_cleans_up_owned_processes(self) -> None:
        pid_file = self.tmp_path / "pids_sigint.json"
        wait_script = (
            "import json, os, subprocess, sys, time\n"
            f"p = subprocess.Popen([{sys.executable!r}, '-c', 'import time; time.sleep(60)'])\n"
            f"with open({str(pid_file)!r} + '.tmp', 'w') as f: json.dump({{'parent': os.getpid(), 'child': p.pid}}, f)\n"
            f"os.replace({str(pid_file)!r} + '.tmp', {str(pid_file)!r})\n"
            "print('ready', flush=True)\n"
            "time.sleep(60)\n"
        )
        proc = subprocess.Popen(
            [
                sys.executable,
                str(WATCHDOG),
                "--idle-sec",
                "30",
                "--term-grace-sec",
                "0.5",
                "--artifact-dir",
                str(self.artifact_root),
                "--",
                sys.executable,
                "-c",
                wait_script,
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            deadline = time.monotonic() + 10
            while not pid_file.exists() and time.monotonic() < deadline:
                time.sleep(0.05)
            self.assertTrue(pid_file.exists(), "child did not start in time")
            pids = json.loads(pid_file.read_text(encoding="utf-8"))

            proc.send_signal(signal.SIGINT)
            rc = proc.wait(timeout=10)
            self.assertEqual(rc, 128 + signal.SIGINT)
            time.sleep(0.2)
            self.assertFalse(is_pid_alive(pids["parent"]))
            self.assertFalse(is_pid_alive(pids["child"]))
        finally:
            if proc.stdout:
                proc.stdout.close()
            if proc.stderr:
                proc.stderr.close()

    def test_interrupt_while_the_child_starts_is_handled(self) -> None:
        started = []

        def interrupted_start(*args, **kwargs):
            child = REAL_POPEN(*args, **kwargs)
            if kwargs.get("start_new_session"):
                started.append(child.pid)
                os.kill(os.getpid(), signal.SIGINT)
            return child

        args = wd.parse_args([
            "--term-grace-sec", "0.5", "--artifact-dir", str(self.artifact_root), "--", "sleep", "60",
        ])
        before = signal.getsignal(signal.SIGINT)
        with mock.patch.object(wd.subprocess, "Popen", interrupted_start):
            rc = wd.run_watchdog(args)
        self.assertEqual(rc, 128 + signal.SIGINT)
        self.assertEqual(len(started), 1)
        self.assertFalse(is_pid_alive(started[0]))
        self.assertEqual(signal.getsignal(signal.SIGINT), before)

    def test_a_command_that_cannot_start_restores_the_handlers(self) -> None:
        before = signal.getsignal(signal.SIGINT), signal.getsignal(signal.SIGTERM)
        args = wd.parse_args(["--artifact-dir", str(self.artifact_root), "--", str(self.tmp_path / "missing")])
        with self.assertRaises(FileNotFoundError):
            wd.run_watchdog(args)
        self.assertEqual((signal.getsignal(signal.SIGINT), signal.getsignal(signal.SIGTERM)), before)

    def wait_for_swiftpm_lock(self, holder_code: str, command_code: str) -> tuple[int, str, dict]:
        """Runs a stand-in that prints SwiftPM's message and waits while `holder_code` has the lock; then it runs
        `command_code`. All limits are far shorter than the wait."""
        build = self.tmp_path / ".build"
        build.mkdir()
        waiter = (
            "import os, pathlib, time\n"
            f"build = pathlib.Path({str(build)!r})\n"
            "print(f\"Another instance of SwiftPM (PID: 1) is already running using '{build}', \"\n"
            "      \"waiting until that process has finished execution...\", end='', flush=True)\n"
            "while not (build / 'released').exists(): time.sleep(0.05)\n"
            "(build / '.lock').write_text(str(os.getpid()))\n"
        ) + command_code
        holder = subprocess.Popen([sys.executable, "-c", holder_code, str(build / "released")])
        self.addCleanup(holder.wait)
        self.addCleanup(holder.kill)
        (build / ".lock").write_text(str(holder.pid), encoding="utf-8")
        res = subprocess.run(
            [sys.executable, str(WATCHDOG), "--idle-sec", "1", "--build-idle-sec", "1", "--max-sec", "2",
             "--poll-sec", "0.2", "--cpu-active-delta", "0.02", "--term-grace-sec", "0.5", "--sample-cmd", "false",
             "--artifact-dir", str(self.artifact_root), "--", sys.executable, "-c", waiter],
            capture_output=True, text=True, timeout=30)
        self.assertIsNone(holder.poll() if holder_code == IDLE_HOLDER else None, "the holder is not ours to stop")
        runs = list(self.artifact_root.iterdir())
        return res.returncode, res.stdout, json.loads((runs[0] / "metadata.json").read_text()) if runs else {}

    def test_waiting_for_swiftpm_lock_does_not_count_as_a_hang(self) -> None:
        code, out, _ = self.wait_for_swiftpm_lock(BUSY_HOLDER, "print('ran after the wait')\n")
        self.assertEqual(code, 0)
        self.assertIn("ran after the wait", out)

    def test_a_hang_after_the_lock_wait_is_still_caught(self) -> None:
        code, _, meta = self.wait_for_swiftpm_lock(BUSY_HOLDER, "time.sleep(60)\n")
        self.assertEqual(code, wd.EXIT_IDLE_TIMEOUT)
        self.assertIn("idle_hang_suspected", meta["hang_reason"])
        self.assertGreater(meta["lock_wait_sec"], 2)

    def test_a_hung_lock_holder_ends_the_wait_and_is_named(self) -> None:
        code, _, meta = self.wait_for_swiftpm_lock(IDLE_HOLDER, "")
        self.assertEqual(code, wd.EXIT_IDLE_TIMEOUT)
        self.assertIn("swiftpm_lock_holder_idle (PID ", meta["hang_reason"])
        # `ps` cuts a line at 80 characters, and the path of the Python that runs this can take most of them.
        self.assertIn(" -c import time", meta["hang_reason"])

    def test_detect_phase_treats_swift_test_with_swiftc_as_build(self) -> None:
        procs_building = [
            wd.ProcessInfo(pid=100, ppid=1, pgid=100, stat="S", pcpu=0.0, cpu_seconds=0.1, comm="/usr/bin/swift-test"),
            wd.ProcessInfo(pid=101, ppid=100, pgid=100, stat="R", pcpu=90.0, cpu_seconds=2.0, comm="/usr/bin/swiftc"),
        ]
        self.assertEqual(wd.detect_phase(procs_building, saw_test_output=False), "build")

        procs_only_parent = [
            wd.ProcessInfo(pid=100, ppid=1, pgid=100, stat="S", pcpu=0.0, cpu_seconds=0.1, comm="/usr/bin/swift-test"),
        ]
        self.assertEqual(wd.detect_phase(procs_only_parent, saw_test_output=False), "build")

        procs_testing = [
            wd.ProcessInfo(pid=100, ppid=1, pgid=100, stat="S", pcpu=0.0, cpu_seconds=0.1, comm="/usr/bin/swift-test"),
            wd.ProcessInfo(pid=102, ppid=100, pgid=100, stat="S", pcpu=10.0, cpu_seconds=1.0, comm="/tmp/.build/SpinLabPackageTests"),
        ]
        self.assertEqual(wd.detect_phase(procs_testing, saw_test_output=False), "test")
        self.assertEqual(wd.detect_phase(procs_building, saw_test_output=True), "test")

    def test_log_write_failure_cleans_up_owned_processes(self) -> None:
        pid_file = self.tmp_path / "pids_log_fail.json"
        child_script = (
            "import json, subprocess, sys, time\n"
            f"p = subprocess.Popen([{sys.executable!r}, '-c', 'import time; time.sleep(60)'])\n"
            f"open({str(pid_file)!r}, 'w').write(json.dumps({{'parent': __import__('os').getpid(), 'child': p.pid}}))\n"
            "print('emit-line', flush=True)\n"
            "time.sleep(60)\n"
        )
        # Create a directory at output.log before run_watchdog opens it? No, artifact_dir is unique;
        # instead make stdout.buffer.write raise BrokenPipeError via a closed stdout pipe, or
        # test via run_watchdog directly with a failing log_path.
        with tempfile.TemporaryDirectory() as ro_dir:
            ro_path = Path(ro_dir)
            # Launch watchdog with a read-only artifact dir? build_artifact_dir creates a subdir;
            # pass a file as --artifact-dir so build_artifact_dir raises FileExistsError/NotADirectoryError,
            # or monkeypatch log_path open failure by pointing output.log to a directory in run_watchdog.
            not_a_dir = ro_path / "file_not_dir"
            not_a_dir.write_text("x", encoding="utf-8")
            cmd = [
                sys.executable,
                str(WATCHDOG),
                "--artifact-dir",
                str(not_a_dir),
                "--",
                sys.executable,
                "-c",
                child_script,
            ]
            res = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
            self.assertNotEqual(res.returncode, 0)

        # Also test failure AFTER Popen when output.log cannot be opened (pipe/log failure mid-startup).
        args = wd.parse_args([
            "--term-grace-sec", "0.3",
            "--artifact-dir", str(self.artifact_root),
            "--",
            sys.executable, "-c", child_script,
        ])
        orig_build = wd.build_artifact_dir

        def broken_artifact_dir(base_dir: str | None) -> Path:
            d = orig_build(base_dir)
            (d / "output.log").mkdir()  # IsADirectoryError when opening output.log for "wb"!
            return d

        wd.build_artifact_dir = broken_artifact_dir
        try:
            with self.assertRaises(IsADirectoryError):
                wd.run_watchdog(args)
        finally:
            wd.build_artifact_dir = orig_build

        if pid_file.exists():
            pids = json.loads(pid_file.read_text(encoding="utf-8"))
            time.sleep(0.2)
            self.assertFalse(is_pid_alive(pids["parent"]), "parent leaked on log open failure")
            self.assertFalse(is_pid_alive(pids["child"]), "child leaked on log open failure")


class DetachedWriterTests(unittest.TestCase):
    def test_lost_watchdog_and_storage_limits(self):
        # The SwiftPM helper has its own session. ps cannot be relied on in a sandbox.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "probe.c"
            source.write_text(r"""
#include "TestRunGuard.h"
int main(int argc, char **argv) {
    if (argc == 1) {
        // Half-hour disk samples from the incident, in decimal GB.
        double samples[] = {72.3,67.9,59.2,50.7,43.4,35.2,30.2,18,15,12.2,6.2,0.9,0.1};
        for (int i=0; i<13; i++)
            if (unsafe_space(samples[i]*1e9, 0) != (i >= 5)) return 1;
        if (!unsafe_space(49e9, 1) || unsafe_space(50e9, 1)) return 2;
        if (!over_budget(50000,0) || !over_budget(1,5000000000ULL) || over_budget(49999,1)) return 3;
        return 0;
    }
    if (argc == 2) {
        uint64_t entries = 49999, bytes = 0;
        count_files(open(argv[1], O_RDONLY | O_DIRECTORY), 0, &entries, &bytes);
        return 4;
    }
    guard_test_run(argv[1]);
    puts("started"); fflush(stdout);
    for (int i = 0; i < 1200; ++i) {
        FILE *file = fopen(argv[2], "a");
        if (!file) return 2;
        fputc('x', file);
        fclose(file);
        usleep(10000);
    }
    return 1;
}
""")
            probe = root / "probe"
            subprocess.run(["cc", "-pthread", "-I", str(REPO_ROOT / "Tests/TestFilesBoundary"),
                            str(source), "-o", str(probe)], check=True, timeout=30)
            subprocess.run([probe], check=True, timeout=5)
            full = subprocess.run([probe, root], capture_output=True, timeout=5)
            self.assertEqual(full.returncode, 75)
            self.assertIn(b"temporary storage limit", full.stderr)
            for sig in (signal.SIGTERM, signal.SIGKILL):
                ready = root / str(sig)
                command = [sys.executable, "-c", """
import pathlib, subprocess, sys
p = subprocess.Popen(sys.argv[1:3]+[sys.argv[3]+".writes"], start_new_session=True, stdout=subprocess.PIPE,
                     stderr=open(sys.argv[3]+".log", "wb"))
assert p.stdout.readline() == b'started\\n'
pathlib.Path(sys.argv[3]).touch()
sys.exit(p.wait())
""", str(probe), str(root), str(ready)]
                with subprocess.Popen([sys.executable, str(WATCHDOG), "--artifact-dir", tmp, "--",
                                       *command], stderr=subprocess.PIPE) as owner:
                    try:
                        for _ in range(100):
                            if ready.exists() or owner.poll() is not None:
                                break
                            time.sleep(.05)
                        self.assertTrue(ready.exists())
                        writes = ready.with_suffix(".writes")
                        for _ in range(100):
                            if writes.exists() and writes.stat().st_size:
                                break
                            time.sleep(.01)
                        self.assertGreater(writes.stat().st_size, 0)
                        owner.send_signal(sig)
                        _, watchdog_log = owner.communicate(timeout=7)
                        for _ in range(100):
                            err = ready.with_suffix(".log").read_bytes()
                            if err:
                                break
                            time.sleep(.05)
                        self.assertRegex(err, b"watchdog gone|test parent gone")
                        size = writes.stat().st_size
                        time.sleep(.3)
                        self.assertEqual(writes.stat().st_size, size)
                        self.assertNotIn(b"test_helpers_still_active", watchdog_log)
                    finally:
                        if owner.poll() is None:
                            owner.kill()


if __name__ == "__main__":
    unittest.main()
