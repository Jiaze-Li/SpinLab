"""Minimal on-disk Library layout for temporary Web Library fixtures."""
from pathlib import Path


def initialize_library(root: Path) -> None:
    for folder in ("_spinlab", "records/batches", "records/samples"):
        (root / folder).mkdir(parents=True, exist_ok=True)
    (root / "_spinlab" / "layout_version.json").write_text('{"version": 2}', encoding="utf-8")
