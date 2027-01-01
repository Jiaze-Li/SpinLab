#!/usr/bin/env python3
"""Copies Web Library templates into an output folder and removes retired template files.

All data files (`library.json`, `news.json`, `new_sample_form.json`, `export_report.json`, `assets/`,
and `raw-plots/`) are exported by Swift (`SpinLabApp --export-web-library` / `WebLibrarySnapshotExporter`).
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

# Runs from inside the signed app bundle: a __pycache__ written there would break its signature.
sys.dont_write_bytecode = True

from web_library_export import (  # noqa: E402
    RETIRED_WEB_TEMPLATE_FILES,
    WEB_TEMPLATE_FILES,
    clean_generated_output,
    read_web_library_template,
    render_web_template,
    web_asset_version,
    web_library_template_dir,
    write_web_library_templates,
)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Copy Web Library template files to a static web output directory.")
    parser.add_argument("--output-dir", required=True, help="Destination directory for the template files")
    parser.add_argument(
        "--template-dir",
        help="Web Library template directory (default: bundled WebLibraryTemplate/ or Resources/WebLibraryTemplate/)",
    )
    return parser.parse_args()


def clean_template_output(output_dir: Path) -> None:
    """Removes only template files (never data/, assets/, raw-plots/, or research/)."""
    for name in [*WEB_TEMPLATE_FILES, *RETIRED_WEB_TEMPLATE_FILES]:
        path = output_dir / name
        if path.exists():
            path.unlink()


def main() -> int:
    args = parse_args()
    output_dir = Path(args.output_dir).expanduser().resolve()
    template_dir = web_library_template_dir(args.template_dir)

    output_dir.mkdir(parents=True, exist_ok=True)
    clean_template_output(output_dir)
    write_web_library_templates(output_dir, template_dir=template_dir)
    print(f"[spinlab-export] wrote templates to {output_dir}")
    return 0


__all__ = [
    "RETIRED_WEB_TEMPLATE_FILES",
    "WEB_TEMPLATE_FILES",
    "clean_generated_output",
    "clean_template_output",
    "read_web_library_template",
    "render_web_template",
    "web_asset_version",
    "web_library_template_dir",
    "write_web_library_templates",
]

if __name__ == "__main__":
    raise SystemExit(main())
