"""Exercise the installed provider contract on real, isolated Git histories."""
import json
import os
from pathlib import Path
import subprocess

import pytest

PROVIDER = Path(__file__).resolve().parents[1] / "delivery_checks"
FULL = ["./scripts/run_full_tests.sh", "--final"]


def git(*args):
    subprocess.run(["git", *args], check=True)


@pytest.fixture
def history(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    git("init", "-q")
    git("config", "user.name", "Fixture")
    git("config", "user.email", "test@example.org")
    Path("Sources").mkdir()
    Path("Sources/App.swift").write_text('let paths = ["runtime.md", "used.yml", "check_used.py", "scripts/publish_research_topics.py"]')
    git("add", "Sources")
    git("commit", "-qm", "base")
    git("update-ref", "refs/remotes/origin/main", "HEAD")

    def change(files):
        for path, contents in files.items():
            Path(path).parent.mkdir(parents=True, exist_ok=True)
            Path(path).write_text(contents)
            git("add", path)
        git("commit", "-qm", "change")
        return json.loads(subprocess.check_output([PROVIDER]))
    return change


@pytest.mark.parametrize("path,full", [
    ("Sources/Logic.swift", True), ("Package.swift", True),
    ("docs/runtime.md", True), ("docs/guide.md", False),
    ("Tests/Support/Helpers.swift", True), ("scripts/run_full_tests.sh", True),
    ("scripts/tests/test_guard.py", False), ("unknown", True),
    ("scripts/gui_validation/README.md", False), ("scripts/runtime.md", True),
    # Workflows and check scripts need the full run only when Swift code names them.
    (".github/workflows/used.yml", True), (".github/workflows/other.yml", False),
    ("scripts/check_used.py", True), ("scripts/check_other.py", False),
    ("Resources/README.md", True), ("Tests/README.md", True),
    ("scripts/ci_needs_build.sh", False), ("scripts/research_e2e_pages.mjs", False),
    ("scripts/publish_research_topics.py", True), ("scripts/test_machine_guard.py", True),
])
def test_scope(history, path, full):
    assert (FULL in history({path: "change"})) == full


def required(checks):
    return {c["id"]: c["argv"] for c in checks if isinstance(c, dict) and c["required"]}


def test_mixed(history):
    guard = ["python3", "scripts/test_machine_guard.py", "--"]
    assert guard + ["swift", "test", "--filter", "ExampleTests"] in history({
        "Tests/ExampleTests.swift": "struct ExampleTests {}"})
    assert guard + ["swift", "build", "--build-tests"] in history({"scripts/tests/test_mobile_build.py": "test"})
    checks = history({"Sources/App.swift": "changed", "Resources/WebLibraryTemplate/index.html": "html"})
    assert FULL in checks and required(checks) == {"python-suite": ["python3", "scripts/run_python_tests.py", "--final"]}


APP = "Sources/App.swift"


@pytest.mark.parametrize("files,full", [
    ({}, False),
    ({"Tests/AppTests.swift": 'let url = "https://x/tool.py"'}, True),  # named after a "//"
    ({"Tests/AppTests.swift": "// see tool.py"}, False),
    ({"scripts/my_tool.sh": "python3 tool.py", "Tests/AppTests.swift": 'run("\\(name("my_tool")).sh")'}, True),
    ({"scripts/caller.sh": "python3 tool.py"}, False),  # its caller is not used either
    ({"scripts/caller.sh": "python3 scripts/tool.py", "Tests/AppTests.swift": 'run("caller.sh")'}, True),
    ({"scripts/caller.sh": "# like tool.py", "Tests/AppTests.swift": 'run("caller.sh")'}, False),
    ({"scripts/caller.py": "import json, tool", "Tests/AppTests.swift": 'run("caller.py")'}, True),
])
def test_script_needs_the_full_run_only_when_swift_reaches_it(history, files, full):
    history({"scripts/tool.py": "old", **files})
    git("update-ref", "refs/remotes/origin/main", "HEAD")
    assert (FULL in history({"scripts/tool.py": "new"})) == full


def test_folder_named_by_swift_and_data_files_need_the_full_run(history):
    history({"scripts/export/page.py": "old", "scripts/data.json": "old", "Tests/AppTests.swift": 'run("scripts/export")'})
    git("update-ref", "refs/remotes/origin/main", "HEAD")
    assert FULL in history({"scripts/export/page.py": "new"})
    git("update-ref", "refs/remotes/origin/main", "HEAD")
    assert FULL in history({"scripts/data.json": "new"})


def test_removing_the_only_use_still_needs_the_full_run(history):
    history({"scripts/tool.py": "old", "scripts/caller.py": "import tool", "Tests/AppTests.swift": 'run("caller.py")'})
    git("update-ref", "refs/remotes/origin/main", "HEAD")
    assert FULL in history({"scripts/tool.py": "new", "scripts/caller.py": "pass"})


def note(mode, body=""):
    return subprocess.run([PROVIDER, mode], env={**os.environ, "PR_BODY": body}, capture_output=True, text=True)


def test_skipped_full_run_is_written_into_the_pr(history):
    history({"scripts/tool.py": "new", "scripts/tests/test_other.py": "test"})
    line = note("--note").stdout.strip()
    assert line == "Full Swift run: not needed, no Swift test uses `scripts/tool.py`"
    assert note("--check-note", f"Summary\n{line}\n").returncode == 0
    for body in ("", f"<!-- {line} -->"):
        missing = note("--check-note", body)
        assert missing.returncode == 1 and line in missing.stdout


@pytest.mark.parametrize("files", [{"docs/guide.md": "text"}, {"scripts/tool.py": "new", APP: "changed"}])
def test_no_note_without_a_skip_by_this_rule(history, files):
    history(files)
    assert note("--note").stdout.strip() == ""
    assert note("--check-note").returncode == 0


def test_no_base(history):
    git("update-ref", "-d", "refs/remotes/origin/main")
    assert subprocess.run([PROVIDER]).returncode != 0


def test_publish(history):
    checks = history({"Sources/SpinLabApp/Publish/Logic/ResearchSyncDecision.swift": "change"})
    assert FULL in checks
    assert checks.index(["./scripts/check_required_actions.sh"]) < checks.index(FULL)
    assert required(checks) == {
        "python-suite": ["python3", "scripts/run_python_tests.py", "--final"],
        "research-e2e": ["python3", "scripts/research_e2e.py"],
    }
    assert ["pytest", "scripts/tests"] not in checks


@pytest.mark.parametrize("path", ["scripts/run_python_tests.py", ".github/workflows/python-suite.yml"])
def test_a_change_of_the_python_split_runs_the_suite(history, path):
    assert set(required(history({path: "change"}))) == {"python-suite"}


def test_what_the_python_suite_leaves_to_a_daily_job_runs_beside_it(history):
    checks = history({"scripts/export_static_library.py": "new", "scripts/swift_test_watchdog.py": "new",
                      "scripts/tests/test_swift_test_watchdog.py": "test", "scripts/tests/test_other.py": "test"})
    assert "python-suite" in required(checks)
    assert ["python3", "-m", "pytest", "scripts/tests/test_swift_test_watchdog.py"] in checks


def test_targeted_python_does_not_require_research(history):
    path = "scripts/tests/test_guard.py"
    checks = history({path: "change"})
    assert ["python3", "-m", "pytest", path] in checks
    assert required(checks) == {}
    assert {c["id"] for c in checks if isinstance(c, dict)} == {"python-suite", "research-e2e"}


@pytest.mark.parametrize("rename", [True, False])
def test_removed_suite(history, rename):
    path = "Tests/ExampleTests.swift"
    history({path: "struct ExampleTests {}"})
    git("update-ref", "refs/remotes/origin/main", "HEAD")
    if rename:
        git("mv", path, "Tests/RenamedTests.swift")
    else:
        git("rm", path)
    assert FULL in history({})


def test_runner_checks_come_before_full_swift_once(history):
    path = "scripts/tests/test_run_tests_in_parallel.py"
    checks = history({"scripts/run_tests_in_parallel.py": "runner", path: "tests"})
    targeted = ["python3", "-m", "pytest", path]
    assert checks.count(targeted) == 1
    assert checks.index(targeted) < checks.index(FULL)
