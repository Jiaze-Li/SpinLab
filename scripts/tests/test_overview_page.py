"""The overview page: its rules in Node, and the page itself in a headless browser with a Library of several hundred Samples (#910)."""
from __future__ import annotations

import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_web_library_page as page_check  # noqa: E402

HERE = Path(__file__).resolve().parent


def test_placing_comparing_and_ordering() -> None:
    node = shutil.which("node")
    if node is None:
        pytest.skip("no node")
    result = subprocess.run([node, str(HERE / "overview_model.mjs")], capture_output=True, text=True, timeout=60)
    assert result.returncode == 0, result.stdout + result.stderr


def test_overview_draw_units() -> None:
    node = shutil.which("node")
    if node is None:
        pytest.skip("no node")
    result = subprocess.run([node, str(HERE / "overview_draw.mjs")], capture_output=True, text=True, timeout=60)
    assert result.returncode == 0, result.stdout + result.stderr


def test_combined_figures_rendering() -> None:
    node = shutil.which("node")
    if node is None:
        pytest.skip("no node")
    result = subprocess.run([node, str(HERE / "combined_figures.mjs")], capture_output=True, text=True, timeout=60)
    assert result.returncode == 0, result.stdout + result.stderr


@pytest.mark.skipif(page_check.find_chrome() is None or shutil.which("node") is None, reason="NOT RUN: needs Chrome and node")
def test_the_page_in_real_chrome_at_computer_and_phone_width(tmp_path: Path) -> None:
    template = HERE.parents[1] / "Resources" / "WebLibraryTemplate"
    result = subprocess.run([shutil.which("node"), str(HERE / "overview_browser.mjs"), str(template), str(tmp_path / "captures")], capture_output=True, text=True,
                            timeout=300, env={**os.environ, "SPINLAB_CHROME": page_check.find_chrome()})
    assert result.returncode == 0, result.stdout + result.stderr
    assert result.stdout.count("ok   desktop") == result.stdout.count("ok   phone") > 10
