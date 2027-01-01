#!/usr/bin/env python3
"""Gives a test process one private temporary folder that is deleted when the process exits.

Python tests enter it on import (scripts/tests/__init__.py), Swift tests when the test bundle loads
(Tests/TestFilesBoundary), and script tests by running themselves through this file:

    python3 scripts/test_files.py -- COMMAND [ARGUMENT...]

Everything the process and its children put in the temporary folder lands inside: TMPDIR for most
programs, DIRHELPER_USER_DIR_SUFFIX for Apple's own functions (and Chrome), which ignore TMPDIR.
An atexit handler deletes the folder when the owning process exits normally. A child of a test
process shares its parent's folder and does not delete it.
"""
from __future__ import annotations

import atexit
import os
import re
import secrets
import shutil
import signal
import string
import subprocess
import sys
import tempfile
from pathlib import Path

ENV = "SPINLAB_TEST_FILES"
VARIABLES = (ENV, "TMPDIR", "DIRHELPER_USER_DIR_SUFFIX")
PREFIX = "spinlab-tests."
NAME_RE = re.compile(r"^spinlab-tests\.[A-Za-z0-9_]{6,}$")


def _valid_folder(path: Path) -> bool:
    """Only a real directory owned by this user with a private test-folder name may be deleted."""
    if not path.is_absolute() or ".." in path.parts or not NAME_RE.match(path.name):
        return False
    if path.is_symlink() or not path.is_dir():
        return False
    try:
        return path.stat().st_uid == os.getuid()
    except OSError:
        return False


def _remove_tree(folder: Path) -> None:
    """Remove a private test directory without following symlinks, unlocking read-only/uchg entries if needed."""
    shutil.rmtree(folder, ignore_errors=True)
    if not folder.exists():
        return
    if sys.platform == "darwin":
        subprocess.run(["chflags", "-R", "-P", "nouchg", str(folder)],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    for root, dirs, files in os.walk(folder, topdown=True, followlinks=False):
        root_path = Path(root)
        try:
            if not root_path.is_symlink():
                os.chmod(root_path, 0o700)
        except OSError:
            pass
        for name in dirs:
            d = root_path / name
            try:
                if not d.is_symlink():
                    os.chmod(d, 0o700)
            except OSError:
                pass
        for name in files:
            f = root_path / name
            try:
                if not f.is_symlink():
                    os.chmod(f, 0o600)
            except OSError:
                pass
    if sys.platform == "darwin":
        subprocess.run(["chflags", "-R", "-P", "nouchg", str(folder)],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    shutil.rmtree(folder, ignore_errors=True)


def _cleanup(folders: list[Path]) -> None:
    for folder in folders:
        if not _valid_folder(folder):
            continue
        _remove_tree(folder)
        if folder.exists():
            # macOS lets nobody delete a TemporaryItems folder created by Apple's functions.
            try:
                remaining = [p.name for p in folder.iterdir()]
            except OSError:
                continue
            if remaining == ["TemporaryItems"]:
                continue


def enter() -> Path:
    """Move this process into its private folder. Raises when that is impossible: no folder, no tests."""
    current = os.environ.get(ENV)
    if current and Path(current).is_dir():
        return Path(current)
    if sys.platform == "darwin":
        # The real folders of this user, whatever TMPDIR says: Apple's functions only know these.
        bases = [os.confstr(65537), os.confstr(65538)]  # _CS_DARWIN_USER_TEMP_DIR, _CS_DARWIN_USER_CACHE_DIR
    else:
        bases = [tempfile.gettempdir()]
    # Match the Swift harness. Digits in a random ancestor can look like a batch or a temperature.
    for _ in range(tempfile.TMP_MAX):
        name = PREFIX + "".join(secrets.choice(string.ascii_lowercase) for _ in range(16))
        folders = [Path(base) / name for base in bases]
        folder = folders[0]
        try:
            folder.mkdir(mode=0o700)
            if len(folders) == 2:
                try:
                    folders[1].mkdir(mode=0o700)
                except OSError:
                    folder.rmdir()  # only the empty folder we just created
                    raise
        except FileExistsError:
            continue
        break
    else:
        raise FileExistsError("Cannot allocate a private test folder")
    atexit.register(_cleanup, list(folders))
    os.environ[ENV] = str(folder)
    os.environ["TMPDIR"] = f"{folder}/"
    os.environ["DIRHELPER_USER_DIR_SUFFIX"] = folder.name
    tempfile.tempdir = None  # read TMPDIR again
    if Path(tempfile.gettempdir()).resolve() != folder.resolve():
        raise RuntimeError(f"test files would not go to {folder}")
    return folder


def main() -> int:
    if len(sys.argv) < 3 or sys.argv[1] != "--":
        print("usage: test_files.py -- COMMAND [ARGUMENT...]", file=sys.stderr)
        return 2
    enter()
    child = subprocess.Popen(sys.argv[2:])
    signal.signal(signal.SIGINT, signal.SIG_IGN)  # the terminal sends it to the child as well
    for name in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(name, lambda number, _frame: child.send_signal(number))
    code = child.wait()
    return code if code >= 0 else 128 - code


if __name__ == "__main__":
    sys.exit(main())
