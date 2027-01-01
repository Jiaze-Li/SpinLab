"""The private temporary folder of a test process is always deleted, and nothing else ever is.

Every path given to the deleting script here is inside a throwaway folder that the test made. Never add
a real one (a home folder, a Library, the temporary folder itself), not even to prove it is refused.
"""
from __future__ import annotations

import os
import re
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RUNNER = ROOT / "scripts" / "test_files.py"
REAPER = ROOT / "scripts" / "test_files_reaper.sh"
VARIABLES = ("SPINLAB_TEST_FILES", "TMPDIR", "DIRHELPER_USER_DIR_SUFFIX")
# As a test process of its own, not as a child that shares this one's folder.
FRESH = {k: v for k, v in os.environ.items() if k not in VARIABLES}


def gone(path: Path, seconds: float = 20) -> bool:
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if not path.exists():
            return True
        time.sleep(0.05)
    return False


def start(script: str) -> tuple[subprocess.Popen, Path]:
    """Runs a shell script behind the boundary; its first line of output is its private folder."""
    process = subprocess.Popen([sys.executable, str(RUNNER), "--", "bash", "-c", f'echo "$SPINLAB_TEST_FILES"; {script}'],
                               env=FRESH, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, text=True, start_new_session=True)
    folder = Path(process.stdout.readline().strip())
    assert folder.name.startswith("spinlab-tests."), folder
    return process, folder


def twin(folder: Path) -> Path:
    """The folder of the same name in macOS's per-user cache."""
    return folder.parent.parent / "C" / folder.name if sys.platform == "darwin" else folder


def snapshot(folder: Path) -> dict[str, tuple]:
    found = {}
    for path in [folder, *sorted(folder.rglob("*"))]:
        info = path.lstat()
        content = path.read_bytes() if path.is_file() and not path.is_symlink() else None
        found[str(path)] = (info.st_ino, info.st_mode, info.st_mtime_ns, content)
    return found


class AlwaysDeleted(unittest.TestCase):
    def ends(self, script: str, stop=None) -> None:
        process, folder = start('mkdir "$TMPDIR/d"; echo x > "$TMPDIR/d/f"; echo ready; ' + script)
        self.assertEqual(process.stdout.readline(), "ready\n")
        if stop:
            self.assertTrue((folder / "d/f").exists() and twin(folder).exists())
            stop(process)
        process.wait(30)
        process.stdout.close()
        self.assertTrue(gone(folder) and gone(twin(folder)), folder)

    def test_collision_retries_without_touching_existing_folder(self):
        code = """
import test_files
from unittest.mock import patch
original = test_files.Path.mkdir
attempts = []
def collide(path, *args, **kwargs):
    attempts.append(path)
    if len(attempts) == 1:
        raise FileExistsError()
    return original(path, *args, **kwargs)
with patch.object(test_files.Path, 'mkdir', collide):
    folder = test_files.enter()
    assert folder != attempts[0]
print(folder)
"""
        result = subprocess.run([sys.executable, "-c", code], cwd=RUNNER.parent, env=FRESH,
                                capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        folder = Path(result.stdout.strip())
        self.assertTrue(gone(folder) and gone(twin(folder)))

    def test_private_suffix_cannot_name_a_measurement_batch(self):
        process, folder = start("exit 0")
        process.communicate(timeout=30)
        self.assertEqual(process.returncode, 0)
        self.assertTrue(gone(folder) and gone(twin(folder)), folder)
        self.assertRegex(folder.name, r"^spinlab-tests\.[A-Za-z]+$")

    def test_after_success_and_failure(self):
        self.ends("exit 0")
        self.ends("exit 3")

    def test_after_a_crash_and_a_kill(self):
        self.ends("kill -ABRT $$")
        self.ends("sleep 60", lambda p: os.killpg(p.pid, signal.SIGKILL))
        self.ends("sleep 60", lambda p: p.terminate())

    def test_a_program_left_running_does_not_keep_it(self):
        self.ends("sleep 40 > /dev/null & exit 0")

    def test_files_that_refuse_deletion(self):
        lock = 'chflags uchg "$TMPDIR/d/f"; ' if sys.platform == "darwin" else ""
        self.ends(lock + 'chmod 000 "$TMPDIR/d"')

    def test_a_child_shares_the_folder_and_does_not_delete_it(self):
        process, folder = start(f'"{sys.executable}" "{RUNNER}" -- bash -c \'echo "$SPINLAB_TEST_FILES"\'; sleep 1.5; '
                                '[[ -d "$SPINLAB_TEST_FILES" ]] && echo still here')
        self.assertEqual(process.communicate(timeout=30)[0].splitlines(), [str(folder), "still here"])
        self.assertTrue(gone(folder))


class NothingElseIsTouched(unittest.TestCase):
    def test_neighbours_links_and_another_running_test_stay_as_they_are(self):
        other, others_folder = start('echo mine > "$TMPDIR/file"; echo ready; sleep 60')
        try:
            self.assertEqual(other.stdout.readline(), "ready\n")
            # Throwaway stand-ins for real data, next to the private folders; the second even has such a name.
            with tempfile.TemporaryDirectory(prefix="neighbour.", dir=others_folder.parent) as a, \
                 tempfile.TemporaryDirectory(prefix="spinlab-tests.", dir=others_folder.parent) as b:
                for folder in map(Path, (a, b)):
                    (folder / "library").mkdir()
                    (folder / "library/sample.json").write_text("stand-in for real data")
                watched = [Path(a), Path(b), others_folder]
                before = [snapshot(folder) for folder in watched]
                process, folder = start(f'ln -s "{a}" "$TMPDIR/link"; ln -s "{a}/library/sample.json" "$TMPDIR/file"; '
                                        'chmod 500 "$TMPDIR"; exit 1')
                process.wait(30)
                process.stdout.close()
                self.assertTrue(gone(folder) and gone(twin(folder)))
                self.assertEqual([snapshot(folder) for folder in watched], before)
            self.assertIsNone(other.poll())
        finally:
            os.killpg(other.pid, signal.SIGKILL)
            other.wait(30)
            other.stdout.close()
        self.assertTrue(gone(others_folder))

    def test_the_reaper_refuses_everything_that_is_not_a_private_test_folder(self):
        with tempfile.TemporaryDirectory() as base:
            data = Path(base, "data")
            data.mkdir()
            (data / "sample.json").write_text("stand-in for real data")
            Path(base, "spinlab-tests.LINK0001").symlink_to(data)
            Path(base, "spinlab-tests.FILE0001").write_text("a file")
            good = Path(base, "spinlab-tests.GOOD0001")
            good.mkdir()
            before = snapshot(Path(base))
            for bad in ("data", "spinlab-tests.", "spinlab-tests.LINK0001", "spinlab-tests.LINK0001/", "spinlab-tests.FILE0001",
                        "spinlab-tests.GOOD0001/../data", "spinlab-tests.MISSING1"):
                with self.subTest(bad):
                    # Together with a good folder: one wrong name stops the whole call.
                    result = subprocess.run([str(REAPER), str(good), f"{base}/{bad}"], stdin=subprocess.DEVNULL,
                                            capture_output=True, text=True, timeout=30)
                    self.assertEqual(result.returncode, 2, result.stderr)
            time.sleep(0.3)
            self.assertEqual(snapshot(Path(base)), before)

    def test_the_parts_know_nothing_of_the_app(self):
        package = (ROOT / "Package.swift").read_text()
        block = re.search(r'\.target\(\s*name: "TestFilesBoundary",(.*?)\n        \)', package, re.S)
        self.assertNotIn("dependencies", block[1])
        self.assertEqual(len(re.findall(r'^\s*"TestFilesBoundary",?$', package, re.M)), 1, "only the test target may use it")
        for path in (REAPER, RUNNER, ROOT / "Tests/TestFilesBoundary/TestFilesBoundary.c"):
            # No app path, and no way to look for folders other than the ones it is given.
            self.assertNotRegex(path.read_text(), r"Application Support|com\.spinlab|Obsidian|glob\(|scandir|listdir|readdir|opendir", path.name)


class NothingEscapes(unittest.TestCase):
    def test_this_process_is_inside(self):
        self.assertEqual(Path(tempfile.gettempdir()).resolve(), Path(os.environ["SPINLAB_TEST_FILES"]).resolve())

    def test_every_way_to_start_a_python_test_is_inside(self):
        # `python3 -m unittest FILE` and `python3 -m pytest FILE` both load scripts/tests/__init__.py.
        ways = [["-m", "unittest", "scripts/tests/test_test_files.py", "-k", "test_this_process_is_inside"]]
        if subprocess.run([sys.executable, "-c", "import pytest"], capture_output=True).returncode == 0:
            ways.append(["-m", "pytest", "-q", "-p", "no:cacheprovider", "scripts/tests/test_test_files.py", "-k", "test_this_process_is_inside"])
        for way in ways:
            result = subprocess.run([sys.executable, *way], cwd=ROOT, env=FRESH, capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_shell_scripts_name_the_place_of_their_temporary_files(self):
        # Apple's mktemp ignores both redirections unless it is given a path.
        listed = subprocess.run(["git", "ls-files", "*.sh"], cwd=ROOT, capture_output=True, text=True, check=True).stdout.split()
        for name in listed:
            text = (ROOT / name).read_text()
            with self.subTest(name):
                calls = [line for line in text.splitlines() if re.search(r"\bmktemp\b", line) and not line.lstrip().startswith("#")]
                self.assertEqual([line for line in calls if "${TMPDIR:-/tmp}/" not in line], [])
                if calls and Path(name).name.startswith("test_"):
                    self.assertIn('/test_files.py" -- bash "$0" "$@"', text)


if __name__ == "__main__":
    unittest.main()
