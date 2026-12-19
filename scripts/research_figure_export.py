#!/usr/bin/env python3
"""Export the data table and a plotting script behind each standard 3ω figure, for finishing a figure by hand.

SpinLab draws the standard figures (`--inbox-agent analyze figures`, saved inside a research update) and stores the
curve values of each one as `figures/<figureID>.json` (`spinlab.figure-data/v1`). This script turns such a file into:

  <out>/<figureID>/curves.csv   every point drawn, one row per point (SI units, exactly the stored numbers)
  <out>/<figureID>/sweeps.csv   one row per sweep: Dataset, revision, device, conditions and the numbers it gives
  <out>/<figureID>/plot.py      a runnable matplotlib script that redraws the figure from curves.csv

The numbers are never recomputed or changed here: the CSV holds what SpinLab computed, and the script only draws it.
Open curves.csv in Origin (or any spreadsheet), or edit the settings at the top of plot.py and run it.

  python3 scripts/research_figure_export.py <source> --out <new folder> [--figure <figureID> ...]

<source> is one figure data file, a folder written by `analyze figures` (report.json + figures/), a prepared
figures folder (figures.json + figures/) or an update folder of a research topic (update.json + figures/).
"""
from __future__ import annotations

import argparse
import csv
import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

DATA_SCHEMA = "spinlab.figure-data/v1"
MANIFESTS = ("report.json", "figures.json", "update.json")

CURVE_COLUMNS = ["curve", "role", "label", "device", "datasetID", "revision", "branch", "run", "x", "y"]
SWEEP_COLUMNS = [
    "datasetID", "revision", "device", "temperatureK", "currentRmsA", "frequencyHz",
    "raheHFEOhm", "raheWAOhm", "hcT", "warnings",
]


class ExportError(Exception):
    pass


def axes_for(kind: str, units: dict, harmonic: int | None) -> tuple[str, str, str, str]:
    """(x column meaning, x unit, y meaning, y unit) of a figure kind, in the stored SI units."""
    order = f"{harmonic}ω" if harmonic else "nω"
    if kind == "loopOverlay":
        return "μ₀H", units.get("field", "T"), f"R({order})", units.get("signal", "ohm")
    if kind == "raheVsT":
        return "T", units.get("temperature", "K"), f"R_AHE({order})", units.get("value", "ohm")
    if kind == "hcVsT":
        return "T", units.get("temperature", "K"), f"Hc({order})", units.get("value", "T")
    raise ExportError(f"unknown figure kind {kind!r}")


def load_json(path: Path) -> dict:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise ExportError(f"{path} cannot be read as JSON: {error}") from error


def collect(source: Path) -> list[tuple[Path, dict]]:
    """Every figure data file of the source, with the figure's entry from the folder's manifest (empty if none)."""
    if source.is_file():
        entries = {}
        for name in MANIFESTS:
            manifest = source.parent.parent / name
            if manifest.is_file():
                entries = {f.get("id"): f for f in load_json(manifest).get("figures", []) if isinstance(f, dict)}
                break
        return [(source, entries.get(source.stem, {}))]
    if not source.is_dir():
        raise ExportError(f"{source} does not exist")
    manifest_figures: list[dict] = []
    for name in MANIFESTS:
        manifest = source / name
        if manifest.is_file():
            manifest_figures = [f for f in load_json(manifest).get("figures", []) if isinstance(f, dict)]
            break
    found: list[tuple[Path, dict]] = []
    if manifest_figures:
        for figure in manifest_figures:
            data = figure.get("data")
            if not isinstance(data, str) or not data:
                continue
            path = (source / data).resolve()
            if source.resolve() not in path.parents:
                raise ExportError(f"figure {figure.get('id')!r} names a data file outside the folder: {data}")
            if not path.is_file():
                raise ExportError(f"figure {figure.get('id')!r}: its data file {data} is missing")
            found.append((path, figure))
    else:
        found = [(path, {}) for path in sorted((source / "figures").glob("*.json"))]
    if not found:
        raise ExportError(f"{source} has no figure data (figures/<figureID>.json)")
    return found


def number(value) -> str:
    """The stored number as text that reads back to the same float (no rounding)."""
    if value is None:
        return ""
    if isinstance(value, bool):
        return str(value).lower()
    if isinstance(value, float):
        return repr(value)
    return str(value)


def write_csv(path: Path, columns: list[str], rows: list[list]) -> None:
    with path.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.writer(handle)
        writer.writerow(columns)
        writer.writerows(rows)


def export_one(data_path: Path, entry: dict, out: Path) -> dict:
    data = load_json(data_path)
    if data.get("schema") != DATA_SCHEMA:
        raise ExportError(f"{data_path}: schema is {data.get('schema')!r}, expected {DATA_SCHEMA}")
    figure_id = data.get("figureID") or data_path.stem
    kind = data.get("kind", "")
    harmonic = entry.get("harmonic")
    x_name, x_unit, y_name, y_unit = axes_for(kind, data.get("units", {}), harmonic)

    curve_rows, curves_meta = [], []
    for index, curve in enumerate(data.get("curves", [])):
        xs, ys = curve.get("x", []), curve.get("y", [])
        if len(xs) != len(ys):
            raise ExportError(f"{data_path}: curve {curve.get('label')!r} has {len(xs)} x and {len(ys)} y values")
        curves_meta.append({
            "curve": index, "role": curve.get("role", ""), "label": curve.get("label", ""),
            "device": curve.get("device") or "", "branch": curve.get("branch") or "",
        })
        for x, y in zip(xs, ys):
            curve_rows.append([
                index, curve.get("role", ""), curve.get("label", ""), curve.get("device") or "", curve.get("datasetID") or "",
                number(curve.get("revision")), curve.get("branch") or "", number(curve.get("run")), number(x), number(y),
            ])
    sweep_rows = [
        [s.get("datasetID", ""), number(s.get("revision")), s.get("device") or "", number(s.get("temperatureK")),
         number(s.get("currentRmsA")), number(s.get("frequencyHz")), number(s.get("raheHFEOhm")), number(s.get("raheWAOhm")),
         number(s.get("hcT")), "; ".join(s.get("warnings", []))]
        for s in data.get("sweeps", [])
    ]

    folder = out / figure_id
    folder.mkdir(parents=True)
    columns = CURVE_COLUMNS[:-2] + [f"x [{x_unit}]", f"y [{y_unit}]"]
    write_csv(folder / "curves.csv", columns, curve_rows)
    write_csv(folder / "sweeps.csv", SWEEP_COLUMNS, sweep_rows)
    title = entry.get("caption") or f"{kind} ({data.get('view', '')})"
    (folder / "plot.py").write_text(plot_script(
        figure_id=figure_id, kind=kind, title=title, x_label=f"{x_name} ({x_unit})", y_label=f"{y_name} ({y_unit})",
        reference=entry.get("referenceDevice"), absent=data.get("absent", []),
    ), encoding="utf-8")
    return {"figureID": figure_id, "kind": kind, "view": data.get("view"), "folder": str(folder),
            "points": len(curve_rows), "curves": len(curves_meta), "sweeps": len(sweep_rows)}


PLOT_TEMPLATE = '''#!/usr/bin/env python3
"""Redraw SpinLab figure {figure_id} from curves.csv (next to this file).

The numbers are exactly the ones SpinLab computed (SI units as stored). Change the settings below and run:
    python3 plot.py            writes {figure_id}.png and .pdf next to this file
    python3 plot.py --show     also opens a window
"""
import csv
import sys
from collections import OrderedDict
from pathlib import Path

import matplotlib
if "--show" not in sys.argv:
    matplotlib.use("Agg")
import matplotlib.pyplot as plt

# ---- Settings you can change -------------------------------------------------------------------------
TITLE = {title!r}
X_LABEL = {x_label!r}
Y_LABEL = {y_label!r}
X_SCALE = 1.0          # e.g. 1000 to show a field in mT (change X_LABEL too)
Y_SCALE = 1.0          # e.g. 1000 to show a resistance in mΩ (change Y_LABEL too)
REFERENCE_DEVICE = {reference!r}   # always drawn in the first colour, as in SpinLab
FIGSIZE = (6.4, 4.5)
FONT_SIZE = 11
LINE_WIDTH = 1.6
MARKER_SIZE = 5
SHOW_LEGEND = True
LEGEND_LOCATION = "best"
DPI = 200
# ------------------------------------------------------------------------------------------------------

KIND = {kind!r}
ABSENT = {absent!r}   # values SpinLab could not compute; they are not drawn and never filled in


def read_curves(path):
    curves = OrderedDict()
    with open(path, newline="", encoding="utf-8") as handle:
        reader = csv.reader(handle)
        header = next(reader)
        for row in reader:
            record = dict(zip(header, row))
            key = int(record["curve"])
            curve = curves.setdefault(key, {{"role": record["role"], "label": record["label"], "device": record["device"],
                                            "branch": record["branch"], "x": [], "y": []}})
            curve["x"].append(float(row[-2]) * X_SCALE)
            curve["y"].append(float(row[-1]) * Y_SCALE)
    return curves


def main():
    here = Path(__file__).resolve().parent
    curves = read_curves(here / "curves.csv")
    plt.rcParams.update({{"font.size": FONT_SIZE}})
    fig, ax = plt.subplots(figsize=FIGSIZE)
    devices = []
    for curve in curves.values():
        if curve["device"] and curve["device"] not in devices:
            devices.append(curve["device"])
    if REFERENCE_DEVICE in devices:
        devices.remove(REFERENCE_DEVICE)
        devices.insert(0, REFERENCE_DEVICE)
    palette = plt.rcParams["axes.prop_cycle"].by_key()["color"]
    color_of = {{device: palette[i % len(palette)] for i, device in enumerate(devices)}}
    labelled = set()
    for curve in curves.values():
        color = color_of.get(curve["device"], "black")
        if curve["role"] == "point":
            label = curve["device"] or curve["label"]
            ax.plot(curve["x"], curve["y"], linestyle="none", marker="o", markersize=MARKER_SIZE, color=color,
                    label=None if label in labelled else label)
            labelled.add(label)
        elif curve["role"] == "hfe":
            ax.plot(curve["x"], curve["y"], linestyle=":", linewidth=LINE_WIDTH * 0.75, color=color, label=curve["label"])
        else:
            style = "--" if curve["branch"] == "down" else "-"
            ax.plot(curve["x"], curve["y"], linestyle=style, linewidth=LINE_WIDTH, color=color, label=curve["label"])
    # R_AHE(T) / Hc(T): a device without repeated sweeps gets its trend line, as in SpinLab.
    if KIND in ("raheVsT", "hcVsT"):
        by_device = OrderedDict()
        for curve in curves.values():
            if curve["role"] == "point":
                by_device.setdefault(curve["device"], []).extend(zip(curve["x"], curve["y"]))
        for device, points in by_device.items():
            temps = [x for x, _ in points]
            if len(points) > 1 and len(set(temps)) == len(temps):
                points.sort()
                ax.plot([x for x, _ in points], [y for _, y in points], "-", linewidth=LINE_WIDTH, color=color_of.get(device, "black"))
    ax.set_xlabel(X_LABEL)
    ax.set_ylabel(Y_LABEL)
    ax.set_title(TITLE, fontsize=FONT_SIZE - 1, wrap=True)
    if SHOW_LEGEND:
        ax.legend(loc=LEGEND_LOCATION, fontsize=FONT_SIZE - 2)
    fig.tight_layout()
    for suffix in ("png", "pdf"):
        fig.savefig(here / "{figure_id}.{{}}".format(suffix), dpi=DPI)
    if "--show" in sys.argv:
        plt.show()


if __name__ == "__main__":
    main()
'''


def plot_script(**fields) -> str:
    return PLOT_TEMPLATE.format(**fields)


def export_all(figures: list[tuple[Path, dict]], out: Path) -> list[dict]:
    """Writes every figure into a folder beside `out` and moves it into place only when all of them worked, so a
    refusal leaves nothing behind."""
    out = out.resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    staging = Path(tempfile.mkdtemp(prefix=f".{out.name}.partial-", dir=out.parent))
    try:
        exported = [export_one(path, entry, staging) for path, entry in figures]
        if out.exists():
            out.rmdir()  # checked empty above
        os.replace(staging, out)
    except BaseException:
        shutil.rmtree(staging, ignore_errors=True)
        raise
    for item in exported:
        item["folder"] = str(out / Path(item["folder"]).name)
    return exported


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("source", type=Path)
    parser.add_argument("--out", type=Path, required=True, help="a new or empty folder")
    parser.add_argument("--figure", action="append", default=[], help="only these figure IDs (repeatable)")
    args = parser.parse_args(argv)
    try:
        if args.out.exists() and (not args.out.is_dir() or any(args.out.iterdir())):
            raise ExportError("--out must be a new or empty folder")
        figures = collect(args.source)
        if args.figure:
            wanted = set(args.figure)
            figures = [(path, entry) for path, entry in figures if (entry.get("id") or path.stem) in wanted]
            missing = wanted - {entry.get("id") or path.stem for path, entry in figures}
            if missing:
                raise ExportError(f"no figure data for: {', '.join(sorted(missing))}")
        exported = export_all(figures, args.out)
    except ExportError as error:
        print(json.dumps({"schema": "spinlab.figure-export/v1", "state": "refused", "reason": str(error)}, ensure_ascii=False))
        return 2
    print(json.dumps({"schema": "spinlab.figure-export/v1", "state": "done", "out": str(args.out), "figures": exported},
                     ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
