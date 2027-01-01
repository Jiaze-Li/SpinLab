"""Tests for scripts/run_python_tests.py: every test runs on GitHub or on the Mac, and one bad file fails the run."""
import importlib.util
import json
import os
import re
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
    monkeypatch.setattr(mod, "build_first", lambda tests: True)
    monkeypatch.setenv("SPINLAB_PYTHON_TEST_WORKERS", "2")

    def main(files, part="all", needed=None):
        for name, source in files.items():
            (tests / name).write_text(source)
        default_needed = (list(mod.MOBILE_E2E) if part == "mobile-e2e"
                          else list(mod.MAC_PYTHON) if part == "mac-python"
                          else [*mod.MAC_ONLY, *mod.MAC_PYTHON])
        return mod.main(part, needed=default_needed if needed is None else needed), capfd.readouterr().out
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

LISTED = [*mod.MAC_ONLY, *mod.MOBILE_E2E, *mod.MAC_PYTHON, *mod.ELSEWHERE]
SKIPPED = "import pytest\n@pytest.mark.skip(reason='no browser')\ndef test_x():\n    pass\n"


def stand_ins(tests: Path) -> None:
    """A passing test under every name in the lists."""
    for name in {test.split("::")[0] for test in LISTED}:
        source = "import unittest\ndef test_elsewhere():\n    pass\n"
        for test in [t for t in LISTED if t.startswith(name + "::")]:
            *cls, function = test.split("::")[1:]
            source += (f"class {cls[0]}(unittest.TestCase):\n    def {function}(self):\n        pass\n" if cls
                       else f"def {function}():\n    pass\n")
        (tests / name).write_text(source)


def test_the_lists_name_real_tests():
    for test in LISTED:
        name, *inside = test.split("::")
        source = (mod.TESTS / name).read_text()
        assert all(f"def {part}(" in source or f"class {part}(" in source for part in inside), test


def test_every_test_runs_in_at_least_one_place():
    assert mod.MAC_ONLY == {}
    tests = mod.TESTS
    files = {p.name: p for p in tests.glob("test_*.py")}
    linux = mod.pytest_targets("linux", files, [])
    mobile = mod.pytest_targets("mobile-e2e", files, list(mod.MOBILE_E2E))
    mac_py = mod.pytest_targets("mac-python", files, list(mod.MAC_PYTHON))
    assert set(linux) == set(files)
    left_out = {t.split("scripts/tests/")[1] for targets in linux.values() for t in targets if t.startswith("--deselect=")}
    on_mobile = {str(Path(t).relative_to(tests)) for targets in mobile.values() for t in targets}
    on_mac_py = {str(Path(t).relative_to(tests)) for targets in mac_py.values() for t in targets}
    assert left_out == set(mod.MAC_ONLY) | set(mod.MOBILE_E2E) | set(mod.ELSEWHERE)
    assert set(mod.MOBILE_E2E) <= on_mobile and set(mod.MAC_PYTHON) <= on_mac_py
    workflow = (tests.parents[1] / ".github/workflows/python-suite.yml").read_text()
    assert "--mobile-e2e" in workflow and "--needs-mobile-e2e" in workflow
    assert "--mac-python" in workflow and "--needs-mac-python" in workflow
    # Other jobs run the rest, and a change to what those tests check asks for them before the merge.
    checks = (tests.parent / "delivery_checks").read_text()
    for test in mod.ELSEWHERE:
        assert f'"{Path(test.split("::")[0]).stem.removeprefix("test_")}"' in checks
        assert test.split("::")[0] in (tests.parents[1] / ".github/workflows/controls-contract-guard.yml").read_text()


@pytest.mark.parametrize("changed,mac_py_files,mobile_files", [
    (["Sources/SpinLabApp/Publish/Logic/WebLibraryPublishRun.swift", "scripts/validate_web_library.py",
      "Resources/WebLibraryTemplate/topics.js", "Resources/WebLibraryTemplate/compare.js",
      "docs/PHONE_WRITEBACK_CONTRACT.md"], set(), set()),
    (["Resources/WebLibraryTemplate/app-photos.js"], set(), {"browser_e2e", "note_e2e", "result_e2e"}),
    (["Sources/SpinLabApp/Library/Phone/PhoneNoteApplier.swift"], set(), {"browser_e2e", "note_e2e", "result_e2e"}),
    (["Resources/WebLibraryBackend/functions/api/ops.js"], set(), {"browser_e2e", "note_e2e", "result_e2e"}),
    (["scripts/test_files.py"], {"test_files"}, set()),
    (["scripts/publish_web_library.sh"], {"web_library_publish_guards"}, set()),
    (["scripts/run_python_tests.py"], {"test_files", "web_library_publish_guards"}, {"browser_e2e", "note_e2e", "result_e2e"}),
])
def test_github_mac_runs_only_what_a_changed_file_calls_for(changed, mac_py_files, mobile_files):
    assert mod.needed_on_mac(changed) == []
    needed_mac_py = {Path(test.split("::")[0]).stem.removeprefix("test_") for test in mod.needed_mac_python(changed)}
    needed_mobile = {Path(test.split("::")[0]).stem.removeprefix("test_").removeprefix("mobile_") for test in mod.needed_mobile_e2e(changed)}
    assert needed_mac_py == mac_py_files
    assert needed_mobile == mobile_files


def test_everything_the_phone_tests_load_calls_for_them():
    """Their harnesses, the scripts of the two pages they open, the backend, and the Swift code that picks a phone entry up."""
    root = mod.TESTS.parents[1]
    template = root / "Resources/WebLibraryTemplate"
    pages = "".join((template / page).read_text() for page in ("index.html", "new-sample.html"))
    # Shared with the other pages, which the tests on GitHub cover: topics, comparison and research links.
    shared = {"topics-core.js", "compare.js", "research-link.js"}
    loaded = [f"Resources/WebLibraryTemplate/{name}" for name in re.findall(r'src="\./([\w-]+\.js)', pages) if name not in shared]
    loaded += [f"scripts/tests/{p.name}" for p in mod.TESTS.glob("mobile_*harness.mjs")]
    loaded += [
        "Resources/WebLibraryTemplate/index.html",
        "Resources/WebLibraryTemplate/sw.js",
        "Resources/WebLibraryBackend/functions/api/ops.js",
        "Resources/WebLibraryBackend/migrations/0005_attachment_uploads.sql",
        "scripts/export_static_library.py",
    ]
    loaded += [str(p.relative_to(root)) for p in (root / "Sources/SpinLabApp/Library/Phone").glob("*.swift")]
    assert len(loaded) > 15
    assert [path for path in loaded if not mod.PHONE.search(path)] == []


def test_the_backend_lives_in_the_repo():
    root = mod.TESTS.parents[1]
    backend = root / "Resources" / "WebLibraryBackend"
    assert (backend / "functions").is_dir()
    assert (backend / "migrations").is_dir()
    assert (backend / "tests").is_dir()
    assert not (backend / "wrangler.toml").exists()
    assert not (mod.TESTS / "web_library_repo.py").exists()


def test_needs_mobile_e2e_uses_explicit_base_without_origin_main(tmp_path):
    script = Path(mod.__file__).resolve()
    git = ["git", "-c", "user.name=Fixture", "-c", "user.email=test@example.org"]
    subprocess.run([*git, "init", "-q"], cwd=tmp_path, check=True)
    (tmp_path / "notes.txt").write_text("base\n")
    subprocess.run([*git, "add", "notes.txt"], cwd=tmp_path, check=True)
    subprocess.run([*git, "commit", "-qm", "base"], cwd=tmp_path, check=True)
    # Unrelated change
    (tmp_path / "notes.txt").write_text("updated\n")
    subprocess.run([*git, "add", "notes.txt"], cwd=tmp_path, check=True)
    subprocess.run([*git, "commit", "-qm", "unrelated"], cwd=tmp_path, check=True)
    res_false = subprocess.run([sys.executable, str(script), "--needs-mobile-e2e", "--base", "HEAD^1"],
                               cwd=tmp_path, capture_output=True, text=True, check=True)
    assert res_false.stdout.strip() == "false"
    # Phone/backend change
    (tmp_path / "Resources/WebLibraryBackend/functions/api").mkdir(parents=True)
    (tmp_path / "Resources/WebLibraryBackend/functions/api/ops.js").write_text("// changed\n")
    subprocess.run([*git, "add", "Resources/WebLibraryBackend/functions/api/ops.js"], cwd=tmp_path, check=True)
    subprocess.run([*git, "commit", "-qm", "backend"], cwd=tmp_path, check=True)
    res_true = subprocess.run([sys.executable, str(script), "--needs-mobile-e2e", "--base", "HEAD^1"],
                              cwd=tmp_path, capture_output=True, text=True, check=True)
    assert res_true.stdout.strip() == "true"


def test_the_two_parts_run_every_test_between_them(run, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    stand_ins(mod.TESTS)
    status, linux = run({"test_a.py": PASSING}, "linux")
    assert status == 0, linux
    files = len(list(mod.TESTS.glob("test_*.py")))
    left_out = [*mod.MAC_ONLY, *mod.MOBILE_E2E, *mod.ELSEWHERE]
    assert f"{len(left_out)} deselected, {files + len(mod.MAC_PYTHON) - 1} passed" in linux
    assert all(test in linux for test in left_out)  # the log says what is left to others
    status, mobile = run({}, "mobile-e2e")
    assert status == 0, mobile
    assert "3 passed" in mobile and "test_a.py" not in mobile and "GitHub part" not in mobile
    status, mac_py = run({}, "mac-python")
    assert status == 0, mac_py
    assert "2 passed" in mac_py and "test_a.py" not in mac_py and "GitHub part" not in mac_py


def test_swiftpm_tests_never_overlap_on_the_mac(run, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("SPINLAB_PYTHON_TEST_WORKERS", "4")
    monkeypatch.setenv("SPINLAB_SKIP_BUILD", "1")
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
    status, out = run({}, "mobile-e2e")
    assert status == 0, out
    assert overlaps == [0] * 3


def test_every_file_that_runs_swift_in_the_checkout_is_listed():
    used = {p.name for p in mod.TESTS.glob("test_*.py") if '["swift", "build"' in p.read_text()}
    for harness in mod.TESTS.glob("*.mjs"):
        if "cwd: repoRoot" in harness.read_text() and "'swift'" in harness.read_text():
            used |= {p.name for p in mod.TESTS.glob("test_*.py") if harness.name in p.read_text()}
    assert used - {"test_delivery_checks.py", "test_run_python_tests.py"} == mod.SWIFTPM


RENAMED = "def test_mobile_phase1_renamed():\n    pass\n"


@pytest.mark.parametrize("part,name,source,why", [
    ("linux", "test_mobile_browser_e2e.py", RENAMED, "MAC_ONLY, MOBILE_E2E and ELSEWHERE name 1 of its tests, pytest found 0"),
    ("mobile-e2e", "test_mobile_browser_e2e.py", RENAMED, "failed files: test_mobile_browser_e2e.py"),
    ("linux", "test_a.py", SKIPPED, "skipped here"),
    ("mac-python", "test_test_files.py", SKIPPED, "skipped here"),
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
    for name in ("run_python_tests.py", "run_tests_in_parallel.py", "test_failure_record.py", "test_machine_guard.py",
                 "delivery_evidence.py", "test_files.py", "test_files_reaper.sh", "cloud_full_run.py", "ci_mac.py"):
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
    (tools / "swift").write_text('#!/bin/sh\necho "swift $*"\n[ ! -e "$HOME/build-fails" ]\n')
    (tools / "swift").chmod(0o755)
    env["PATH"] = str(tools) + os.pathsep + env["PATH"]

    def launch(*args):
        return subprocess.run([sys.executable, *args], env=env, cwd=tmp_path,
                              capture_output=True, text=True, timeout=30)

    def commit(change=None):
        """The files as main, or with ``change`` a commit after main that adds this file."""
        steps = [["init", "-q"], ["add", "."], ["commit", "-qm", "base"], ["update-ref", "refs/remotes/origin/main", "HEAD"]]
        if change:
            (tmp_path / change).parent.mkdir(parents=True, exist_ok=True)
            (tmp_path / change).write_text("changed")
            steps = [["add", "."], ["commit", "-qm", "change"]]
        for args in steps:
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
    nothing = launch(script, "--final")
    assert nothing.returncode == 0 and "nothing in this change needs Jack's Mac" in nothing.stdout
    assert "[machine-guard]" not in nothing.stdout  # it does not even wait for the Mac
    commit("Resources/WebLibraryTemplate/photo-upload.js")
    phone_nothing = launch(script, "--final")
    assert phone_nothing.returncode == 0 and "nothing in this change needs Jack's Mac" in phone_nothing.stdout
    commit("scripts/publish_web_library.sh")
    mac_py_nothing = launch(script, "--final")
    assert mac_py_nothing.returncode == 0 and "nothing in this change needs Jack's Mac" in mac_py_nothing.stdout
    assert "[machine-guard]" not in mac_py_nothing.stdout


def test_a_session_without_swift_names_what_still_needs_jacks_mac(monkeypatch):
    import delivery_evidence
    import test_machine_guard as guard
    monkeypatch.setattr(guard, "candidate", lambda: "a" * 40)
    monkeypatch.setattr(delivery_evidence, "require_ready_review", lambda head: 7)
    monkeypatch.setattr(delivery_evidence, "require_linux_python", lambda head: None)
    monkeypatch.setattr("run_python_tests.needed_on_mac", lambda changed: ["test_test_files.py"])
    monkeypatch.setattr(guard.shutil, "which", lambda name: None)
    monkeypatch.chdir(mod.TESTS.parents[1])
    with pytest.raises(ValueError) as stopped:
        guard.run_suite("python", ["--final"])
    assert "NOT VERIFIED" in str(stopped.value)
    assert "test_test_files.py" in str(stopped.value)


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
