from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

from web_library_repo import web_library_repo

ROOT = Path(__file__).resolve().parents[2]
WEB_REPO = web_library_repo(ROOT)


@pytest.mark.skipif(shutil.which("node") is None, reason="NOT RUN: node not installed")
@pytest.mark.skipif(not (WEB_REPO / "functions/api/ops/attachment.js").exists(),
                    reason="NOT RUN: SpinLab-Web-Library with photo staging not found next to this repo")
def test_mobile_photo_send_against_cloud_functions() -> None:
    harness = Path(__file__).with_name("mobile_photo_cloud_harness.mjs")
    env = {**os.environ, "SPINLAB": str(ROOT), "WEB": str(WEB_REPO)}
    result = subprocess.run(["node", "--test", str(harness)], capture_output=True, text=True, env=env, timeout=120)
    assert result.returncode == 0, result.stdout + result.stderr
