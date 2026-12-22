"""Tests for scripts/run_python_tests.py: every file runs, and one bad file fails the run."""
import importlib.util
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
