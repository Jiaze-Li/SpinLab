"""Tests for scripts/run_python_tests.py: every file runs, and one bad file fails the run."""
import importlib.util
import json
import os
import shutil
import site
import subprocess
import sys
import time
from pathlib import Path

import pytest

SPEC = importlib.util.spec_from_file_location(
    "run_python_tests", Path(__file__).resolve().parents[1] / "run_python_tests.py"
)
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)

sys.path.insert(0, str(Path(__file__).resolve().parent))
import fake_review  # noqa: E402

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


@pytest.mark.parametrize("line", [
    "E   subprocess.TimeoutExpired: Command 'node' timed out after 400 seconds",
    "Error: Runtime.evaluate was not answered in time (load average 117 on 8 cores)",
    "NOT VERIFIED: Chrome did not finish topics.html in 2 tries of 90 s each (load average 307 on 8 cores).",
])
def test_every_wait_that_ran_out_is_recorded_as_a_timeout(line):
    assert mod.failure_context(1, 1.0, line)["timeout"]
    assert not mod.failure_context(1, 1.0, "FAIL: sample list shows no prefix group headers")["timeout"]


def test_no_files_fails(run):
    assert run({})[0] == 1


@pytest.fixture
def runner(tmp_path):
    scripts = tmp_path / "scripts"
    tests = scripts / "tests"
    tests.mkdir(parents=True)
    for name in ("run_python_tests.py", "run_tests_in_parallel.py", "test_machine_guard.py",
                 "delivery_evidence.py", "test_files.py", "test_files_reaper.sh"):
        shutil.copy2(Path(mod.__file__).parent / name, scripts / name)

    (tmp_path / ".gitignore").write_text(".build/\n__pycache__/\n")
    env = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "SPINLAB_"))}
    # Isolate runner caches without hiding a user installation of pytest in CI.
    env["PYTHONUSERBASE"] = site.getuserbase()
    env.pop("DIRHELPER_USER_DIR_SUFFIX", None)
    env.update(SPINLAB_TEST_LOCK_FILE=str(tmp_path / ".build/lock"), SPINLAB_GAME_MODE_CMD="echo off",
               HOME=str(tmp_path / ".build/home"))
    env.pop("PYTEST_ADDOPTS", None)
    env["SPINLAB_CHROME"] = sys.executable  # tool identity only, never launched
    tools = tmp_path / ".build/bin"
    tools.mkdir(parents=True)
    for name in ("node", "openssl"):
        (tools / name).symlink_to(sys.executable)
    fake_review.install(tools)
    env["PATH"] = str(tools) + os.pathsep + env["PATH"]

    def launch(*args):
        return subprocess.run([sys.executable, *args], env=env, cwd=tmp_path,
                              capture_output=True, text=True, timeout=30)

    def commit():
        for args in (["init", "-q"], ["add", "."], ["commit", "-qm", "base"],
                     ["update-ref", "refs/remotes/origin/main", "HEAD"]):
            subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=test@example.org", *args],
                           cwd=tmp_path, check=True, env=env)

    return tests, env, commit, launch


def test_python_command_needs_intent_and_takes_one_lock(runner):
    tests, _, commit, launch = runner
    (tests / "test_fixture.py").write_text(PASSING)
    commit()
    script = "scripts/run_python_tests.py"
    refused = launch(script)
    assert refused.returncode == 2 and "pytest" in refused.stderr
    review = tests.parents[1] / ".build/home/review"
    review.parent.mkdir(parents=True, exist_ok=True)
    review.write_text("draft")
    early = launch(script, "--final")
    assert early.returncode == 2 and "still a Draft" in early.stderr and "files running" not in early.stdout
    review.write_text("offline")
    assert "1 passed" in launch(script, "--final", "--without-review", "GitHub is down").stdout
    review.unlink()
    for prefix in ([], ["scripts/test_machine_guard.py", "--", sys.executable]):
        result = launch(*prefix, script, "--final")
        assert result.returncode == 0, result.stdout + result.stderr
        assert result.stdout.count("[machine-guard] start:") == 1
        assert "1 passed" in result.stdout


def test_final_only_reuses_complete_web_passes_and_preserves_failure(runner, tmp_path):
    tests, _, commit, launch = runner
    web, skipped = "test_publish_research_topics.py", "test_research_topics_page.py"
    installed, broken = "test_web_library_publish_guards.py", "test_other.py"
    (tests / web).write_text(PASSING)
    (tests / skipped).write_text(PASSING + "\nimport pytest\ndef test_skip(): pytest.skip('fixture')\n")
    (tests / broken).write_text(
        "from pathlib import Path\ndef test_browser():\n"
        "    assert Path('.build/repaired').exists(), 'Chrome exited (code 0) private-sentinel'\n")
    (tests / installed).write_text(PASSING)
    commit()
    script = "scripts/run_python_tests.py"
    build = tmp_path / ".build"
    state, report = build / "spinlab-python-run.json", build / "spinlab-python-failure.json"
    first = launch(script, "--final")
    assert first.returncode == 1, first.stdout + first.stderr
    original = state.read_bytes(), report.read_bytes()
    assert json.loads(original[0])["passed"] == {web: 1}
    failure = json.loads(original[1])["failed"][broken]
    assert failure["tests"] == ["test_browser"] and failure["chrome_exit"] and failure["load"]
    assert failure["locations"] == [broken + ":3"]
    assert b"private-sentinel" not in original[1]
    check = launch(script, "--diagnostic", "--reason", "under load")
    assert check.returncode == 1 and "4 of 4 files running" in check.stdout
    assert original == (state.read_bytes(), report.read_bytes())
    (build / "repaired").touch()
    retry = launch(script, "--final")
    assert retry.returncode == 0 and "3 of 4 files running" in retry.stdout, retry.stdout + retry.stderr
    assert f"[python-tests] {installed}: 1 passed" in retry.stdout
    assert "INTERMITTENT" in retry.stdout and "4 passed, 1 skipped" in retry.stdout
    assert not state.exists() and report.read_bytes() == original[1]
    assert "4 of 4 files running" in launch(script, "--final").stdout


def test_resume_requires_same_checkout_tools_and_settings(runner, tmp_path, monkeypatch):
    tests, env, commit, _ = runner
    files = sorted(mod.LOCAL_WEB)
    for name in files:
        (tests / name).write_text(PASSING)
    commit()
    monkeypatch.setattr(mod, "TESTS", tests)
    for key in ("SPINLAB_CHROME", "PATH"):
        monkeypatch.setenv(key, env[key])
    monkeypatch.delenv("PYTEST_ADDOPTS", raising=False)
    monkeypatch.delenv("SPINLAB_RESEARCH_CAPTURES", raising=False)
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=tmp_path, text=True).strip()
    key = mod.snapshot(head, files)
    assert key
    monkeypatch.setenv("SPINLAB_TEST_FILES", "fresh")
    monkeypatch.setenv("TMPDIR", "fresh")
    assert key == mod.snapshot(head, files)
    assert key != mod.snapshot(head, files[:-1])
    assert mod.snapshot("old", files) is None
    with monkeypatch.context() as patch:
        patch.setenv("SPINLAB_RULES_BOOK_DIR", "new")
        assert key != mod.snapshot(head, files)
        patch.setenv("SPINLAB_CHROME", "missing")
        assert mod.snapshot(head, files) is None
    (tests / files[0]).write_text("")
    assert mod.snapshot(head, files) is None


def test_old_credit_for_installed_app_is_rejected(tmp_path):
    app = "test_web_library_publish_guards.py"
    state = tmp_path / "state"
    state.write_text(json.dumps(dict(key="abc", started=time.time(), passed={app: 1}, failed=["test_other.py"])))
    assert not mod.prior_run(state, "abc", [app, "test_other.py"])


def test_invalid_or_expired_record_never_skips_a_file(tmp_path):
    files = sorted(mod.LOCAL_WEB)
    state = tmp_path / "state"
    data = dict(key="abc", passed={files[0]: 4}, failed=files[1:], started=time.time())
    for change in (dict(key="old"), dict(started=time.time() - mod.RESUME_MAX_SEC - 1),
                   dict(started=None), dict(failed=[files[0]]), dict(failed=[]),
                   dict(passed={"unknown": 1}), dict(passed={files[0]: -1})):
        state.write_text(json.dumps({**data, **change}))
        assert not mod.prior_run(state, "abc", files)
    state.write_text("{")
    assert not mod.prior_run(state, "abc", files)


@pytest.mark.parametrize("scenario", ["force", "changed", "skipped", "interrupted"])
def test_resumed_runs_fail_closed(tmp_path, monkeypatch, capfd, scenario):
    tests = tmp_path / "scripts/tests"
    tests.mkdir(parents=True)
    web = sorted(mod.LOCAL_WEB)[0]
    for name in (web, "test_other.py"):
        (tests / name).touch()
    monkeypatch.setattr(mod, "TESTS", tests)
    monkeypatch.setattr(mod, "TIMES_FILE", tmp_path / "times.json")
    monkeypatch.setenv("SPINLAB_TEST_ALL_CHUNKS", "1" if scenario == "force" else "0")
    state = tmp_path / ".build/spinlab-python-run.json"
    mod.save_json(state, dict(key="same", started=time.time(), passed={web: 2}, failed=["test_other.py"]))
    keys = iter(["same", "new" if scenario == "changed" else "same"])
    monkeypatch.setattr(mod, "snapshot", lambda *_: next(keys))
    seen = []

    def run_file(path):
        seen.append(path.name)
        if scenario == "interrupted":
            raise RuntimeError("interrupted")
        return 0, ("1 skipped" if scenario == "skipped" else "1 passed") + " in 1s", 1

    monkeypatch.setattr(mod, "run_file", run_file)
    if scenario == "interrupted":
        with pytest.raises(RuntimeError, match="interrupted"):
            mod.main("head")
        assert not state.exists()
        return
    assert mod.main("head") == (0 if scenario == "force" else 1)
    assert ("test_other.py" in seen) and (web in seen) == (scenario == "force")
    if scenario == "skipped":
        assert "INTERMITTENT" not in capfd.readouterr().out
