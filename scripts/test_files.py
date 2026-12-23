#!/usr/bin/env python3
"""Gives a test process one private temporary folder that is deleted when the process ends.

Python tests enter it on import (scripts/tests/__init__.py), Swift tests when the test bundle loads
(Tests/TestFilesBoundary), and script tests by running themselves through this file:

    python3 scripts/test_files.py -- COMMAND [ARGUMENT...]

Everything the process and its children put in the temporary folder lands inside: TMPDIR for most
programs, DIRHELPER_USER_DIR_SUFFIX for Apple's own functions (and Chrome), which ignore TMPDIR.
scripts/test_files_reaper.sh, a process of its own, deletes it, also after a crash or a kill.
A child of a test process shares its parent's folder.
"""
from __future__ import annotations

import os
import signal
import subprocess
import sys
import tempfile
from pathlib import Path

ENV = "SPINLAB_TEST_FILES"
VARIABLES = (ENV, "TMPDIR", "DIRHELPER_USER_DIR_SUFFIX")
PREFIX = "spinlab-tests."
REAPER = Path(__file__).resolve().parent / "test_files_reaper.sh"
_lifeline: int | None = None  # the reaper waits until this end of its pipe is closed


def enter() -> Path:
    """Move this process into its private folder. Raises when that is impossible: no folder, no tests."""
    global _lifeline
    current = os.environ.get(ENV)
    if current and Path(current).is_dir():
        return Path(current)
    if sys.platform == "darwin":
        # The real folders of this user, whatever TMPDIR says: Apple's functions only know these.
        bases = [os.confstr(65537), os.confstr(65538)]  # _CS_DARWIN_USER_TEMP_DIR, _CS_DARWIN_USER_CACHE_DIR
    else:
        bases = [tempfile.gettempdir()]
    folder = Path(tempfile.mkdtemp(prefix=PREFIX, dir=bases[0]))
    folders = [folder]
    for base in bases[1:]:
        folders.append(Path(base) / folder.name)
        folders[-1].mkdir(mode=0o700)
    reader, writer = os.pipe()
    subprocess.run([str(REAPER), *map(str, folders)], stdin=reader, stdout=subprocess.DEVNULL,
                   start_new_session=True, check=True)
    os.close(reader)
    _lifeline = writer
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
    # Not exec: then every child would hold the lifeline, and one left running would keep the folder.
    child = subprocess.Popen(sys.argv[2:])
    signal.signal(signal.SIGINT, signal.SIG_IGN)  # the terminal sends it to the child as well
    for name in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(name, lambda number, _frame: child.send_signal(number))
    code = child.wait()
    return code if code >= 0 else 128 - code


if __name__ == "__main__":
    sys.exit(main())
