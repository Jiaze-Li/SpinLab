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
def test_mobile_phase2_result_chrome_e2e(tmp_path: Path) -> None:
    lib = tmp_path / "synth-v2-result-lib"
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
    (lib / "_spinlab" / "result_definitions.json").write_text(
        json.dumps({
            "version": 1,
            "definitions": [
                {"definitionID": "rdef_rxx", "name": "Rxx", "unit": "Ω", "qualifier": "300 K"},
            ],
        }),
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
            "sampleKeys": ["PN100 - STO", "PN100 - MgO"],
            "updatedAt": "2026-12-03T00:00:00Z",
        }),
        encoding="utf-8",
    )
    for uid, name in [
        ("smp_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "PN100 - STO"),
        ("smp_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "PN100 - MgO"),
    ]:
        (lib / "records" / "samples" / uid / "sample.json").write_text(
            json.dumps({
                "id": name,
                "displayName": name,
                "batchId": "PN100",
                "substrateRaw": "STO(001)",
                "substrateDisplay": "STO(001)",
                "substrateTokens": ["STO", "001"],
                "substrateTags": ["STO"],
                "metadata": {},
                "orderedMetadata": [],
                "numericTags": {},
                "numericDisplay": {},
                "updatedAt": "2026-12-03T00:00:00Z",
                "sampleUID": uid,
                "legacySampleKey": name,
                "origin": "native",
            }),
            encoding="utf-8",
        )
    (lib / "index" / "library_index.json").write_text(
        json.dumps({
            "version": 2,
            "batches": [{"id": "PN100", "name": "PN100"}],
            "samples": [
                {"id": "PN100 - STO", "sampleUID": "smp_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "batchId": "PN100", "displayName": "PN100 - STO"},
                {"id": "PN100 - MgO", "sampleUID": "smp_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "batchId": "PN100", "displayName": "PN100 - MgO"},
            ],
        }),
        encoding="utf-8",
    )

    rules = tmp_path / "rules"
    rules.mkdir()
    (rules / "library_import_rules.json").write_text(
        json.dumps({"registry": {"labOptions": ["LabA"], "growthMaterialOptions": ["SRO"]}}),
        encoding="utf-8",
    )
    (rules / "sample_identification.json").write_text(
        json.dumps({
            "sampleId": {"matches": [{"type": "starts-with", "value": "PN"}]},
            "substrate": {
                "treatments": [{"displayName": "o", "matches": [{"value": "O"}]}],
                "materials": [{"displayName": "STO"}],
                "orientations": [{"displayName": "001"}],
            },
        }),
        encoding="utf-8",
    )

    public_dir = tmp_path / "public"
    swift_bin = ROOT / ".build" / "debug" / "SpinLabApp"
    subprocess.run(
        [str(swift_bin), "--export-web-library", "--library-root", str(lib), "--output-dir", str(public_dir), "--rules-book-dir", str(rules)],
        check=True, capture_output=True, text=True,
    )
    export_res = subprocess.run(
        [sys.executable, str(ROOT / "scripts" / "export_static_library.py"), "--output-dir", str(public_dir)],
        capture_output=True,
        text=True,
    )
    assert export_res.returncode == 0, export_res.stdout + export_res.stderr

    chrome = page_check.find_chrome()
    assert chrome is not None
    e2e = subprocess.run(
        [
            "node",
            str(Path(__file__).resolve().parent / "mobile_result_e2e_harness.mjs"),
            str(public_dir),
            str(WEB_REPO),
            chrome,
            str(lib),
            str(ROOT),
        ],
        capture_output=True,
        text=True,
        timeout=150,
    )
    assert e2e.returncode == 0, e2e.stdout + e2e.stderr
    assert "MOBILE_RESULT_CHROME_E2E_PASS" in e2e.stdout
