"""Tests for scripts/tests/start_chrome.mjs: a Chrome that does not come up says why."""
import shutil
import subprocess
import time
from pathlib import Path

import pytest

HELPER = Path(__file__).resolve().parent / "start_chrome.mjs"
pytestmark = pytest.mark.skipif(shutil.which("node") is None, reason="NOT RUN: no node")


def start(tmp_path, script, ms):
    """Runs the helper against a stand-in for Chrome (none when `script` is None); returns
    (output, seconds, profile folder)."""
    fake = tmp_path / "chrome"
    if script is not None:
        fake.write_text("#!/bin/sh\nfor a; do case $a in --user-data-dir=*) dir=${a#*=};; esac; done\n" + script)
        fake.chmod(0o755)
    profile = tmp_path / "profile"
    profile.mkdir()
    code = (f"import {{ startChrome }} from {HELPER.as_uri()!r};\n"
            f"try {{ const s = await startChrome({str(fake)!r}, {str(profile)!r}, {ms}); console.log('up', s.wsUrl); s.chrome.kill('SIGKILL'); }}\n"
            "catch (error) { console.log(error.message); }")
    begin = time.monotonic()
    result = subprocess.run(["node", "--input-type=module", "-e", code], capture_output=True, text=True, timeout=30)
    assert result.returncode == 0, result.stderr
    return result.stdout, time.monotonic() - begin, profile


def test_address_of_a_started_chrome(tmp_path):
    out, _, profile = start(tmp_path, 'printf "4321\\n/devtools/browser/abc\\n" > "$dir/DevToolsActivePort"\nexec sleep 20\n', 10000)
    assert out.strip() == "up ws://127.0.0.1:4321/devtools/browser/abc"
    assert profile.is_dir()


def test_a_helper_that_outlives_chrome_does_not_keep_node_waiting(tmp_path):
    out, seconds, _ = start(tmp_path, 'sleep 25 &\nprintf "4321\\n/devtools/browser/abc\\n" > "$dir/DevToolsActivePort"\nexec sleep 20\n', 10000)
    assert out.startswith("up ") and seconds < 15


def test_a_crash_is_reported_at_once_with_its_output(tmp_path):
    out, seconds, profile = start(tmp_path, "echo 'no usable sandbox' >&2\nexit 7\n", 20000)
    assert "exited (code 7, signal null)" in out and "no usable sandbox" in out
    assert seconds < 15 and not profile.exists()


def test_a_slow_start_is_told_apart_from_a_crash(tmp_path):
    # Long enough for the stand-in itself to start and print on a busy Mac; half a second was not.
    out, _, profile = start(tmp_path, "echo 'waiting for the display' >&2\nexec sleep 20\n", 5000)
    assert "was still starting after" in out and "waiting for the display" in out
    assert not profile.exists()


def test_a_missing_browser_is_named(tmp_path):
    out, seconds, _ = start(tmp_path, None, 20000)
    assert "could not be started" in out and "ENOENT" in out
    assert seconds < 15
