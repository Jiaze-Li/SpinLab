"""Tests for exporting all non-map recorded curves (RT, MR, rotation, IV, bridge & lock-in AHE) for combined figures (#921)."""
from __future__ import annotations

import json
import sys
from pathlib import Path

from library_fixture import initialize_library

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from test_export_static_library_chart_assets import _run_export, _write_json  # noqa: E402
from test_raw_plots_export import add_record  # noqa: E402
from web_library_export.measured_kind import channel_geometry, rotation_plane  # noqa: E402

UID = "smp_comb"


def _add_curves(library: Path, source: str, curves: list[dict], *, uid: str = UID) -> None:
    _write_json(
        library / "_spinlab" / "raw_plots" / "curves" / uid / f"{source}.json",
        {"schema": "spinlab.raw-plot-curves/v1", "sourceID": source, "sampleUID": uid, "curves": curves},
    )


def _make_library(tmp_path: Path) -> Path:
    root = tmp_path / "library"
    initialize_library(root)
    _write_json(root / "index" / "library_index.json", {
        "version": 1, "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z", "metadataColumnOrder": [],
        "batches": [{"id": "PN900", "displayName": "PN900", "sampleKeys": ["S1"]}],
        "samples": [{"id": "S1", "batchId": "PN900", "displayName": "PN900 - STO(001)", "sampleUID": UID}],
    })
    return root


def test_channel_geometry_maps_bridge_channels_from_file_name() -> None:
    assert channel_geometry("RT_Ch1_Rxx_Ch2_Rxy_Ch3_Rxx.dat", "Bridge 1") == "rxx"
    assert channel_geometry("RT_Ch1_Rxx_Ch2_Rxy_Ch3_Rxx.dat", "Bridge 2") == "rxy"
    assert channel_geometry("RT_Ch1_Rxx_Ch2_Rxy_Ch3_Rxx.dat", "Bridge 3") == "rxx"
    assert channel_geometry("AHE_Rxy_10K.dat", "Bridge 1") == "rxy"
    assert channel_geometry("MR_Rxx_10K.dat", "Bridge 2") == "rxx"
    # Ambiguous or missing labels must return None, never guess.
    assert channel_geometry("XY_Rxx_Rxy_10K.dat", "Bridge 1") is None
    assert channel_geometry("plain_sweep_10K.dat", "Bridge 1") is None
    assert channel_geometry("Ch1_Rxx_Ch1_Rxy.dat", "Bridge 1") is None


def test_rotation_plane_extracts_explicit_plane_only() -> None:
    assert rotation_plane("XY", "sample_80K_8T.dat") == "XY"
    assert rotation_plane("rotation", "XZ_PN69_80K_8T.dat") == "XZ"
    assert rotation_plane("yz", "scan.dat") == "YZ"
    # Channel label Rxy must never be confused with plane XY
    assert rotation_plane("rotation", "sample_Rxy_80K_8T.dat") is None
    assert rotation_plane("rotation", "wafer_Rxx_Rxy_8T_1mA_80K.lvm") is None


def test_overview_exports_series_for_all_non_map_types_and_keeps_loops(tmp_path: Path) -> None:
    library = _make_library(tmp_path)
    output = tmp_path / "public"

    # 1. Lock-in 3w AHE: only 1x, 2y, 3x are signal components.
    add_record(library, "src_lockin", [
        {"signal": "1st X", "harmonic": 1, "component": "x", "xQuantity": "field", "temperatureK": 10.02, "currentMA": 0.71,
         "loop": {"height": -0.5, "unit": "Ω", "scatter": 0.01, "ratio": 50, "centre": 0.01}},
        {"signal": "1st Y", "harmonic": 1, "component": "y", "xQuantity": "field", "temperatureK": 10.02, "currentMA": 0.71,
         "loop": {"height": 0.02, "unit": "Ω", "scatter": 0.01, "ratio": 2, "centre": 0.0}},
        {"signal": "2nd X", "harmonic": 2, "component": "x", "xQuantity": "field", "temperatureK": 10.02, "currentMA": 0.71,
         "loop": {"height": 0.01, "unit": "Ω", "scatter": 0.01, "ratio": 1, "centre": 0.0}},
        {"signal": "2nd Y", "harmonic": 2, "component": "y", "xQuantity": "field", "temperatureK": 10.02, "currentMA": 0.71,
         "loop": {"height": 0.1, "unit": "Ω", "scatter": 0.01, "ratio": 10, "centre": 0.0}},
        {"signal": "3rd X", "harmonic": 3, "component": "x", "xQuantity": "field", "temperatureK": 10.02, "currentMA": 0.71,
         "loop": {"height": 0.05, "unit": "Ω", "scatter": 0.005, "ratio": 10, "centre": 0.0}},
        {"signal": "3rd Y", "harmonic": 3, "component": "y", "xQuantity": "field", "temperatureK": 10.02, "currentMA": 0.71,
         "loop": {"height": 0.01, "unit": "Ω", "scatter": 0.005, "ratio": 2, "centre": 0.0}},
    ], uid=UID, method="3w", device="0deg", fileName="3w_0deg_10K.lvm")
    _add_curves(library, "src_lockin", [{"id": str(i), "x": [-1.0, 0.0, 1.0], "y": [0.1 * i, 0.0, -0.1 * i]} for i in range(6)])

    # 2. Bridge AHE
    add_record(library, "src_bridge_ahe", [
        {"signal": "Bridge 2", "xQuantity": "field", "temperatureK": 50.0,
         "loop": {"height": -2.0, "unit": "Ω", "scatter": 0.01, "ratio": 200, "centre": 1.0}},
    ], uid=UID, method="ahe", device="30deg", fileName="AHE_Ch2_Rxy_50K.dat")
    _add_curves(library, "src_bridge_ahe", [{"id": "0", "x": [-2.0, 0.0, 2.0], "y": [2.0, 1.0, 0.0]}])

    # 3. RT
    add_record(library, "src_rt", [
        {"signal": "Bridge 1", "xQuantity": "temperature", "fieldT": 0.0},
    ], uid=UID, method="RT", device="0deg", fileName="RT_Ch1_Rxx.dat")
    _add_curves(library, "src_rt", [{"id": "0", "x": [5.0, 150.0, 300.0], "y": [100.0, 150.0, 200.0]}])

    # 4. MR
    add_record(library, "src_mr", [
        {"signal": "Bridge 1", "xQuantity": "field", "temperatureK": 10.0},
    ], uid=UID, method="MR", device="0deg", fileName="MR_Ch1_Rxx_10K.dat")
    _add_curves(library, "src_mr", [{"id": "0", "x": [-4.0, 0.0, 4.0], "y": [98.0, 100.0, 98.0]}])

    # 5. XY rotation (with Ch1=Rxx, Ch2=Rxy)
    add_record(library, "src_xy", [
        {"signal": "Bridge 1", "xQuantity": "angle", "temperatureK": 10.0, "fieldT": 8.0},
        {"signal": "Bridge 2", "xQuantity": "angle", "temperatureK": 10.0, "fieldT": 8.0},
    ], uid=UID, method="XY", device="0deg", fileName="XY_Ch1_Rxx_Ch2_Rxy_10K_8T.dat")
    _add_curves(library, "src_xy", [
        {"id": "0", "x": [0.0, 90.0, 180.0, 270.0, 360.0], "y": [100.0, 101.0, 100.0, 101.0, 100.0]},
        {"id": "1", "x": [0.0, 90.0, 180.0, 270.0, 360.0], "y": [0.0, 1.0, 0.0, -1.0, 0.0]},
    ])

    # 6. IV
    add_record(library, "src_iv", [
        {"signal": "1st X", "component": "x", "xQuantity": "current", "temperatureK": 10.0},
    ], uid=UID, method="IV", device="0deg", fileName="IV_10K.lvm")
    _add_curves(library, "src_iv", [{"id": "0", "x": [0.0, 1.0, 2.0], "y": [0.0, 0.05, 0.1]}])

    # 7. AFM map (must NOT appear in series)
    add_record(library, "src_afm", [
        {"signal": "HeightRetrace", "xQuantity": "position"},
    ], uid=UID, method="afm", fileName="scan.ibw")

    result = _run_export(library, output)
    assert result.returncode == 0, result.stdout + result.stderr

    overview = json.loads((output / "raw-plots" / "overview.json").read_text())
    sample = overview["samples"][0]
    curves = json.loads((output / "raw-plots" / "curves" / f"{UID}.json").read_text())["curves"]

    # Existing loops field stays intact and contains only lock-in 1x/2y/3x.
    assert {l["id"] for l in sample["loops"]} == {"src_lockin/0", "src_lockin/3", "src_lockin/4"}

    series_by_id = {s["id"]: s for s in sample["series"]}
    expected_ids = {
        "src_lockin/0", "src_lockin/3", "src_lockin/4",
        "src_bridge_ahe/0", "src_rt/0", "src_mr/0",
        "src_xy/0", "src_xy/1", "src_iv/0",
    }
    assert set(series_by_id) == expected_ids
    assert set(curves) == expected_ids

    # Check geometries and fields.
    assert series_by_id["src_bridge_ahe/0"]["test"] == "AHE"
    assert series_by_id["src_bridge_ahe/0"]["component"] is None
    assert series_by_id["src_bridge_ahe/0"]["geometry"] == "rxy"
    assert series_by_id["src_rt/0"]["test"] == "RT"
    assert series_by_id["src_rt/0"]["xQuantity"] == "temperature"
    assert series_by_id["src_mr/0"]["test"] == "MR"
    assert series_by_id["src_mr/0"]["geometry"] == "rxx"
    assert series_by_id["src_xy/0"]["test"] == "rotation"
    assert series_by_id["src_xy/0"]["geometry"] == "rxx"
    assert series_by_id["src_xy/0"]["fieldT"] == 8.0
    assert series_by_id["src_xy/0"]["plane"] == "XY"
    assert "planeDefaulted" not in series_by_id["src_xy/0"]
    assert series_by_id["src_xy/1"]["geometry"] == "rxy"
    assert series_by_id["src_iv/0"]["test"] == "IV"
    assert series_by_id["src_iv/0"]["xQuantity"] == "current"


def test_series_entry_missing_curve_warns_and_is_omitted(tmp_path: Path) -> None:
    library = _make_library(tmp_path)
    output = tmp_path / "public"
    add_record(library, "src_rt_noc", [{"signal": "Bridge 1", "xQuantity": "temperature"}],
               uid=UID, method="RT", device="0deg", fileName="RT_Ch1_Rxx.dat")
    result = _run_export(library, output)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "raw_plot_curve_missing" in result.stdout
    overview = json.loads((output / "raw-plots" / "overview.json").read_text())
    assert overview["samples"][0]["series"] == []


def test_corrupt_or_wrong_schema_curve_file_warns_unreadable(tmp_path: Path) -> None:
    library = _make_library(tmp_path)
    output = tmp_path / "public"
    add_record(library, "src_rt_bad", [{"signal": "Bridge 1", "xQuantity": "temperature"}],
               uid=UID, method="RT", device="0deg", fileName="RT_Ch1_Rxx.dat")
    bad_path = library / "_spinlab" / "raw_plots" / "curves" / UID / "src_rt_bad.json"
    bad_path.parent.mkdir(parents=True, exist_ok=True)
    bad_path.write_text("{not valid json")
    result = _run_export(library, output)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "raw_plot_curve_unreadable" in result.stdout
    overview = json.loads((output / "raw-plots" / "overview.json").read_text())
    assert overview["samples"][0]["series"] == []
    assert overview["samples"][0]["tests"] == {"RT": 1}


def test_exports_hct_mr_percent_iv_fit_flags_and_excludes_trashed_from_overview(tmp_path: Path) -> None:
    library = tmp_path / "library"
    (library / "_spinlab").mkdir(parents=True)
    (library / "records" / "samples" / UID).mkdir(parents=True)
    (library / "records" / "samples" / "smp_flagged").mkdir(parents=True)
    (library / "records" / "samples" / "smp_trashed").mkdir(parents=True)
    initialize_library(library)
    _write_json(library / "records" / "samples" / UID / "sample.json", {"id": "S1", "sampleUID": UID, "batchId": "PN900", "displayName": "PN900 - STO(001)"})
    _write_json(library / "records" / "samples" / "smp_flagged" / "sample.json", {
        "id": "S2", "sampleUID": "smp_flagged", "batchId": "PN900", "displayName": "PN900 - STO(110)",
        "paused": True, "needAngles": True,
    })
    _write_json(library / "records" / "samples" / "smp_trashed" / "sample.json", {
        "id": "S3", "sampleUID": "smp_trashed", "batchId": "PN900", "displayName": "PN900 - Trash",
        "deletedAt": "2026-12-20T00:00:00Z", "starred": True, "paused": True,
    })
    _write_json(library / "index" / "library_index.json", {
        "version": 2, "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z", "metadataColumnOrder": [],
        "batches": [{"id": "PN900", "displayName": "PN900", "sampleKeys": ["S1", "S2", "S3"]}],
        "samples": [
            {"id": "S1", "batchId": "PN900", "displayName": "PN900 - STO(001)", "sampleUID": UID},
            {"id": "S2", "batchId": "PN900", "displayName": "PN900 - STO(110)", "sampleUID": "smp_flagged"},
            {"id": "S3", "batchId": "PN900", "displayName": "PN900 - Trash", "sampleUID": "smp_trashed", "deletedAt": "2026-12-20T00:00:00Z"},
        ],
    })
    add_record(library, "src_ahe", [{
        "signal": "1st X", "harmonic": 1, "component": "x", "xQuantity": "field", "temperatureK": 70.0, "currentMA": 1.0,
        "loop": {"height": 1.2, "unit": "Ω", "scatter": 0.01, "ratio": 120, "centre": 0.0, "hcT": 0.35},
    }], uid=UID, method="3w", device="0deg", fileName="3w_0deg_70K.lvm")
    _add_curves(library, "src_ahe", [{"id": "0", "x": [-1.0, 0.0, 1.0], "y": [-1.0, 0.0, 1.0]}])

    add_record(library, "src_mr", [{
        "signal": "Bridge 1", "xQuantity": "field", "temperatureK": 10.0, "mrR0": 100.0,
    }], uid=UID, method="MR", device="0deg", fileName="MR_Ch1_Rxx_10K.dat")
    _add_curves(library, "src_mr", [{"id": "0", "x": [-2.0, 0.0, 2.0], "y": [102.0, 100.0, 102.0], "mr": [2.0, 0.0, 2.0]}])

    add_record(library, "src_iv", [{
        "signal": "1st X", "component": "x", "xQuantity": "current", "temperatureK": 10.0,
        "ivFit": {"slope": 0.05, "intercept": 0.001},
    }], uid=UID, method="IV", device="0deg", fileName="IV_10K.lvm")
    _add_curves(library, "src_iv", [{"id": "0", "x": [0.0, 1.0, 2.0], "y": [0.001, 0.051, 0.101]}])

    add_record(library, "src_trash", [{"signal": "Bridge 1", "xQuantity": "temperature"}],
               uid="smp_trashed", method="RT", device="0deg", fileName="RT_Ch1_Rxx.dat")
    _add_curves(library, "src_trash", [{"id": "0", "x": [10.0, 300.0], "y": [50.0, 100.0]}], uid="smp_trashed")

    output = tmp_path / "public"
    result = _run_export(library, output)
    assert result.returncode == 0, result.stdout + result.stderr

    overview = json.loads((output / "raw-plots" / "overview.json").read_text())
    by_uid = {s["uid"]: s for s in overview["samples"]}
    assert "smp_trashed" not in by_uid
    assert by_uid["smp_flagged"]["paused"] is True and by_uid["smp_flagged"]["needAngles"] is True

    s1 = by_uid[UID]
    assert s1["loops"][0]["hcT"] == 0.35
    series_by_id = {s["id"]: s for s in s1["series"]}
    assert series_by_id["src_ahe/0"]["hcT"] == 0.35
    assert series_by_id["src_mr/0"]["mrR0"] == 100.0
    assert series_by_id["src_iv/0"]["ivFit"] == {"slope": 0.05, "intercept": 0.001}

    curves = json.loads((output / "raw-plots" / "curves" / f"{UID}.json").read_text())["curves"]
    assert curves["src_mr/0"]["mr"] == [2.0, 0.0, 2.0]
    assert "mr" not in curves["src_iv/0"]


def test_malformed_curve_entry_isolates_error_and_retains_valid_siblings(tmp_path: Path) -> None:
    library = _make_library(tmp_path)
    output = tmp_path / "public"
    pair_plots = [
        {"signal": "1st X", "harmonic": 1, "component": "x", "xQuantity": "field", "temperatureK": 10.0,
         "loop": {"height": 1.0, "unit": "Ω", "scatter": 0.1, "ratio": 10, "centre": 0.0}},
        {"signal": "3rd X", "harmonic": 3, "component": "x", "xQuantity": "field", "temperatureK": 10.0,
         "loop": {"height": 2.0, "unit": "Ω", "scatter": 0.1, "ratio": 20, "centre": 0.0}},
    ]
    # 1. Missing 'y' on second curve only.
    add_record(library, "src_pair", pair_plots, uid=UID, method="3w", device="30deg")
    _add_curves(library, "src_pair", [
        {"id": "0", "x": [1.0, 2.0], "y": [3.0, 4.0]},
        {"id": "1", "x": [1.0, 2.0]},
    ])
    # 2. Non-list 'y' on second curve and a non-dict malformed entry without an id.
    add_record(library, "src_nonlist", pair_plots, uid=UID, method="3w", device="60deg")
    _add_curves(library, "src_nonlist", [
        {"id": "0", "x": [5.0, 6.0], "y": [7.0, 8.0]},
        {"id": "1", "x": [5.0, 6.0], "y": None},
        "not-a-dict",
    ])
    # 3. Whole-file corruption ('curves' is not a list).
    add_record(library, "src_corrupt", pair_plots, uid=UID, method="3w", device="90deg")
    _write_json(
        library / "_spinlab" / "raw_plots" / "curves" / UID / "src_corrupt.json",
        {"schema": "spinlab.raw-plot-curves/v1", "sourceID": "src_corrupt", "sampleUID": UID, "curves": "bad"},
    )

    result = _run_export(library, output)
    assert result.returncode == 0, result.stdout + result.stderr

    overview = json.loads((output / "raw-plots" / "overview.json").read_text())
    sample = overview["samples"][0]
    assert {l["id"] for l in sample["loops"]} == {"src_pair/0", "src_nonlist/0"}
    assert {s["id"] for s in sample["series"]} == {"src_pair/0", "src_nonlist/0"}
    curves = json.loads((output / "raw-plots" / "curves" / f"{UID}.json").read_text())["curves"]
    assert curves == {
        "src_pair/0": {"x": [1.0, 2.0], "y": [3.0, 4.0]},
        "src_nonlist/0": {"x": [5.0, 6.0], "y": [7.0, 8.0]},
    }

    report = json.loads((output / "data" / "export_report.json").read_text())
    unreadable = [w["asset_key"] for w in report["warnings"] if w["code"] == "raw_plot_curve_unreadable"]
    assert unreadable.count(f"index/{UID}/src_pair.json") == 1
    assert unreadable.count(f"index/{UID}/src_nonlist.json") == 1
    assert unreadable.count(f"index/{UID}/src_corrupt.json") == 2

