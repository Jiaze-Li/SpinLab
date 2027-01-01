from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BACKEND_DIR = ROOT / "Resources" / "WebLibraryBackend"


def test_mobile_photo_send_against_cloud_functions() -> None:
    assert shutil.which("node") is not None, "NOT RUN: node not installed"
    assert (BACKEND_DIR / "functions/api/ops/attachment.js").exists(), (
        f"Missing backend photo endpoint under {BACKEND_DIR}"
    )
    harness = Path(__file__).with_name("mobile_photo_cloud_harness.mjs")
    env = {**os.environ, "SPINLAB": str(ROOT), "WEB": str(BACKEND_DIR)}
    result = subprocess.run(["node", "--test", str(harness)], capture_output=True, text=True, env=env, timeout=120)
    assert result.returncode == 0, result.stdout + result.stderr
