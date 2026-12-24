"""Exercise the installed provider contract on real, isolated Git histories."""
import json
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
    Path("Sources/App.swift").write_text('let path = "runtime.md"')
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
def test_a_change_of_the_python_split_runs_both_parts(history, path):
    assert set(required(history({path: "change"}))) == {"python-suite"}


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
