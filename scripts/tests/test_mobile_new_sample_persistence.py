from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

import pytest

from library_fixture import initialize_library

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_web_library_page as page_check

ROOT = Path(__file__).resolve().parents[2]


def _write_rules(rules_dir: Path) -> None:
    rules_dir.mkdir(parents=True, exist_ok=True)
    (rules_dir / "library_import_rules.json").write_text(
        json.dumps({"registry": {"labOptions": ["LabA"], "growthMaterialOptions": ["SRO"]}}),
        encoding="utf-8",
    )
    (rules_dir / "sample_identification.json").write_text(
        json.dumps({
            "sampleId": {"matches": [{"type": "starts-with", "value": "PN"}]},
            "substrate": {
                "treatments": [{"displayName": "o", "matches": [{"value": "O"}]}],
                "materials": [{"displayName": "STO"}, {"displayName": "LAO"}],
                "orientations": [{"displayName": "001"}, {"displayName": "111"}],
            },
        }),
        encoding="utf-8",
    )


def _export_library(lib_dir: Path, public_dir: Path, rules_dir: Path, *, with_growth: bool) -> None:
    (lib_dir / "index").mkdir(parents=True, exist_ok=True)
    initialize_library(lib_dir)
    (lib_dir / "_spinlab" / "library_identity.json").write_text(
        json.dumps({
            "schemaVersion": 1,
            "libraryId": "11111111-2222-4333-8444-555555555555" if not with_growth else "aaaa1111-2222-4333-8444-555555555555",
            "createdAt": "2026-12-03T00:00:00Z",
        }),
        encoding="utf-8",
    )
    (lib_dir / "index" / "library_index.json").write_text(
        json.dumps({"version": 2, "batches": [], "samples": []}),
        encoding="utf-8",
    )
    if with_growth:
        (lib_dir / "index" / "growth_projection.json").write_text(
            json.dumps({
                "schemaVersion": 1,
                "rulesVersion": "1",
                "tags": [
                    {"id": "temp", "label": "Temp", "unit": "C", "kind": "double"},
                    {"id": "date", "label": "Date", "unit": "", "kind": "date"},
                ],
                "forms": [{
                    "growthType": "PLD",
                    "label": "PLD",
                    "rulesVersion": "1",
                    "fields": [
                        {"tag": "temp", "label": "Temp", "unit": "C", "kind": "double", "required": False, "options": []},
                        {"tag": "date", "label": "Date", "unit": "", "kind": "date", "required": False, "options": []},
                    ],
                }],
                "batches": [],
                "growths": [],
            }),
            encoding="utf-8",
        )
    lib_id = "11111111-2222-4333-8444-555555555555" if not with_growth else "aaaa1111-2222-4333-8444-555555555555"
    (public_dir / "data").mkdir(parents=True, exist_ok=True)
    schema = json.loads((ROOT / "Sources" / "SpinLabApp" / "config" / "new_sample_form_schema.json").read_text(encoding="utf-8"))
    form: dict = {
        "version": 1,
        "required": schema["required"],
        "numberFields": schema["numberFields"],
        "rheedFields": schema["rheedFields"],
        "batchPrefixes": ["PN"], "labs": ["LabA"], "growthMaterials": ["SRO"],
        "substrate": {"treatments": ["o"], "defaultTreatment": "o", "materials": ["STO", "LAO"], "orientations": ["001", "111"]},
        "libraryId": lib_id, "publishVersion": "pub_fixture",
    }
    if with_growth:
        form["growthContract"] = 2
        form["growthForms"] = [{
            "growthType": "PLD", "label": "PLD", "rulesVersion": "1",
            "fields": [
                {"tag": "temp", "label": "Temp", "unit": "C", "kind": "double", "required": False, "options": None, "default": None},
                {"tag": "date", "label": "Date", "unit": "", "kind": "date", "required": False, "options": None, "default": None},
            ],
        }]
    (public_dir / "data" / "new_sample_form.json").write_text(json.dumps(form), encoding="utf-8")
    (public_dir / "data" / "library.json").write_text(json.dumps({
        "schemaVersion": 1, "layoutVersion": 2, "libraryId": lib_id, "exportedAt": None, "publishVersion": "pub_fixture",
        "resultCatalog": {"version": 1, "definitions": []},
        "sourceSummary": {"sourceRootName": lib_dir.name, "libraryId": lib_id, "exportedAt": None, "publishVersion": "pub_fixture",
                          "indexVersion": 2, "batchCount": 0, "sampleCount": 0, "chartCount": 0, "chartBytes": 0, "metadataColumnOrder": []},
        "batches": [], "samples": [],
        "filters": {"batchIds": [], "sheetNames": [], "substrates": [], "numericTagNames": [], "metadataKeys": [], "assetGroups": []},
    }), encoding="utf-8")
    res = subprocess.run(
        [sys.executable, str(ROOT / "scripts" / "export_static_library.py"), "--output-dir", str(public_dir)],
        capture_output=True,
        text=True,
    )
    assert res.returncode == 0, res.stdout + res.stderr


@pytest.mark.skipif(page_check.find_chrome() is None, reason="NOT RUN: no headless browser")
def test_mobile_new_sample_persistence_reusable_and_receipts(tmp_path: Path) -> None:
    rules_dir = tmp_path / "rules"
    _write_rules(rules_dir)

    legacy_public = tmp_path / "public_legacy"
    v2_public = tmp_path / "public_v2"
    _export_library(tmp_path / "lib_without_growth", legacy_public, rules_dir, with_growth=False)
    _export_library(tmp_path / "lib_v2", v2_public, rules_dir, with_growth=True)

    chrome = page_check.find_chrome()
    assert chrome is not None
    res = subprocess.run(
        [
            "node",
            str(Path(__file__).resolve().parent / "mobile_new_sample_persistence_harness.mjs"),
            str(legacy_public),
            str(v2_public),
            str(chrome),
        ],
        capture_output=True,
        text=True,
        timeout=60,
    )
    assert res.returncode == 0, f"stdout:\n{res.stdout}\nstderr:\n{res.stderr}"
    assert "MOBILE_NEW_SAMPLE_PERSISTENCE_PASS" in res.stdout
