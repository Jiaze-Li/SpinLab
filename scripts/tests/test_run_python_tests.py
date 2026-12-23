"""Tests for scripts/run_python_tests.py: every file runs, and one bad file fails the run."""
import importlib.util
import os
import shutil
import site
import subprocess
import sys
from pathlib import Path

import pytest

SPEC = importlib.util.spec_from_file_location(
    "run_python_tests", Path(__file__).resolve().parents[1] / "run_python_tests.py"
)
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)

PASSING = "def test_ok():\n    pass\n"


@pytest.fixture
def run(tmp_path, monkeypatch, capfd):
    tests = tmp_path / "scripts" / "tests"
    tests.mkdir(parents=True)
    monkeypatch.setattr(mod, "TESTS", tests)
    monkeypatch.setattr(mod, "TIMES_FILE", tmp_path / "times.json")
    monkeypatch.setenv("SPINLAB_PYTHON_TEST_WORKERS", "2")

    def main(files):
        for name, source in files.items():
            (tests / name).write_text(source)
        return mod.main(), capfd.readouterr().out
    return main


def test_every_file_runs_and_skips_are_shown(run):
    status, out = run({
        "test_a.py": PASSING, "test_b.py": PASSING,
        "test_c.py": "import pytest\n@pytest.mark.skip(reason='no browser')\ndef test_x():\n    pass\n",
    })
    assert status == 0
    assert "2 passed, 1 skipped" in out and "no browser" in out


@pytest.mark.parametrize("bad", ["def test_x():\n    assert False\n", "import missing_module\n", "", "import os\nos._exit(3)\n"])
def test_a_failing_broken_empty_or_crashed_file_fails_the_run(run, bad):
    status, out = run({"test_a.py": PASSING, "test_bad.py": bad})
    assert status == 1
    assert "failed files: test_bad.py" in out


def test_no_files_fails(run):
    assert run({})[0] == 1


def test_python_command_needs_intent_and_takes_one_lock(tmp_path):
    scripts = tmp_path / "scripts"
    tests = scripts / "tests"
    tests.mkdir(parents=True)
    for name in ("run_python_tests.py", "run_tests_in_parallel.py", "test_machine_guard.py",
                 "test_files.py", "test_files_reaper.sh"):
        shutil.copy2(Path(mod.__file__).parent / name, scripts / name)
    (tests / "test_fixture.py").write_text(PASSING)
    (tmp_path / ".gitignore").write_text(".build/\n__pycache__/\n")
    env = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "SPINLAB_"))}
    # Isolate runner caches without hiding a user installation of pytest in CI.
    env["PYTHONUSERBASE"] = site.getuserbase()
    env.pop("DIRHELPER_USER_DIR_SUFFIX", None)
    env.update(SPINLAB_TEST_LOCK_FILE=str(tmp_path / ".build/lock"), SPINLAB_GAME_MODE_CMD="echo off",
               HOME=str(tmp_path / ".build/home"))
    for args in (["init", "-q"], ["add", "."], ["commit", "-qm", "base"],
                 ["update-ref", "refs/remotes/origin/main", "HEAD"]):
        subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=test@example.org", *args],
                       cwd=tmp_path, check=True, env=env)

    def launch(*args):
        return subprocess.run([sys.executable, *args], env=env, cwd=tmp_path,
                              capture_output=True, text=True, timeout=30)

    script = "scripts/run_python_tests.py"
    refused = launch(script)
    assert refused.returncode == 2 and "pytest" in refused.stderr
    for prefix in ([], ["scripts/test_machine_guard.py", "--", sys.executable]):
        result = launch(*prefix, script, "--final")
        assert result.returncode == 0, result.stdout + result.stderr
        assert result.stdout.count("[machine-guard] start:") == 1
        assert "1 passed" in result.stdout
