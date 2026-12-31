from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

from library_fixture import initialize_library

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from web_library_export import (
    build_library_export,
    load_disk_sample_results,
    validate_library_layout,
    load_result_catalog,
    result_projection_digest,
)


def _make_v2_library(tmp_path: Path) -> Path:
    lib = tmp_path / "lib_v2"
    initialize_library(lib)
    (lib / "index").mkdir(parents=True)
    (lib / "records" / "samples" / "smp_a").mkdir(parents=True)
    (lib / "records" / "samples" / "smp_b").mkdir(parents=True)
    (lib / "records" / "samples" / "smp_trashed").mkdir(parents=True)

    (lib / "_spinlab" / "result_definitions.json").write_text(
        json.dumps(
            {
                "version": 1,
                "definitions": [
                    {"definitionID": "rdef_rxx", "name": "Rxx", "unit": "Ω", "qualifier": "300 K"},
                    {"definitionID": "rdef_hc", "name": "Hc", "unit": "Oe", "qualifier": ""},
                ],
            }
        ),
        encoding="utf-8",
    )

    precise_val = 1.2345678901234567e-5
    (lib / "records" / "samples" / "smp_a" / "sample.json").write_text(
        json.dumps(
            {
                "id": "PN100 - STO",
                "sampleUID": "smp_a",
                "batchId": "PN100",
                "displayName": "PN100 - STO",
                "results": {
                    "rdef_rxx": {"value": precise_val, "updatedAt": "2026-12-03T10:00:00Z"},
                    "rdef_hc": {"value": 0.0, "updatedAt": "2026-12-03T10:00:00Z"},
                },
            }
        ),
        encoding="utf-8",
    )
    (lib / "records" / "samples" / "smp_b" / "sample.json").write_text(
        json.dumps(
            {
                "id": "PN100 - MgO",
                "sampleUID": "smp_b",
                "batchId": "PN100",
                "displayName": "PN100 - MgO",
            }
        ),
        encoding="utf-8",
    )
    (lib / "records" / "samples" / "smp_trashed" / "sample.json").write_text(
        json.dumps(
            {
                "id": "PN100 - Trash",
                "sampleUID": "smp_trashed",
                "batchId": "PN100",
                "displayName": "PN100 - Trash",
                "deletedAt": "2026-12-03T09:00:00Z",
                "results": {"rdef_rxx": {"value": 99.0}},
            }
        ),
        encoding="utf-8",
    )
    return lib


def test_exports_catalog_and_disk_results_ignoring_stale_index(tmp_path: Path) -> None:
    lib = _make_v2_library(tmp_path)
    stale_index = {
        "version": 2,
        "batches": [{"id": "PN100", "name": "PN100"}],
        "samples": [
            {
                "id": "PN100 - STO",
                "sampleUID": "smp_a",
                "batchId": "PN100",
                "displayName": "PN100 - STO",
                "results": {"rdef_rxx": {"value": 999.0}},  # stale index value must be overridden by disk
            },
            {
                "id": "PN100 - MgO",
                "sampleUID": "smp_b",
                "batchId": "PN100",
                "displayName": "PN100 - MgO",
                "results": {"rdef_rxx": {"value": 888.0}},  # cleared on disk, must not leak
            },
        ],
    }

    catalog = load_result_catalog(lib)
    disk_samples = load_disk_sample_results(lib)
    export = build_library_export(
        stale_index,
        [],
        lib,
        result_catalog=catalog,
        disk_samples_by_id=disk_samples,
    )

    assert export["layoutVersion"] == 2
    assert len(export["resultCatalog"]["definitions"]) == 2
    assert "smp_trashed" not in disk_samples

    smp_a = export["samples"][0]
    assert smp_a["results"]["rdef_rxx"]["value"] == 1.2345678901234567e-5
    assert smp_a["results"]["rdef_hc"]["value"] == 0.0

    smp_b = export["samples"][1]
    assert smp_b["results"] == {}


def test_corrupt_result_catalog_fails_closed(tmp_path: Path) -> None:
    lib = _make_v2_library(tmp_path)
    (lib / "_spinlab" / "result_definitions.json").write_text("{corrupt json", encoding="utf-8")
    with pytest.raises(RuntimeError, match="unreadable"):
        load_result_catalog(lib)


def test_duplicate_definition_id_fails_closed(tmp_path: Path) -> None:
    lib = _make_v2_library(tmp_path)
    (lib / "_spinlab" / "result_definitions.json").write_text(
        json.dumps(
            {
                "version": 1,
                "definitions": [
                    {"definitionID": "rdef_dup", "name": "A", "unit": "Ω", "qualifier": ""},
                    {"definitionID": "rdef_dup", "name": "B", "unit": "Oe", "qualifier": ""},
                ],
            }
        ),
        encoding="utf-8",
    )
    with pytest.raises(RuntimeError, match="Duplicate definitionID"):
        load_result_catalog(lib)


def test_disk_sample_without_uid_does_not_invent_one_from_the_path(tmp_path: Path) -> None:
    lib = _make_v2_library(tmp_path)
    sample_path = lib / "records" / "samples" / "smp_a" / "sample.json"
    sample = json.loads(sample_path.read_text(encoding="utf-8"))
    del sample["sampleUID"]
    sample_path.write_text(json.dumps(sample), encoding="utf-8")
    disk = load_disk_sample_results(lib)
    assert disk[sample["id"]]["sampleUID"] is None
    assert "smp_a" not in disk


@pytest.mark.parametrize("version", [None, 1, 3, True, "2"])
def test_rejects_missing_or_unsupported_layout_marker(tmp_path: Path, version: object) -> None:
    lib = _make_v2_library(tmp_path)
    marker = lib / "_spinlab" / "layout_version.json"
    if version is None:
        marker.unlink()
    else:
        marker.write_text(json.dumps({"version": version}), encoding="utf-8")
    with pytest.raises(RuntimeError, match="layout_version.json"):
        validate_library_layout(lib)


@pytest.mark.parametrize("path", ["records/batches", "records/samples"])
def test_rejects_incomplete_layout(tmp_path: Path, path: str) -> None:
    initialize_library(tmp_path)
    (tmp_path / path).rmdir()
    with pytest.raises(RuntimeError, match=path):
        validate_library_layout(tmp_path)


def test_result_projection_digest_changes_on_catalog_or_value_update(tmp_path: Path) -> None:
    lib = _make_v2_library(tmp_path)
    catalog = load_result_catalog(lib)
    disk = load_disk_sample_results(lib)
    d1 = result_projection_digest(catalog, disk)
    d2 = result_projection_digest(catalog, disk)
    assert d1 == d2

    disk["smp_b"]["results"]["rdef_hc"] = {"value": 12.5}
    d3 = result_projection_digest(catalog, disk)
    assert d3 != d1
    assert d3 != d2


def test_preserves_result_provenance_and_sample_flags_for_live_samples_only(tmp_path: Path) -> None:
    lib = _make_v2_library(tmp_path)
    (lib / "records" / "samples" / "smp_a" / "sample.json").write_text(
        json.dumps(
            {
                "id": "PN100 - STO",
                "sampleUID": "smp_a",
                "batchId": "PN100",
                "displayName": "PN100 - STO",
                "starred": True,
                "paused": True,
                "needAngles": True,
                "results": {
                    "rdef_rxx": {
                        "value": 1.5,
                        "updatedAt": "2026-12-20T10:00:00Z",
                        "method": {"extraction": "HFE", "signal": "3ω X", "algorithm": 2},
                        "sources": [{"sampleUID": "smp_a", "datasetID": "dst_1", "revision": 1}],
                        "confirmations": ["Confirmed saturation window"],
                    },
                    "rdef_hc": {
                        "value": 0.2,
                        "updatedAt": "2026-12-20T11:00:00Z",
                        "method": {"handEntered": True},
                    },
                },
            }
        ),
        encoding="utf-8",
    )
    (lib / "records" / "samples" / "smp_trashed" / "sample.json").write_text(
        json.dumps(
            {
                "id": "PN100 - Trash",
                "sampleUID": "smp_trashed",
                "batchId": "PN100",
                "displayName": "PN100 - Trash",
                "deletedAt": "2026-12-03T09:00:00Z",
                "starred": True,
                "paused": True,
                "needAngles": True,
                "results": {"rdef_rxx": {"value": 99.0}},
            }
        ),
        encoding="utf-8",
    )
    index = {
        "version": 2,
        "batches": [{"id": "PN100", "name": "PN100"}],
        "samples": [
            {"id": "PN100 - STO", "sampleUID": "smp_a", "batchId": "PN100", "displayName": "PN100 - STO"},
            {"id": "PN100 - MgO", "sampleUID": "smp_b", "batchId": "PN100", "displayName": "PN100 - MgO"},
            {
                "id": "PN100 - Trash",
                "sampleUID": "smp_trashed",
                "batchId": "PN100",
                "displayName": "PN100 - Trash",
                "deletedAt": "2026-12-03T09:00:00Z",
                "starred": True,
                "paused": True,
                "needAngles": True,
            },
        ],
    }
    catalog = load_result_catalog(lib)
    disk_samples = load_disk_sample_results(lib)
    export = build_library_export(index, [], lib, result_catalog=catalog, disk_samples_by_id=disk_samples)

    smp_a, smp_b, smp_t = export["samples"]
    assert smp_a["starred"] is True and smp_a["paused"] is True and smp_a["needAngles"] is True
    assert smp_a["results"]["rdef_rxx"]["method"] == {"extraction": "HFE", "signal": "3ω X", "algorithm": 2}
    assert smp_a["results"]["rdef_rxx"]["sources"] == [{"sampleUID": "smp_a", "datasetID": "dst_1", "revision": 1}]
    assert smp_a["results"]["rdef_rxx"]["confirmations"] == ["Confirmed saturation window"]
    assert smp_a["results"]["rdef_hc"]["method"] == {"handEntered": True}
    assert "sources" not in smp_a["results"]["rdef_hc"]
    assert "confirmations" not in smp_a["results"]["rdef_hc"]

    assert "starred" not in smp_b and "paused" not in smp_b and "needAngles" not in smp_b
    assert "starred" not in smp_t and "paused" not in smp_t and "needAngles" not in smp_t
    assert "results" not in smp_t


def test_result_staleness_and_unverified_provenance_preserve_values(tmp_path: Path) -> None:
    import sqlite3

    lib = _make_v2_library(tmp_path)
    db_path = lib / "_spinlab" / "assets.sqlite"
    conn = sqlite3.connect(db_path)
    conn.execute("CREATE TABLE assets (asset_id TEXT PRIMARY KEY, kind TEXT, current_revision INTEGER, status TEXT);")
    conn.execute("INSERT INTO assets VALUES ('dst_current', 'dataset', 1, 'ready');")
    conn.execute("INSERT INTO assets VALUES ('dst_revised', 'dataset', 3, 'ready');")
    conn.commit()
    conn.close()

    (lib / "records" / "samples" / "smp_a" / "sample.json").write_text(
        json.dumps(
            {
                "id": "PN100 - STO",
                "sampleUID": "smp_a",
                "batchId": "PN100",
                "displayName": "PN100 - STO",
                "results": {
                    "r_fresh": {
                        "value": 1.0,
                        "method": {"extraction": "HFE", "algorithm": 1},
                        "sources": [{"sampleUID": "smp_a", "datasetID": "dst_current", "revision": 1}],
                        "confirmations": ["ok"],
                    },
                    "r_stale_rev": {
                        "value": 2.0,
                        "method": {"extraction": "WA", "algorithm": 1},
                        "sources": [{"sampleUID": "smp_a", "datasetID": "dst_revised", "revision": 1}],
                        "confirmations": ["confirmed by Jack"],
                    },
                    "r_stale_missing": {
                        "value": 3.0,
                        "method": {"extraction": "WA", "algorithm": 1},
                        "sources": [{"sampleUID": "smp_a", "datasetID": "dst_deleted", "revision": 1}],
                    },
                    "r_unverified": {
                        "value": 4.0,
                        "method": {"extraction": "HFE"},
                    },
                    "r_hand": {
                        "value": 5.0,
                        "method": {"handEntered": True},
                    },
                },
            }
        ),
        encoding="utf-8",
    )

    disk = load_disk_sample_results(lib)
    results = disk["smp_a"]["results"]

    assert "staleness" not in results["r_fresh"]
    assert results["r_stale_rev"]["value"] == 2.0
    assert results["r_stale_rev"]["confirmations"] == ["confirmed by Jack"]
    assert results["r_stale_rev"]["staleness"]["status"] == "stale"
    assert any("r1 -> r3" in r for r in results["r_stale_rev"]["staleness"]["reasons"])

    assert results["r_stale_missing"]["staleness"]["status"] == "stale"
    assert any("no longer available" in r for r in results["r_stale_missing"]["staleness"]["reasons"])

    assert results["r_unverified"]["staleness"]["status"] == "unverified"
    assert "staleness" not in results["r_hand"]
