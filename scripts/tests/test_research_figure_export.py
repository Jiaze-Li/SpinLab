"""Tests for scripts/research_figure_export.py: the data table and plotting script behind each standard figure.

The figure data files here have the exact shape SpinLab writes (`ThreeOmegaStandardFigureContract.FigureData`,
`spinlab.figure-data/v1`). Run: python3 -m pytest -q scripts/tests/test_research_figure_export.py
"""
from __future__ import annotations

import csv
import importlib.util
import json
import runpy
import subprocess
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "research_figure_export.py"


def loop_data(figure_id: str = "fig_loop") -> dict:
    field = [-1.0, -0.5, 0.0, 0.5, 1.0]
    return {
        "schema": "spinlab.figure-data/v1", "figureID": figure_id, "kind": "loopOverlay", "view": "fit",
        "units": {"field": "T", "signal": "ohm", "temperature": "K"},
        "curves": [
            {"role": "sweep", "label": "0° up", "device": "0deg", "datasetID": "dst_a", "revision": 1, "branch": "up", "run": 0,
             "x": field, "y": [-0.0021, -0.0019999999999999996, 0.0001, 0.00201, 0.0021]},
            {"role": "sweep", "label": "0° down", "device": "0deg", "datasetID": "dst_a", "revision": 1, "branch": "down", "run": 0,
             "x": field[::-1], "y": [0.0021, 0.002, -0.0001, -0.002, -0.0021]},
            {"role": "sweep", "label": "30° up", "device": "30deg", "datasetID": "dst_b", "revision": 2, "branch": "up", "run": 0,
             "x": field, "y": [-0.001, -0.001, 0.0, 0.001, 0.001]},
            {"role": "hfe", "label": "0° HFE", "device": "0deg", "datasetID": "dst_a", "revision": 1, "branch": "positive",
             "run": None, "x": [0.0, 1.0], "y": [0.002, 0.0021]},
        ],
        "sweeps": [
            {"datasetID": "dst_a", "revision": 1, "device": "0deg", "temperatureK": 30.0, "currentRmsA": 0.002,
             "frequencyHz": 17.0, "raheHFEOhm": 0.002, "raheWAOhm": 0.00199, "hcT": 0.25, "warnings": []},
            {"datasetID": "dst_b", "revision": 2, "device": "30deg", "temperatureK": 30.0, "currentRmsA": 0.002,
             "frequencyHz": None, "raheHFEOhm": None, "raheWAOhm": 0.001, "hcT": None, "warnings": ["too few high-field points"]},
        ],
        "absent": ["30° at 30 K: R_AHE(3ω) by HFE does not exist"], "notes": [],
    }


def vs_t_data(figure_id: str = "fig_rahe") -> dict:
    return {
        "schema": "spinlab.figure-data/v1", "figureID": figure_id, "kind": "raheVsT", "view": "fit",
        "units": {"temperature": "K", "value": "ohm"},
        "curves": [
            {"role": "point", "label": "0° #1", "device": "0deg", "datasetID": "dst_a", "revision": 1, "x": [30.0], "y": [0.002]},
            {"role": "point", "label": "0° #2", "device": "0deg", "datasetID": "dst_c", "revision": 1, "x": [30.0], "y": [0.0021]},
            {"role": "point", "label": "30°", "device": "30deg", "datasetID": "dst_b", "revision": 1, "x": [30.0], "y": [0.001]},
            {"role": "point", "label": "30°", "device": "30deg", "datasetID": "dst_d", "revision": 1, "x": [60.0], "y": [0.0008]},
        ],
        "sweeps": [], "absent": [], "notes": [],
    }


def figures_folder(tmp_path: Path, manifest: str = "report.json") -> Path:
    folder = tmp_path / "run"
    (folder / "figures").mkdir(parents=True)
    entries = []
    for data, harmonic in ((loop_data(), 3), (vs_t_data(), 3)):
        (folder / "figures" / f"{data['figureID']}.json").write_text(json.dumps(data), encoding="utf-8")
        entries.append({"id": data["figureID"], "kind": data["kind"], "harmonic": harmonic, "referenceDevice": "0deg",
                        "caption": f"PN1: {data['kind']} caption", "data": f"figures/{data['figureID']}.json"})
    (folder / manifest).write_text(json.dumps({"figures": entries}), encoding="utf-8")
    return folder


def run(*args: str) -> tuple[int, dict]:
    done = subprocess.run([sys.executable, "-I", str(SCRIPT), *args], capture_output=True, text=True, check=False)
    return done.returncode, json.loads(done.stdout)


def read_rows(path: Path) -> list[list[str]]:
    with path.open(newline="", encoding="utf-8") as handle:
        return list(csv.reader(handle))


@pytest.mark.parametrize("manifest", ["report.json", "figures.json", "update.json"])
def test_every_figure_of_a_folder_gets_its_table_and_script(tmp_path: Path, manifest: str) -> None:
    code, result = run(str(figures_folder(tmp_path, manifest)), "--out", str(tmp_path / "out"))
    assert code == 0 and result["state"] == "done"
    assert {f["figureID"] for f in result["figures"]} == {"fig_loop", "fig_rahe"}
    for figure in ("fig_loop", "fig_rahe"):
        assert {p.name for p in (tmp_path / "out" / figure).iterdir()} == {"curves.csv", "sweeps.csv", "plot.py"}


def test_the_table_holds_exactly_the_stored_numbers_with_units(tmp_path: Path) -> None:
    run(str(figures_folder(tmp_path)), "--out", str(tmp_path / "out"))
    rows = read_rows(tmp_path / "out" / "fig_loop" / "curves.csv")
    assert rows[0] == ["curve", "role", "label", "device", "datasetID", "revision", "branch", "run", "x [T]", "y [ohm]"]
    data = loop_data()
    stored = [(x, y) for c in data["curves"] for x, y in zip(c["x"], c["y"])]
    assert [(float(r[-2]), float(r[-1])) for r in rows[1:]] == stored  # bit-for-bit, no rounding
    assert rows[1][:8] == ["0", "sweep", "0° up", "0deg", "dst_a", "1", "up", "0"]
    hfe = [r for r in rows[1:] if r[1] == "hfe"]
    assert hfe and hfe[0][7] == ""  # an absent run stays empty, never 0
    sweeps = read_rows(tmp_path / "out" / "fig_loop" / "sweeps.csv")
    assert sweeps[2][6] == "" and sweeps[2][9] == "too few high-field points"  # a missing HFE stays empty
    assert read_rows(tmp_path / "out" / "fig_rahe" / "curves.csv")[0][-2:] == ["x [K]", "y [ohm]"]


def test_one_figure_file_and_a_figure_filter(tmp_path: Path) -> None:
    folder = figures_folder(tmp_path)
    code, result = run(str(folder / "figures" / "fig_rahe.json"), "--out", str(tmp_path / "one"))
    assert code == 0 and [f["figureID"] for f in result["figures"]] == ["fig_rahe"]
    script = (tmp_path / "one" / "fig_rahe" / "plot.py").read_text(encoding="utf-8")
    assert "PN1: raheVsT caption" in script  # the caption comes from the folder's manifest
    code, result = run(str(folder), "--out", str(tmp_path / "two"), "--figure", "fig_loop")
    assert code == 0 and [f["figureID"] for f in result["figures"]] == ["fig_loop"]
    code, result = run(str(folder), "--out", str(tmp_path / "three"), "--figure", "fig_nope")
    assert code == 2 and "fig_nope" in result["reason"]


def test_refusals_write_nothing_and_say_why(tmp_path: Path) -> None:
    folder = figures_folder(tmp_path)
    taken = tmp_path / "taken"
    taken.mkdir()
    (taken / "x.txt").write_text("keep", encoding="utf-8")
    code, result = run(str(folder), "--out", str(taken))
    assert code == 2 and "new or empty" in result["reason"] and [p.name for p in taken.iterdir()] == ["x.txt"]
    bad = loop_data("fig_bad")
    bad["schema"] = "spinlab.research-figure-data/v1"
    (folder / "figures" / "fig_bad.json").write_text(json.dumps(bad), encoding="utf-8")
    code, result = run(str(folder / "figures" / "fig_bad.json"), "--out", str(tmp_path / "bad"))
    assert code == 2 and "spinlab.figure-data/v1" in result["reason"]
    code, result = run(str(tmp_path / "missing"), "--out", str(tmp_path / "none"))
    assert code == 2 and "does not exist" in result["reason"]



def test_one_bad_figure_among_good_ones_leaves_nothing_behind(tmp_path: Path) -> None:
    folder = figures_folder(tmp_path)
    report = json.loads((folder / "report.json").read_text(encoding="utf-8"))
    bad = loop_data("fig_zz_bad")
    bad["curves"][0]["y"] = bad["curves"][0]["y"][:-1]
    (folder / "figures" / "fig_zz_bad.json").write_text(json.dumps(bad), encoding="utf-8")
    report["figures"].append({"id": "fig_zz_bad", "data": "figures/fig_zz_bad.json"})
    (folder / "report.json").write_text(json.dumps(report), encoding="utf-8")
    empty = tmp_path / "empty"
    empty.mkdir()
    code, result = run(str(folder), "--out", str(empty))
    assert code == 2 and result["state"] == "refused"
    assert list(empty.iterdir()) == [] and sorted(p.name for p in tmp_path.iterdir()) == ["empty", "run"]

def test_a_manifest_cannot_point_outside_its_folder(tmp_path: Path) -> None:
    folder = figures_folder(tmp_path)
    (tmp_path / "outside.json").write_text(json.dumps(loop_data("outside")), encoding="utf-8")
    (folder / "report.json").write_text(json.dumps({"figures": [{"id": "outside", "data": "../outside.json"}]}), encoding="utf-8")
    code, result = run(str(folder), "--out", str(tmp_path / "out"))
    assert code == 2 and "outside the folder" in result["reason"]


@pytest.mark.skipif(importlib.util.find_spec("matplotlib") is None, reason="matplotlib is not installed")
def test_the_generated_script_runs_and_redraws_both_kinds(tmp_path: Path) -> None:
    run(str(figures_folder(tmp_path)), "--out", str(tmp_path / "out"))
    for figure in ("fig_loop", "fig_rahe"):
        folder = tmp_path / "out" / figure
        done = subprocess.run([sys.executable, str(folder / "plot.py")], capture_output=True, text=True, check=False, cwd=tmp_path)
        assert done.returncode == 0, done.stderr
        png = folder / f"{figure}.png"
        assert png.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n" and (folder / f"{figure}.pdf").stat().st_size > 0


def test_the_generated_script_is_valid_python_even_without_matplotlib(tmp_path: Path) -> None:
    run(str(figures_folder(tmp_path)), "--out", str(tmp_path / "out"))
    for figure in ("fig_loop", "fig_rahe"):
        compile((tmp_path / "out" / figure / "plot.py").read_text(encoding="utf-8"), figure, "exec")


def test_a_full_analyze_figures_report_exports_without_a_figure_filter(tmp_path: Path) -> None:
    # Every key `analyze figures` writes in report.json and in each of its figure entries
    # (ThreeOmegaStandardFigureContract.Report / Figure), as in the Research Contract golden.
    folder = figures_folder(tmp_path)
    report = json.loads((folder / "report.json").read_text(encoding="utf-8"))
    for entry in report["figures"]:
        entry.update({"view": "fit", "sampleUID": "smp_A", "temperatureK": 30.0, "device": "30deg", "repeats": 1,
                      "conditions": {"currentRmsA": 0.002}, "datasets": [{"id": "dst_a", "revision": 1}], "unit": "mΩ",
                      "image": f"figures/{entry['id']}.png", "width": 800, "height": 560, "featured": False})
    report.update({"schema": "spinlab.inbox-agent.analyze-figures/v1", "state": "done", "views": ["raw", "processed", "fit"],
                   "inputs": {"selected": 2, "analyzed": 2, "excluded": 0, "failed": 0, "items": []}, "samples": [],
                   "coverage": [{"sampleUID": "smp_A", "temperatureK": 30.0, "harmonic": 3, "device": "30deg",
                                 "referenceDevice": "0deg", "state": "drawn", "reason": "", "figures": ["fig_loop"]}],
                   "budget": {"images": 2, "bytes": 1000}, "notes": [], "elapsedSeconds": 1.5})
    (folder / "report.json").write_text(json.dumps(report), encoding="utf-8")
    code, result = run(str(folder), "--out", str(tmp_path / "out"))
    assert code == 0 and result["state"] == "done"
    assert sorted(item["figureID"] for item in result["figures"]) == ["fig_loop", "fig_rahe"]


def test_each_run_of_a_branch_stays_its_own_line(tmp_path: Path) -> None:
    # SpinLab stores a branch swept more than once as one curve per run (`run` 0, 1, …), never joined by NaN.
    data = loop_data("fig_runs")
    data["curves"] = [
        {"role": "sweep", "label": "0° up", "device": "0deg", "datasetID": "dst_a", "revision": 1, "branch": "up", "run": 0,
         "x": [-1.0, 0.0, 1.0], "y": [-0.002, 0.0, 0.002]},
        {"role": "sweep", "label": "0° up", "device": "0deg", "datasetID": "dst_a", "revision": 1, "branch": "up", "run": 1,
         "x": [-0.5, 0.5], "y": [-0.001, 0.001]},
        {"role": "sweep", "label": "0° down", "device": "0deg", "datasetID": "dst_a", "revision": 1, "branch": "down", "run": 0,
         "x": [1.0, -1.0], "y": [0.002, -0.002]},
    ]
    source = tmp_path / "fig_runs.json"
    source.write_text(json.dumps(data), encoding="utf-8")
    code, _ = run(str(source), "--out", str(tmp_path / "out"))
    assert code == 0
    folder = tmp_path / "out" / "fig_runs"
    rows = read_rows(folder / "curves.csv")[1:]
    assert sorted({(row[0], row[6], row[7]) for row in rows}) == [("0", "up", "0"), ("1", "up", "1"), ("2", "down", "0")]
    if importlib.util.find_spec("matplotlib") is None:
        pytest.skip("matplotlib is not installed")
    curves = runpy.run_path(str(folder / "plot.py"), run_name="plot_module")["read_curves"](folder / "curves.csv")
    assert [(c["branch"], c["x"]) for c in curves.values()] == [("up", [-1.0, 0.0, 1.0]), ("up", [-0.5, 0.5]), ("down", [1.0, -1.0])]
