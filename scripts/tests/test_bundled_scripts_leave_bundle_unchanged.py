"""The publish scripts run from inside the signed app bundle. A file they add there (Python's `__pycache__`) breaks the
bundle's signature: macOS then no longer accepts stored permission answers and closeout sees no trustworthy build."""
from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]


@pytest.mark.parametrize("name", ["export_static_library.py", "publish_research_topics.py", "validate_web_library.py"])
def test_running_a_bundled_script_adds_no_file_next_to_it(tmp_path: Path, name: str) -> None:
    bundled = tmp_path / "Publish" / "scripts"
    bundled.mkdir(parents=True)
    shutil.copy(SCRIPTS / name, bundled / name)
    shutil.copytree(SCRIPTS / "web_library_export", bundled / "web_library_export", ignore=shutil.ignore_patterns("__pycache__"))
    before = sorted(bundled.rglob("*"))
    env = {k: v for k, v in os.environ.items() if k not in ("PYTHONDONTWRITEBYTECODE", "PYTHONPYCACHEPREFIX", "PYTHONPATH")}
    result = subprocess.run([sys.executable, str(bundled / name), "--help"], capture_output=True, text=True, env=env, timeout=60)
    assert result.returncode == 0, result.stderr
    assert sorted(bundled.rglob("*")) == before


def test_the_app_starts_scripts_only_through_the_place_that_protects_the_bundle() -> None:
    starters = {p.name for p in (SCRIPTS.parent / "Sources").rglob("*.swift") if re.search(r"\bProcess\(\)", p.read_text(encoding="utf-8"))}
    # Phone pickup uses security. Backup freeze invokes ArchiveLock directly, outside the bundle.
    assert starters == {"BundledScript.swift", "PhoneSamplePickup.swift", "BackupFreeze.swift"}
    freeze = (SCRIPTS.parent / "Sources/SpinLabApp/Library/Backup/BackupFreeze.swift").read_text(encoding="utf-8")
    assert freeze.count("Process()") == 1
    assert 'tool: URL = URL(fileURLWithPath: "/Library/ArchiveLock/archive-lock")' in freeze
    assert "process.executableURL = tool" in freeze


def test_every_bundled_script_that_imports_the_package_is_covered() -> None:
    importers = {p.name for p in SCRIPTS.glob("*.py") if "from web_library_export" in p.read_text(encoding="utf-8")}
    assert importers == {"export_static_library.py", "publish_research_topics.py", "validate_web_library.py"}
