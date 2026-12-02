from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import export_static_library as export  # noqa: E402
from test_new_sample_form import _rules_book  # noqa: E402

PROJECTION = {
    "schemaVersion": 1,
    "rulesVersion": "growth-tags-1+builtin",
    "tags": [{"id": "oxygenPressure", "label": "Oxygen Pressure", "kind": "double", "unit": "mTorr"}, {"id": "frontEnergy", "label": "Front Energy", "kind": "double", "unit": "mJ"}],
    "forms": [{"growthType": "pld", "label": "PLD", "rulesVersion": "x", "fields": [{"tag": "material", "label": "Material", "kind": "text", "required": True}]}],
    "batches": [{"batchId": "PN400", "tailGrowthId": "grw_b"}],
    "growths": [
        {"id": "grw_a", "batchId": "PN400", "order": 0, "typeId": "pld", "typeLabel": "PLD", "occurredOn": "2026-11-30",
         "participants": [{"uid": "smp_1", "state": "live"}], "pending": [], "fingerprint": "f", "operationIds": ["op1"],
         "parameters": [{"tag": "oxygenPressure", "label": "Oxygen Pressure", "unit": "mTorr", "kind": "double", "value": 100, "display": "100 mTorr"}]},
    ],
}


def _find(obj, key):
    if isinstance(obj, dict):
        if key in obj:
            return obj[key]
        for v in obj.values():
            r = _find(v, key)
            if r is not None:
                return r
    return None


def test_projection_is_copied_verbatim_into_library(tmp_path: Path) -> None:
    (tmp_path / "index").mkdir()
    (tmp_path / "index" / "growth_projection.json").write_text(json.dumps(PROJECTION), encoding="utf-8")
    projection = export.load_growth_projection(tmp_path)
    library = export.build_library_export({"batches": [], "samples": []}, [], tmp_path, projection)
    assert library["growth"]["growths"] == PROJECTION["growths"]
    assert library["growth"]["batches"] == PROJECTION["batches"]
    # The whole Tag Dictionary is published, including Tags no Sample has a value for yet.
    assert library["growth"]["tags"] == PROJECTION["tags"]
    # Tag IDs and English labels arrive as SpinLab produced them; no legacy Chinese key is involved.
    assert library["growth"]["growths"][0]["parameters"][0]["tag"] == "oxygenPressure"
    sample = {"id": "s", "batchId": "B", "numericTags": {"氧压": 100.0}, "metadata": {}}
    with_growth = export.build_library_export({"batches": [], "samples": [sample]}, [], tmp_path, projection)
    names = json.dumps(with_growth, ensure_ascii=False)
    assert "氧压" not in json.dumps(_find(with_growth, "numericTagNames"), ensure_ascii=False)
    assert any(isinstance(n, str) and n.isascii() for n in _find(with_growth, "numericTagNames"))


def test_v1_library_has_no_growth_block(tmp_path: Path) -> None:
    assert export.load_growth_projection(tmp_path) is None
    library = export.build_library_export({"batches": [], "samples": []}, [], tmp_path, None)
    assert "growth" not in library


def test_malformed_projection_stops_the_export(tmp_path: Path) -> None:
    (tmp_path / "index").mkdir()
    (tmp_path / "index" / "growth_projection.json").write_text(json.dumps({"schemaVersion": 1, "tags": [], "forms": []}), encoding="utf-8")
    with pytest.raises(RuntimeError):
        export.load_growth_projection(tmp_path)
    (tmp_path / "index" / "growth_projection.json").write_text(json.dumps({"schemaVersion": 9}), encoding="utf-8")
    with pytest.raises(RuntimeError):
        export.load_growth_projection(tmp_path)


def test_projection_forms_reach_the_phone_form(tmp_path: Path) -> None:
    rules = _rules_book(tmp_path, [{"displayName": "o"}])
    form = export.build_new_sample_form(rules, growth_projection=PROJECTION)
    assert form["growthContract"] == 2
    assert form["growthForms"] == PROJECTION["forms"]
    legacy = export.build_new_sample_form(rules)
    assert "growthContract" not in legacy and "growthForms" not in legacy
