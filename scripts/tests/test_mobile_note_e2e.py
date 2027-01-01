from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_web_library_page as page_check
from web_library_repo import web_library_repo

ROOT = Path(__file__).resolve().parents[2]
WEB_REPO = web_library_repo(ROOT)


@pytest.mark.skipif(page_check.find_chrome() is None, reason="NOT RUN: no headless browser")
@pytest.mark.skipif(not WEB_REPO.exists(), reason="NOT RUN: SpinLab-Web-Library sibling repo not found")
def test_mobile_phase3_note_chrome_e2e(tmp_path: Path) -> None:
    lib = tmp_path / "synth-v2-note-lib"
    (lib / "index").mkdir(parents=True)
    (lib / "_spinlab").mkdir(parents=True)
    (lib / "records" / "batches" / "PN100").mkdir(parents=True)
    (lib / "records" / "samples" / "smp_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa").mkdir(parents=True)
    (lib / "records" / "samples" / "smp_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb").mkdir(parents=True)

    (lib / "_spinlab" / "layout_version.json").write_text(json.dumps({"version": 2}), encoding="utf-8")
    (lib / "_spinlab" / "library_identity.json").write_text(
        json.dumps({"schemaVersion": 1, "libraryId": "11111111-2222-4333-8444-555555555555", "createdAt": "2026-12-03T00:00:00Z"}),
        encoding="utf-8",
    )
    (lib / "records" / "batches" / "PN100" / "batch.json").write_text(
        json.dumps({
            "id": "PN100",
            "displayName": "PN100",
            "sheetName": "PN100",
            "metadata": {},
            "numericTags": {},
            "numericDisplay": {},
            "sampleKeys": ["PN100 - STO", "PN100 - Cleared"],
            "updatedAt": "2026-12-03T00:00:00Z",
        }),
        encoding="utf-8",
    )
    (lib / "records" / "samples" / "smp_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" / "sample.json").write_text(
        json.dumps({
            "id": "PN100 - STO",
            "displayName": "PN100 - STO",
            "batchId": "PN100",
            "substrateRaw": "STO(001)",
            "substrateDisplay": "STO(001)",
            "substrateTokens": ["STO", "001"],
            "substrateTags": ["STO"],
            "metadata": {"purpose": "Should NOT join", "note": "Legacy note only"},
            "orderedMetadata": [],
            "numericTags": {},
            "numericDisplay": {},
            "updatedAt": "2026-12-03T00:00:00Z",
            "sampleUID": "smp_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "legacySampleKey": "PN100 - STO",
            "origin": "native",
        }),
        encoding="utf-8",
    )
    (lib / "records" / "samples" / "smp_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" / "sample.json").write_text(
        json.dumps({
            "id": "PN100 - Cleared",
            "displayName": "PN100 - Cleared",
            "batchId": "PN100",
            "substrateRaw": "MgO(001)",
            "substrateDisplay": "MgO(001)",
            "substrateTokens": ["MgO", "001"],
            "substrateTags": ["MgO"],
            "metadata": {"purpose": "Independent", "note": "Old note never resurrects"},
            "orderedMetadata": [],
            "numericTags": {},
            "numericDisplay": {},
            "updatedAt": "2026-12-03T00:00:00Z",
            "sampleUID": "smp_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            "legacySampleKey": "PN100 - Cleared",
            "origin": "native",
            "notes": "",
        }),
        encoding="utf-8",
    )
    (lib / "index" / "library_index.json").write_text(
        json.dumps({
            "version": 2,
            "batches": [json.loads((lib / "records" / "batches" / "PN100" / "batch.json").read_text(encoding="utf-8"))],
            "samples": [
                json.loads((lib / "records" / "samples" / "smp_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" / "sample.json").read_text(encoding="utf-8")),
                json.loads((lib / "records" / "samples" / "smp_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" / "sample.json").read_text(encoding="utf-8")),
            ],
            "metadataColumnOrder": [],
        }),
        encoding="utf-8",
    )

    rules = tmp_path / "rules"
    rules.mkdir()
    (rules / "library_import_rules.json").write_text(
        json.dumps({"registry": {"labOptions": ["LabA"], "growthMaterialOptions": ["LSMO"]}}),
        encoding="utf-8",
    )
    (rules / "sample_identification.json").write_text(
        json.dumps({
            "sampleId": {"matches": [{"type": "starts-with", "value": "PN"}]},
            "substrate": {
                "treatments": [{"displayName": "o", "matches": []}],
                "materials": [{"displayName": "STO", "matches": []}],
                "orientations": [{"displayName": "001", "matches": []}],
            },
        }),
        encoding="utf-8",
    )

    out_dir = tmp_path / "web-out"
    swift_bin = ROOT / ".build" / "debug" / "SpinLabApp"
    subprocess.run(
        [str(swift_bin), "--export-web-library", "--library-root", str(lib), "--output-dir", str(out_dir), "--rules-book-dir", str(rules)],
        check=True, capture_output=True, text=True,
    )
    export_proc = subprocess.run(
        [sys.executable, str(ROOT / "scripts" / "export_static_library.py"), "--output-dir", str(out_dir), "--template-dir", str(ROOT / "Resources" / "WebLibraryTemplate")],
        capture_output=True,
        text=True,
        check=False,
    )
    assert export_proc.returncode == 0, export_proc.stdout + export_proc.stderr

    chrome_path = page_check.find_chrome()
    assert chrome_path is not None
    node_proc = subprocess.run(
        [
            "node",
            str(Path(__file__).resolve().parent / "mobile_note_e2e_harness.mjs"),
            str(out_dir),
            str(WEB_REPO),
            str(chrome_path),
            str(lib),
            str(ROOT),
        ],
        capture_output=True,
        text=True,
        timeout=180,
        check=False,
    )
    assert node_proc.returncode == 0, f"stdout:\n{node_proc.stdout}\nstderr:\n{node_proc.stderr}"
