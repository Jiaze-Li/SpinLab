"""Raw-value plots on the web: sorted lists, pictures sent once, and what the Sample page shows of them (#604)."""
from __future__ import annotations

import functools
import hashlib
import json
import shutil
import sys
import threading
from pathlib import Path

import pytest

from library_fixture import initialize_library

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_web_library_page as page_check  # noqa: E402
from test_export_static_library_chart_assets import _run_export, _write_json  # noqa: E402
from web_library_export.raw_plots import FAIL_RAW_PLOT_COUNT, raw_plot_limits, temperature_group  # noqa: E402

UID = "smp_one"
# A 1x1 PNG; the text after it makes each picture its own.
PNG = bytes.fromhex(
    "89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d49444154789c6360000002000001e221bc330000000049454e44ae426082"
)


def add_record(library: Path, source: str, plots: list[dict], *, uid: str = UID, **facts) -> Path:
    root = library / "_spinlab" / "raw_plots"
    entries = []
    for number, plot in enumerate(plots):
        data = PNG + f"{source}{number}".encode()
        image = f"{number}.png"
        picture = root / "images" / uid / source / image
        picture.parent.mkdir(parents=True, exist_ok=True)
        picture.write_bytes(data)
        entries.append({"id": str(number), "image": image, "sha256": hashlib.sha256(data).hexdigest(), "segment": 1, "segments": 1, "review": [], **plot})
    record = {"schema": "spinlab.raw-plots/v1", "sourceID": source, "sampleUID": uid, "fileName": f"{source}.lvm", "plots": entries, "notDrawn": [], **facts}
    _write_json(root / "index" / uid / f"{source}.json", record)
    return root / "index" / uid / f"{source}.json"


@pytest.fixture
def library(tmp_path: Path) -> Path:
    root = tmp_path / "library"
    initialize_library(root)
    _write_json(root / "index" / "library_index.json", {
        "version": 1, "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z", "metadataColumnOrder": [],
        "batches": [{"id": "PN900", "displayName": "PN900", "sampleKeys": ["S1", "S2"]}],
        "samples": [{"id": "S1", "batchId": "PN900", "displayName": "PN900 - STO(001)", "sampleUID": UID},
                    {"id": "S2", "batchId": "PN900", "displayName": "PN900 - STO(111)", "sampleUID": "smp_two"}],
    })
    x, y = {"signal": "2nd X", "harmonic": 3, "xQuantity": "field"}, {"signal": "1st X", "harmonic": 1, "xQuantity": "field"}
    add_record(root, "src_warm", [{**x, "temperatureK": 80.01}, {**y, "temperatureK": 80.01}], method="3w", device="120deg")
    add_record(root, "src_cold", [{**y, "temperatureK": 10.02, "review": ["only <3 points"]}], method="3w", device="30deg")
    add_record(root, "src_cool", [{**y, "temperatureK": None, "segment": 2, "segments": 2}], method="3w", device="30deg", temperatureK=10)
    add_record(root, "src_rt", [{"signal": "R", "temperatureK": None, "xQuantity": "temperature"}], method="RT", device="wafer")
    add_record(root, "src_gone", [y], uid="smp_unknown", method="3w")
    return root


def add_loop(library: Path, source: str, harmonic: int | None, component: str, *, uid: str = UID, loop: dict | None = None, **facts) -> dict:
    """One field sweep with its curve, as `raw-plots draw` stores it."""
    plot = {"signal": f"{harmonic}w {component}", "component": component, "temperatureK": 10.01, "currentMA": 0.71, "xQuantity": "field",
            "loop": loop or {"height": -2.5, "unit": "Ω", "scatter": 0.1, "ratio": 50, "centre": 3e-5}, "origins": {"device": "fileName", "harmonic": "mapping"}}
    if harmonic is not None:
        plot["harmonic"] = harmonic
    add_record(library, source, [plot], uid=uid, **{"method": "3w", "device": "30deg", "measuredAt": "2026-01-02T00:00:00Z", **facts})
    curve = {"id": "0", "x": [1.0, 0.0, -1.0, 0.0, 1.0], "y": [1.25e-5, 2e-5, 3.75e-5, 4e-5, 5e-5]}
    _write_json(library / "_spinlab" / "raw_plots" / "curves" / uid / f"{source}.json",
                {"schema": "spinlab.raw-plot-curves/v1", "sourceID": source, "sampleUID": uid, "curves": [curve]})
    return curve


def overview(output: Path) -> dict:
    return json.loads((output / "raw-plots" / "overview.json").read_text())


def test_the_overview_gets_every_loop_with_its_labels_and_unchanged_curve(library: Path, tmp_path: Path) -> None:
    curves = {(h, c): add_loop(library, f"src_{h}{c}", h, c) for h, c in [(1, "x"), (2, "y"), (3, "x"), (3, "y"), (2, "x")]}
    add_loop(library, "src_unknown", None, "x")
    add_loop(library, "src_device", 3, "x", device=None)
    add_loop(library, "src_other", 3, "x", uid="smp_two", device="0deg")
    output = tmp_path / "public"
    export(library, output)
    samples = {s["uid"]: s for s in overview(output)["samples"]}
    assert set(samples) == {UID, "smp_two"} and samples[UID]["id"] == "S1" and samples[UID]["name"] == "PN900 - STO(001)" and samples[UID]["batch"] == "PN900"
    loops = {loop["id"]: loop for loop in samples[UID]["loops"]}
    # 1ω and 3ω read X, 2ω reads Y; what has no harmonic or device is passed on, not dropped.
    assert set(loops) == {f"{s}/0" for s in ("src_1x", "src_2y", "src_3x", "src_unknown", "src_device")}
    third = loops["src_3x/0"]
    assert (third["harmonic"], third["component"], third["device"], third["temperatureK"], third["currentMA"]) == (3, "x", "30deg", 10.01, 0.71)
    assert (third["deltaR"], third["unit"], third["ratio"], third["centre"], third["measuredAt"]) == (-2.5, "Ω", 50, 3e-5, "2026-01-02T00:00:00Z")
    assert third["origins"] == {"device": "fileName", "harmonic": "mapping"} and third["file"] == "src_3x.lvm"
    assert loops["src_unknown/0"]["harmonic"] is None and loops["src_device/0"]["device"] is None
    published = json.loads((output / "raw-plots" / "curves" / f"{UID}.json").read_text())["curves"]
    assert set(published) == set(loops)
    assert published["src_3x/0"] == {"x": curves[3, "x"]["x"], "y": curves[3, "x"]["y"]}
    pictures_by_id = {p["id"]: p for p in json.loads((output / "raw-plots" / "samples" / f"{UID}.json").read_text())["plots"] if "id" in p}
    assert set(loops) < set(pictures_by_id), "every loop finds its recorded picture"


def test_every_recorded_plot_says_which_test_it_is_without_test_review(library: Path, tmp_path: Path) -> None:
    add_loop(library, "src_third", 3, "x")
    add_loop(library, "src_open", None, "x", method="unknown")
    even = add_loop(library, "src_even", 1, "x")
    even["x"] = [b / 10 for b in range(-30, 31)] + [b / 10 for b in range(30, -31, -1)]
    even["y"] = [b * b for b in even["x"]]
    _write_json(library / "_spinlab" / "raw_plots" / "curves" / UID / "src_even.json",
                {"schema": "spinlab.raw-plot-curves/v1", "sourceID": "src_even", "sampleUID": UID, "curves": [even]})
    add_record(library, "src_heat", [{"signal": "Bridge 1", "xQuantity": "temperature"}], method="RT")
    output = tmp_path / "public"
    export(library, output)
    plots = {p["id"]: p for p in json.loads((output / "raw-plots" / "samples" / f"{UID}.json").read_text())["plots"]}
    loops = {p["id"]: p for p in overview(output)["samples"][0]["loops"]}
    assert plots["src_heat/0"]["test"] == "RT" and "testReview" not in plots["src_heat/0"] and plots["src_heat/0"]["review"] == []
    for entries in (plots, loops):
        assert entries["src_third/0"]["test"] == "AHE" and "testReview" not in entries["src_third/0"] and entries["src_third/0"]["review"] == []
        assert entries["src_open/0"]["test"] is None and "testReview" not in entries["src_open/0"] and entries["src_open/0"]["review"] == []
        assert entries["src_even/0"]["test"] == "AHE" and "testReview" not in entries["src_even/0"] and entries["src_even/0"]["review"] == []


def test_a_loop_with_a_large_jump_is_exported_unmarked_with_numbers_unchanged(library: Path, tmp_path: Path) -> None:
    for name, stray in (("src_clean", 0.0), ("src_stray", 9.0)):
        curve = add_loop(library, name, 3, "x")
        curve["x"] = [b / 10 for b in range(-30, 31)] + [b / 10 for b in range(30, -31, -1)]
        curve["y"] = [(1 if b > 1 else -1) + 0.01 * ((i * 7919) % 13) for i, b in enumerate(curve["x"])]
        curve["y"][75] += stray
        _write_json(library / "_spinlab" / "raw_plots" / "curves" / UID / f"{name}.json",
                    {"schema": "spinlab.raw-plot-curves/v1", "sourceID": name, "sampleUID": UID, "curves": [curve]})
    output = tmp_path / "public"
    export(library, output)
    loops = {loop["id"]: loop for loop in overview(output)["samples"][0]["loops"]}
    assert "stray" not in loops["src_stray/0"] and loops["src_stray/0"]["review"] == []
    assert "stray" not in loops["src_clean/0"] and loops["src_clean/0"]["review"] == []
    assert loops["src_stray/0"]["deltaR"] == -2.5
    assert json.loads((output / "raw-plots" / "curves" / f"{UID}.json").read_text())["curves"]["src_stray/0"]["y"] == curve["y"]


def test_the_overview_names_every_sample_with_plots_and_its_tests(library: Path, tmp_path: Path) -> None:
    add_record(library, "src_mr", [{"signal": "Bridge 1", "xQuantity": "field"}, {"signal": "Bridge 2", "xQuantity": "field"}], uid="smp_two", method="MR",
               measuredAt="2026-03-01T00:00:00Z")
    add_record(library, "src_heat", [{"signal": "Bridge 1", "xQuantity": "temperature"}], uid="smp_two", method="RT", measuredAt="2026-01-01T00:00:00Z")
    add_record(library, "src_what", [{"signal": "R"}], uid="smp_two", method="unknown")
    output = tmp_path / "public"
    export(library, output)
    two = {s["uid"]: s for s in overview(output)["samples"]}["smp_two"]
    assert two["tests"] == {"MR": 1, "RT": 1, "unknown": 1} and two["loops"] == [] and two["newest"] == "2026-03-01T00:00:00Z"
    stamp = two["stamp"]
    add_record(library, "src_more", [{"signal": "R", "xQuantity": "temperature"}], uid="smp_two", method="RT")
    export(library, output)
    assert {s["uid"]: s for s in overview(output)["samples"]}["smp_two"]["stamp"] != stamp


def test_stars_come_from_the_samples_in_the_library(library: Path, tmp_path: Path) -> None:
    add_loop(library, "src_a", 3, "x")
    add_loop(library, "src_b", 3, "x", uid="smp_two")
    _write_json(library / "records" / "samples" / UID / "sample.json", {"id": "S1", "sampleUID": UID, "starred": True})
    _write_json(library / "records" / "samples" / "smp_two" / "sample.json", {"id": "S2", "sampleUID": "smp_two"})
    output = tmp_path / "public"
    export(library, output)
    assert {s["uid"]: s.get("starred") for s in overview(output)["samples"]} == {UID: True, "smp_two": None}
    assert "libraryId" in overview(output)


def test_a_star_is_kept_for_a_sample_without_any_plot(library: Path, tmp_path: Path) -> None:
    add_loop(library, "src_a", 3, "x")
    _write_json(library / "records" / "samples" / "smp_two" / "sample.json", {"id": "S2", "sampleUID": "smp_two", "starred": True})
    output = tmp_path / "public"
    export(library, output)
    other = {s["uid"]: s for s in overview(output)["samples"]}["smp_two"]
    assert other["starred"] and other["loops"] == [] and other["tests"] == {} and other["newest"] == ""


def test_a_loop_without_its_curve_is_reported_and_new_data_only_adds(library: Path, tmp_path: Path) -> None:
    add_loop(library, "src_a", 3, "x")
    output = tmp_path / "public"
    export(library, output)
    before = overview(output)["samples"][0]["loops"]
    add_loop(library, "src_b", 3, "x", device="77deg", loop={"unit": "V", "centre": 0, "absent": "half a sweep"})
    export(library, output)
    after = overview(output)["samples"][0]["loops"]
    assert [loop for loop in after if loop["id"] == "src_a/0"] == before
    added = next(loop for loop in after if loop["id"] == "src_b/0")
    assert added["device"] == "77deg" and added["deltaR"] is None and added["absent"] == "half a sweep"
    (library / "_spinlab" / "raw_plots" / "curves" / UID / "src_b.json").unlink()
    assert "raw_plot_curve_missing" in export(library, output)
    assert [loop["id"] for loop in overview(output)["samples"][0]["loops"]] == ["src_a/0"]


def export(library: Path, output: Path) -> str:
    result = _run_export(library, output)
    assert result.returncode == 0, result.stdout + result.stderr
    return result.stdout


def pictures(output: Path) -> dict[str, int]:
    return {path.stem: path.stat().st_mtime_ns for path in (output / "raw-plots" / "images").rglob("*.png")}


def test_lists_are_sorted_and_only_published_samples_have_one(library: Path, tmp_path: Path) -> None:
    output = tmp_path / "public"
    export(library, output)
    assert [path.name for path in (output / "raw-plots" / "samples").iterdir()] == [f"{UID}.json"]
    plots = json.loads((output / "raw-plots" / "samples" / f"{UID}.json").read_text())["plots"]
    assert [(p["method"], p["temperatureK"], p["device"], p["harmonic"], p["signal"]) for p in plots] == [
        ("3w", 10.0, "30deg", 1, "1st X"), ("3w", 10.02, "30deg", 1, "1st X"),
        ("3w", 80.01, "120deg", 1, "1st X"), ("3w", 80.01, "120deg", 3, "2nd X"), ("RT", None, "wafer", None, "R"),
    ]
    assert plots[0]["review"] == [] and plots[0]["part"] == [2, 2]
    assert all((output / "raw-plots" / p["image"]).is_file() for p in plots) and len(pictures(output)) == 5
    counts = [s.get("rawPlotCount") for s in json.loads((output / "data" / "library.json").read_text())["samples"]]
    assert counts == [5, None]


def test_only_what_accompanies_the_signal_of_the_same_file_is_folded(library: Path, tmp_path: Path) -> None:
    def lockin(harmonic: int | None, component: str) -> dict:
        return {"signal": f"{harmonic} {component}", "component": component, "xQuantity": "field", **({"harmonic": harmonic} if harmonic else {})}
    add_record(library, "src_f1", [lockin(n, c) for n in (1, 2, 3, None) for c in "xy"], uid="smp_two", method="3w")
    add_record(library, "src_f2", [lockin(3, "y")], uid="smp_two", method="3w")
    add_record(library, "src_f3", [{"signal": name, "xQuantity": "position"} for name in ("HeightRetrace", "PhaseRetrace")], uid="smp_two")
    add_record(library, "src_f4", [{"signal": name, "xQuantity": "field"} for name in ("Bridge 1", "Bridge 2")], uid="smp_two", method="MR")
    export(library, tmp_path / "public")
    plots = json.loads((tmp_path / "public" / "raw-plots" / "samples" / "smp_two.json").read_text())["plots"]
    assert len(plots) == 13
    assert sorted((p["file"], p["signal"]) for p in plots if p.get("beside")) == [
        ("src_f1.lvm", "1 y"), ("src_f1.lvm", "2 x"), ("src_f1.lvm", "3 y"), ("src_f3.lvm", "PhaseRetrace")]


def test_a_second_export_adds_only_new_pictures_and_drops_unused_ones(library: Path, tmp_path: Path) -> None:
    output = tmp_path / "public"
    export(library, output)
    before = pictures(output)
    add_record(library, "src_new", [{"signal": "1st X", "harmonic": 1, "temperatureK": 5}], method="2w", device="0deg")
    (library / "_spinlab" / "raw_plots" / "index" / UID / "src_rt.json").unlink()
    assert "5 pictures, 1 new" in export(library, output)
    after = pictures(output)
    assert len(set(after) - set(before)) == 1 and len(set(before) - set(after)) == 1
    assert all(after[name] == before[name] for name in set(after) & set(before)), "a known picture is not written again"
    shutil.rmtree(library / "_spinlab" / "raw_plots")
    export(library, output)
    assert not (output / "raw-plots").exists()


def test_damage_is_reported_and_a_wrong_picture_stops_the_export(library: Path, tmp_path: Path) -> None:
    output = tmp_path / "public"
    root = library / "_spinlab" / "raw_plots"
    (root / "index" / UID / "src_cold.json").write_text("{")
    (root / "images" / UID / "src_rt" / "0.png").unlink()
    printed = export(library, output)
    assert "raw_plot_record_unreadable" in printed and "raw_plot_picture_missing" in printed
    (root / "images" / UID / "src_warm" / "0.png").write_bytes(b"other")
    shutil.rmtree(output)
    assert _run_export(library, output).returncode != 0


def test_a_published_picture_changed_in_place_is_written_again(library: Path, tmp_path: Path) -> None:
    """The name of a published picture is its digest: other bytes of the same length under it are not that picture."""
    output = tmp_path / "public"
    export(library, output)
    published = sorted((output / "raw-plots" / "images").rglob("*.png"))[0]
    good = published.read_bytes()
    damaged = good[:-1] + bytes([good[-1] ^ 1])
    published.write_bytes(damaged)
    assert "5 pictures, 1 new" in export(library, output)
    assert published.read_bytes() == good
    assert "5 pictures, 0 new" in export(library, output)

    # With no trustworthy original either, the export stops instead of leaving the wrong picture as a success.
    published.write_bytes(damaged)
    originals = [path for path in (library / "_spinlab" / "raw_plots" / "images").rglob("*.png") if path.read_bytes() == good]
    originals[0].write_bytes(damaged)
    assert _run_export(library, output).returncode != 0


def test_a_curve_changed_after_drawing_is_not_published_and_one_without_a_digest_is_named(library: Path, tmp_path: Path) -> None:
    for source in ("src_good", "src_changed", "src_old"):
        add_loop(library, source, 3, "x")
    root = library / "_spinlab" / "raw_plots"
    for source in ("src_good", "src_changed"):
        record = root / "index" / UID / f"{source}.json"
        digest = hashlib.sha256((root / "curves" / UID / f"{source}.json").read_bytes()).hexdigest()
        _write_json(record, {**json.loads(record.read_text()), "curvesSHA256": digest})
    path = root / "curves" / UID / "src_changed.json"
    stored = json.loads(path.read_text())
    stored["curves"][0]["y"][0] = 9.25e-5  # one number, still a valid curve
    _write_json(path, stored)

    output = tmp_path / "public"
    export(library, output)
    published = json.loads((output / "raw-plots" / "curves" / f"{UID}.json").read_text())["curves"]
    assert set(published) == {"src_good/0", "src_old/0"}
    warnings = json.loads((output / "data" / "export_report.json").read_text())["warnings"]
    changed = [w for w in warnings if w["code"] == "raw_plot_curve_digest_mismatch"]
    assert [w["asset_key"] for w in changed] == [f"index/{UID}/src_changed.json"]
    unverified = [w for w in warnings if w["code"] == "raw_plot_curves_unverified"]
    assert len(unverified) == 1 and unverified[0]["value"] == 1, "an old record says so once, not as verified"


def test_limits_and_temperatures() -> None:
    assert raw_plot_limits(FAIL_RAW_PLOT_COUNT)[1] == [] and raw_plot_limits(FAIL_RAW_PLOT_COUNT + 1)[1]
    assert [temperature_group(v) for v in (10.02, 2.5, 1.9, 300.4, 300.6, None)] == [10.02, 2.5, 1.9, 300.4, 300.6, None]


def test_missing_temperature_is_recovered_from_filename_for_field_sweeps(library: Path, tmp_path: Path) -> None:
    cases = [
        ("src_pn80_60", "20260627224321_PN80_001_60deg_ahe_Position_0.000000 degree_Iac_0.001000 A_T_50.000 K_Vg_0.000000 V_Ig_0.000000 A.lvm", "field", 50.0),
        ("src_pn80_150", "20260627221526_PN80_001_150deg_ahe_Position_0.000000 degree_Iac_0.001000 A_T_50.003 K_Vg_0.000000 V_Ig_0.000000 A.lvm", "field", 50.003),
        ("src_sl136", "AHE_device5_2mA_300K_20251119164332.lvm", "field", 300.0),
        ("src_no_temp", "AHE_device1_2mA.lvm", "field", None),
        ("src_rt_name", "RT_sample_300K_sweep.lvm", "temperature", None),
    ]
    for source, file_name, x_qty, _ in cases:
        plot = {"signal": "1w x", "component": "x", "harmonic": 1, "temperatureK": None, "currentMA": 1.0, "xQuantity": x_qty,
                "loop": {"height": 1.0, "unit": "Ω", "scatter": 0.1, "ratio": 10, "centre": 0.0}}
        add_record(library, source, [plot], fileName=file_name, method="ahe" if x_qty == "field" else "RT", device="60deg", temperatureK=None)
        if x_qty == "field":
            _write_json(library / "_spinlab" / "raw_plots" / "curves" / UID / f"{source}.json",
                        {"schema": "spinlab.raw-plot-curves/v1", "sourceID": source, "sampleUID": UID,
                         "curves": [{"id": "0", "x": [-1.0, 0.0, 1.0], "y": [-1.0, 0.0, 1.0]}]})
    output = tmp_path / "public"
    export(library, output)
    sample = next(s for s in overview(output)["samples"] if s["uid"] == UID)
    loops = {l["id"]: l["temperatureK"] for l in sample["loops"]}
    series = {e["id"]: e["temperatureK"] for e in sample["series"]}
    plots = {p["id"]: p["temperatureK"] for p in json.loads((output / "raw-plots" / "samples" / f"{UID}.json").read_text())["plots"]}
    for source, _, x_qty, expected in cases:
        pid = f"{source}/0"
        if x_qty == "field":
            assert loops[pid] == expected, (source, loops[pid])
            assert series[pid] == expected, (source, series[pid])
        assert plots[pid] == expected, (source, plots[pid])


def test_curve_file_identity_mismatch_is_rejected_without_affecting_siblings(library: Path, tmp_path: Path) -> None:
    add_loop(library, "src_a", 3, "x", uid=UID)
    add_loop(library, "src_c", 3, "x", uid=UID)
    valid_curve = add_loop(library, "src_valid", 3, "x", uid=UID)
    other_curve = add_loop(library, "src_b", 3, "x", uid="smp_two", device="0deg")
    curves_dir = library / "_spinlab" / "raw_plots" / "curves" / UID
    # Swap src_a to carry smp_two/src_b identity and src_c to carry a different sourceID, both with plot ID "0".
    _write_json(curves_dir / "src_a.json", {
        "schema": "spinlab.raw-plot-curves/v1", "sourceID": "src_b", "sampleUID": "smp_two",
        "curves": [{"id": "0", "x": [9.0, 8.0], "y": [99.0, 88.0]}],
    })
    _write_json(curves_dir / "src_c.json", {
        "schema": "spinlab.raw-plot-curves/v1", "sourceID": "src_other", "sampleUID": UID,
        "curves": [{"id": "0", "x": [7.0, 6.0], "y": [77.0, 66.0]}],
    })
    output = tmp_path / "public"
    export(library, output)
    report = json.loads((output / "data" / "export_report.json").read_text())
    mismatches = [w for w in report["warnings"] if w["code"] == "raw_plot_curve_identity_mismatch"]
    assert {w["asset_key"] for w in mismatches} == {f"index/{UID}/src_a.json", f"index/{UID}/src_c.json"}
    samples = {s["uid"]: s for s in overview(output)["samples"]}
    assert {l["id"] for l in samples[UID]["loops"]} == {"src_valid/0"}
    assert {s["id"] for s in samples[UID]["series"]} == {"src_valid/0"}
    assert {l["id"] for l in samples["smp_two"]["loops"]} == {"src_b/0"}
    one_curves = json.loads((output / "raw-plots" / "curves" / f"{UID}.json").read_text())["curves"]
    two_curves = json.loads((output / "raw-plots" / "curves" / "smp_two.json").read_text())["curves"]
    assert one_curves == {"src_valid/0": {"x": valid_curve["x"], "y": valid_curve["y"]}}
    assert two_curves == {"src_b/0": {"x": other_curve["x"], "y": other_curve["y"]}}


def test_index_record_with_mismatched_source_id_is_rejected(library: Path, tmp_path: Path) -> None:
    add_loop(library, "src_valid", 3, "x", uid=UID)
    add_loop(library, "src_wrong_id", 3, "x", uid=UID)
    record_path = library / "_spinlab" / "raw_plots" / "index" / UID / "src_wrong_id.json"
    record = json.loads(record_path.read_text())
    record["sourceID"] = "src_other"
    _write_json(record_path, record)
    output = tmp_path / "public"
    export(library, output)
    report = json.loads((output / "data" / "export_report.json").read_text())
    unreadable = [w for w in report["warnings"] if w["code"] == "raw_plot_record_unreadable"]
    assert {w["asset_key"] for w in unreadable} == {f"index/{UID}/src_wrong_id.json"}
    sample_plots = json.loads((output / "raw-plots" / "samples" / f"{UID}.json").read_text())["plots"]
    assert all(not p["id"].startswith(("src_wrong_id/", "src_other/")) for p in sample_plots)
    sample_ov = next(s for s in overview(output)["samples"] if s["uid"] == UID)
    assert {l["id"] for l in sample_ov["loops"]} == {"src_valid/0"}
    assert {s["id"] for s in sample_ov["series"]} == {"src_valid/0"}
    curves = json.loads((output / "raw-plots" / "curves" / f"{UID}.json").read_text())["curves"]
    assert set(curves) == {"src_valid/0"}


PAGE_SCRIPT = """
<script>
window.addEventListener("load", async () => {
  const until = async (test) => { for (let i = 0; i < 200 && !test(); i += 1) await new Promise((r) => setTimeout(r, 25)); };
  const texts = (selector) => [...document.querySelectorAll(selector)].map((n) => n.textContent.trim().replace(/\\s+/g, " "));
  const seen = () => ({ methods: texts(".raw-plot-test"), temperatures: texts(".raw-plot-temperature summary"), angles: texts(".raw-plot-temperature h3"), signals: texts(".raw-plot-signal"), review: texts(".raw-plot-review") });
  const out = {};
  await until(() => document.querySelector(".raw-plot-card"));
  out.first = seen();
  out.empty = texts("#charts-body > .muted");
  out.row = texts(".sample-row.selected .sample-row-charts");
  document.querySelector("[data-raw-plot='1']").click();
  out.lightbox = document.querySelector("#lightbox-image").getAttribute("src");
  document.querySelector("#lightbox-close").click();
  document.querySelector("[data-raw-test='RT']").click();
  out.rt = seen();
  document.querySelector("[data-sample-key='S2']").click();
  await new Promise((r) => setTimeout(r, 300));
  out.other = { sections: document.querySelectorAll(".raw-plots").length, text: texts("#charts-body > .muted") };
  const pre = document.createElement("pre");
  pre.id = "check-result";
  pre.textContent = JSON.stringify(out);
  document.body.append(pre);
});
</script>
"""


def test_the_sample_page_sorts_the_plots_and_opens_them(library: Path, tmp_path: Path) -> None:
    chrome = page_check.find_chrome()
    if chrome is None:
        pytest.skip("no headless browser")
    output = tmp_path / "public"
    export(library, output)
    page = (output / "index.html").read_text().replace("</body>", PAGE_SCRIPT + "</body>")
    (output / "page.html").write_text(page)
    server = page_check._PageCheckServer(("127.0.0.1", 0), functools.partial(page_check._QuietHandler, directory=str(output)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        dom = page_check.load_page(chrome, f"http://127.0.0.1:{server.server_address[1]}/page.html?view=library&sample=S1", "the Sample page", tmp_path)
    finally:
        server.shutdown()
    seen = page_check.extract_result(dom)
    assert seen, "the page script did not finish"
    assert seen["first"]["methods"] == ["AHE 4", "R–T 1"]
    assert seen["first"]["temperatures"] == ["AHE · 10 K 1 plot · 30°", "AHE · 10.02 K 1 plot · 30°", "AHE · 80.01 K 2 plots · 120°"] and seen["first"]["angles"] == ["30°", "30°", "120°"]
    assert seen["first"]["signals"] == ["1ω · 1st X · part 2 of 2", "1ω · 1st X", "1ω · 1st X", "3ω · 2nd X"]
    assert seen["first"]["review"] == []
    assert seen["empty"] == [] and seen["row"] == ["5"]
    assert seen["lightbox"].startswith("./raw-plots/images/")
    assert seen["rt"]["temperatures"] == ["R–T · No fixed temperature 1 plot · Wafer"] and seen["rt"]["signals"] == ["R"]
    assert seen["other"] == {"sections": 0, "text": ["No chart images were exported for this sample."]}


def test_swift_condition_groups_passthrough_and_stale_warning(library: Path, tmp_path: Path) -> None:
    add_loop(library, "src_f1", 3, "x", device="0deg", fingerprint="fp1")
    add_loop(library, "src_f2", 3, "x", device="30deg", fingerprint="fp2")
    for src, freq in [("src_f1", 13.7), ("src_f2", 137.0)]:
        rec_path = library / "_spinlab" / "raw_plots" / "index" / UID / f"{src}.json"
        rec = json.loads(rec_path.read_text())
        rec["plots"][0]["frequencyHz"] = freq
        _write_json(rec_path, rec)
    # Record fingerprints matching the fixture records created in `library`
    fps = {}
    for p in (library / "_spinlab" / "raw_plots" / "index" / UID).glob("*.json"):
        rec = json.loads(p.read_text())
        if isinstance(rec.get("fingerprint"), str):
            fps[p.stem] = rec["fingerprint"]
    groups_file = library / "_spinlab" / "raw_plots" / "groups" / f"{UID}.json"
    _write_json(groups_file, {
        "schema": "spinlab.raw-plots-groups/v1",
        "sampleUID": UID,
        "methodVersion": 6,
        "sourceFingerprints": fps,
        "groups": [
            {"groupID": "g_0", "excitationGroupID": "ex_0", "temperatureK": 10.01, "currentMA": 0.71, "frequencyHz": 13.7, "plotIDs": ["src_f1/0"], "harmonics": {"3": {"harmonic": 3, "unit": "Ω", "spread": 0.35}}},
            {"groupID": "g_1", "excitationGroupID": "ex_1", "temperatureK": 10.01, "currentMA": 0.71, "frequencyHz": 137.0, "plotIDs": ["src_f2/0"], "harmonics": {"3": {"harmonic": 3, "unit": "Ω", "spread": None}}},
        ],
        "unplaced": [],
    })
    output = tmp_path / "public"
    export(library, output)
    sample = next(s for s in overview(output)["samples"] if s["uid"] == UID)
    assert len(sample["conditionGroups"]) == 2
    assert sample["conditionGroups"][0]["harmonics"]["3"]["spread"] == 0.35
    by_id = {l["id"]: l for l in sample["loops"]}
    assert by_id["src_f1/0"]["frequencyHz"] == 13.7
    assert by_id["src_f1/0"]["conditionGroupID"] == "g_0"
    assert by_id["src_f2/0"]["conditionGroupID"] == "g_1"

    # Mutate fingerprint to verify stale warning
    stale_doc = json.loads(groups_file.read_text())
    stale_doc["sourceFingerprints"]["src_f1"] = "stale_fp"
    _write_json(groups_file, stale_doc)
    out = export(library, tmp_path / "public_stale")
    assert "raw_plot_groups_stale" in out


def test_non_dict_plot_and_non_list_plots_warn_without_crashing(library: Path, tmp_path: Path) -> None:
    add_loop(library, "src_good", 3, "x", device="0deg")
    # Record with non-list `plots`
    bad_list_path = library / "_spinlab" / "raw_plots" / "index" / UID / "src_bad_list.json"
    _write_json(bad_list_path, {
        "schema": "spinlab.raw-plots/v1",
        "sourceID": "src_bad_list",
        "sampleUID": UID,
        "plots": "not-a-list",
    })
    # Record with a non-dict element inside `plots`
    bad_elem_path = library / "_spinlab" / "raw_plots" / "index" / UID / "src_bad_elem.json"
    _write_json(bad_elem_path, {
        "schema": "spinlab.raw-plots/v1",
        "sourceID": "src_bad_elem",
        "sampleUID": UID,
        "plots": ["not-a-dict"],
    })
    output = tmp_path / "public"
    out = export(library, output)
    assert "raw_plot_record_unreadable" in out
    sample = next(s for s in overview(output)["samples"] if s["uid"] == UID)
    assert [l["id"] for l in sample["loops"]] == ["src_good/0"]


def test_curve_length_mismatch_and_duplicate_id_rejected(library: Path, tmp_path: Path) -> None:
    add_loop(library, "src_good", 3, "x", device="0deg")
    add_loop(library, "src_mismatch", 3, "x", device="30deg")
    add_loop(library, "src_dup", 3, "x", device="60deg")

    mismatch_curve = library / "_spinlab" / "raw_plots" / "curves" / UID / "src_mismatch.json"
    _write_json(mismatch_curve, {
        "schema": "spinlab.raw-plot-curves/v1",
        "sourceID": "src_mismatch",
        "sampleUID": UID,
        "curves": [{"id": "0", "x": [0.0, 1.0], "y": [1.0]}],
    })
    dup_curve = library / "_spinlab" / "raw_plots" / "curves" / UID / "src_dup.json"
    _write_json(dup_curve, {
        "schema": "spinlab.raw-plot-curves/v1",
        "sourceID": "src_dup",
        "sampleUID": UID,
        "curves": [
            {"id": "0", "x": [0.0, 1.0], "y": [1.0, 2.0]},
            {"id": "0", "x": [0.0, 1.0], "y": [3.0, 4.0]},
        ],
    })
    output = tmp_path / "public"
    out = export(library, output)
    assert "raw_plot_curve_unreadable" in out
    sample = next(s for s in overview(output)["samples"] if s["uid"] == UID)
    assert [l["id"] for l in sample["loops"]] == ["src_good/0"]
