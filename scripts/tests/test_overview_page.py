"""The overview page: its rules in Node, and the page itself in a headless browser with a Library of several hundred Samples (#910)."""
from __future__ import annotations

import shutil
import subprocess
from pathlib import Path

import pytest


def test_placing_comparing_and_ordering() -> None:
    node = shutil.which("node")
    if node is None:
        pytest.skip("no node")
    result = subprocess.run([node, str(Path(__file__).with_name("overview_model.mjs"))], capture_output=True, text=True, timeout=60)
    assert result.returncode == 0, result.stdout + result.stderr
