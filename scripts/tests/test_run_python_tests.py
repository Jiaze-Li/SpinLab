"""Tests for scripts/run_python_tests.py: every test runs on GitHub or on the Mac, and one bad file fails the run."""
import importlib.util
import json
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

    def main(files, part="all"):
        for name, source in files.items():
            (tests / name).write_text(source)
        return mod.main(part), capfd.readouterr().out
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


# --- the split between GitHub and the Mac ----------------------------------------------------------

SKIPPED = "import pytest\n@pytest.mark.skip(reason='no browser')\ndef test_x():\n    pass\n"


def stand_ins(tests: Path) -> None:
    """A passing test under every name in the Mac's lists."""
    for name in {test.split("::")[0] for test in [*mod.MAC_ONLY, *mod.ALSO_ON_MAC]}:
        source = "import unittest\ndef test_elsewhere():\n    pass\n"
        for test in [t for t in [*mod.MAC_ONLY, *mod.ALSO_ON_MAC] if t.startswith(name + "::")]:
            *cls, function = test.split("::")[1:]
            source += (f"class {cls[0]}(unittest.TestCase):\n    def {function}(self):\n        pass\n" if cls
                       else f"def {function}():\n    pass\n")
        (tests / name).write_text(source)


def test_the_mac_lists_name_real_tests():
    for test in [*mod.MAC_ONLY, *mod.ALSO_ON_MAC]:
        name, *inside = test.split("::")
        source = (mod.TESTS / name).read_text()
        assert all(f"def {part}(" in source or f"class {part}(" in source for part in inside), test


def test_every_test_runs_in_at_least_one_place():
    tests = mod.TESTS
    files = {p.name: p for p in tests.glob("test_*.py")}
    linux, mac = mod.pytest_targets("linux", files), mod.pytest_targets("mac", files)
    assert set(linux) == set(files)
    left_out = {t.split("scripts/tests/")[1] for targets in linux.values() for t in targets if t.startswith("--deselect=")}
    on_mac = {str(Path(t).relative_to(tests)) for targets in mac.values() for t in targets}
    assert left_out == set(mod.MAC_ONLY) and left_out <= on_mac


def test_the_private_checkout_is_found_from_a_worktree(tmp_path):
    from web_library_repo import web_library_repo
    main, tree, private = tmp_path / "code/SpinLab", tmp_path / "elsewhere/tree", tmp_path / "code/SpinLab-Web-Library"
    main.mkdir(parents=True)
    for args in (["init", "-q"], ["-c", "user.name=F", "-c", "user.email=f@example.org", "commit", "-qm", "x", "--allow-empty"],
                 ["worktree", "add", "-q", str(tree)]):
        subprocess.run(["git", *args], cwd=main, check=True)
    assert not web_library_repo(tree).exists()
    private.mkdir()
    assert web_library_repo(tree).samefile(private) and web_library_repo(main) == private


def test_the_two_parts_run_every_test_between_them(run, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    stand_ins(mod.TESTS)
    status, linux = run({"test_a.py": PASSING}, "linux")
    assert status == 0, linux
    files = len(list(mod.TESTS.glob("test_*.py")))
    assert f"{len(mod.MAC_ONLY)} deselected, {files + len(mod.ALSO_ON_MAC) - 1} passed" in linux
    assert all(test in linux for test in mod.MAC_ONLY)  # the log says what is left to the Mac
    status, mac = run({}, "mac")
    assert status == 0, mac
    assert "test_a.py" not in mac and "GitHub part" not in mac


def test_swiftpm_tests_never_overlap_on_the_mac(run, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("SPINLAB_PYTHON_TEST_WORKERS", "4")
    stand_ins(mod.TESTS)
    real, busy, overlaps = mod.run_file, [], []

    def run_file(targets):
        swift = Path(targets[0].split("::")[0]).name in mod.SWIFTPM
        if swift:
            overlaps.append(len(busy))
            busy.append(1)
        try:
            return real(targets)
        finally:
            if swift:
                busy.pop()

    monkeypatch.setattr(mod, "run_file", run_file)
    status, out = run({}, "mac")
    assert status == 0, out
    assert overlaps == [0] * len(mod.SWIFTPM)


def test_every_file_that_runs_swift_in_the_checkout_is_listed():
    used = {p.name for p in mod.TESTS.glob("test_*.py") if '["swift", "build"' in p.read_text()}
    for harness in mod.TESTS.glob("*.mjs"):
        if "cwd: repoRoot" in harness.read_text() and "'swift'" in harness.read_text():
            used |= {p.name for p in mod.TESTS.glob("test_*.py") if harness.name in p.read_text()}
    assert used - {"test_delivery_checks.py", "test_run_python_tests.py"} == mod.SWIFTPM


RENAMED = "def test_mobile_photo_send_renamed():\n    pass\n"


@pytest.mark.parametrize("part,name,source,why", [
    ("linux", "test_mobile_photo_cloud.py", RENAMED, "MAC_ONLY names 1 of its tests, pytest found 0"),
    ("mac", "test_mobile_photo_cloud.py", RENAMED, "failed files: test_mobile_photo_cloud.py"),
    ("linux", "test_a.py", SKIPPED, "skipped here"),
    ("mac", "test_test_files.py", SKIPPED, "skipped here"),
])
def test_a_skip_or_an_outdated_name_fails_the_part(run, tmp_path, monkeypatch, part, name, source, why):
    monkeypatch.chdir(tmp_path)
    stand_ins(mod.TESTS)
    status, out = run({name: source}, part)
    assert status == 1 and why in out and f"failed files: {name}" in out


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
    tools = tmp_path / ".build/bin"
    tools.mkdir(parents=True)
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
    stand_ins(tests)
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
    review.unlink()
    for prefix in ([], ["scripts/test_machine_guard.py", "--", sys.executable]):
        result = launch(*prefix, script, "--final")
        assert result.returncode == 0, result.stdout + result.stderr
        assert result.stdout.count("[machine-guard] start:") == 1
        assert "Mac part passed" in result.stdout and "test_fixture.py" not in result.stdout


def test_the_mac_part_needs_githubs_result_for_the_same_commit(runner):
    tests, _, commit, launch = runner
    stand_ins(tests)
    (tests / "test_fixture.py").write_text(PASSING)
    commit()
    script = "scripts/run_python_tests.py"
    linux = tests.parents[1] / ".build/home/linux"
    linux.parent.mkdir(parents=True, exist_ok=True)
    for state, says in (("none", "gh workflow run python-suite.yml"), ("skipped", "gh workflow run python-suite.yml"),
                        ("in_progress", "not finished"), ("failure", "did not pass")):
        linux.write_text(state)
        stopped = launch(script, "--final")
        assert stopped.returncode == 2 and says in stopped.stderr and "files running" not in stopped.stdout, state
    # Without GitHub nothing else has run the other tests, so all of them run here.
    alone = launch(script, "--final", "--without-review", "GitHub is down")
    assert alone.returncode == 0 and "whole suite passed" in alone.stdout and "test_fixture.py: 1 passed" in alone.stdout
    # GitHub's own part needs neither a review nor a result.
    github = launch(script, "--linux")
    assert github.returncode == 0 and "GitHub part passed" in github.stdout, github.stdout + github.stderr


def test_a_failure_leaves_bounded_clues(runner, tmp_path):
    tests, _, commit, launch = runner
    broken = "test_other.py"
    (tests / broken).write_text("def test_browser():\n    assert False, 'Chrome exited (code 0) private-sentinel'\n")
    commit()
    script = "scripts/run_python_tests.py"
    build = tmp_path / ".build"
    report = build / "spinlab-python-failure.json"
    first = launch(script, "--final", "--without-review", "GitHub is down")
    assert first.returncode == 1, first.stdout + first.stderr
    original = report.read_bytes()
    failure = json.loads(original)["failed"][broken]
    assert failure["tests"] == ["test_browser"] and failure["chrome_exit"] and failure["load"]
    assert failure["locations"] == [broken + ":2"]
    assert b"private-sentinel" not in original
    assert launch(script, "--diagnostic", "--reason", "under load").returncode == 1
    assert report.read_bytes() == original and (build / "spinlab-python-diagnostic.json").exists()
