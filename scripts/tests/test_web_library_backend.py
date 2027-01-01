from __future__ import annotations

import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BACKEND_TESTS_DIR = ROOT / "Resources" / "WebLibraryBackend" / "tests"


def test_web_library_backend_node_suite() -> None:
    assert shutil.which("node") is not None, "NOT RUN: node not installed"
    tests = sorted(str(p) for p in BACKEND_TESTS_DIR.glob("*.test.mjs"))
    assert tests, f"No backend test files found in {BACKEND_TESTS_DIR}"
    result = subprocess.run(
        ["node", "--test", *tests],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=120,
    )
    assert result.returncode == 0, result.stdout + result.stderr
