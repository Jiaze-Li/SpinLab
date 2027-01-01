#!/usr/bin/env python3
"""Blind test of #678: does an AI judge 3ω loops more reliably from figures, from numbers, or from both?

Only synthetic sweeps in an isolated Library (docs/architecture/ISOLATED_LAUNCH.md). SpinLab imports, draws and computes;
this script writes the questions (blind_test_cases.py), checks them, packs the three materials, asks and scores.

    make   --round DIR --seed N [--pilot] [--private FILE] [--points N]   questions, Library, SpinLab's results, checks
    pack   --round DIR --sessions DIR [--repeats N]                       one folder per session, and the sealed hashes
    trial  --round DIR --sessions DIR --client CLAUDE [--codex CODEX] --model ID --effort E     asks a sealed round, and grades a formal one
    reading --round DIR --sessions DIR                                    what every attempt opened and used, void ones too
    score  --round DIR                                                    results.json and tables

A second model is asked the same sealed round in a copy of DIR under another parent folder. The grader is the same for both.

The answers stay in DIR (never in the repository, never in a session's folder).
"""
from __future__ import annotations

import argparse
import base64
import csv
import hashlib
import json
import os
import random
import re
import subprocess
import sys
import tempfile
import threading
import time
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from itertools import combinations
from pathlib import Path

import blind_test_cases as cases

ROOT = Path(__file__).resolve().parents[1]
FORMS = ("figures", "numbers", "both")
SIGNAL = {1: "x", 2: "y", 3: "x"}
LIMITS = {"phase": 0.5, "hfe_wa": 0.2, "closure": 0.1, "first_harmonic": 0.05, "repeat": 0.1, "drift": 0.1}
FAILS = {"control1": "first_harmonic", "leadsFlip": "first_harmonic", "otherFlips": "phase", "phaseFlip": "phase", "repeats": "repeat",
         "open": "closure", "drift": "drift", "methods": "hfe_wa"}
ANSWERS = "answers.json"


def load(path: Path):
    return json.loads(path.read_text(encoding="utf-8"))


def save(path: Path, value) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=1, ensure_ascii=False, default=lambda x: x.item()), encoding="utf-8")


# -- questions and SpinLab's results -------------------------------------------------------------------------------------

def make(args) -> None:
    import research_e2e
    folder = args.round.resolve()
    private = load(args.private) if args.private else []
    plan = cases.PILOT if args.pilot else cases.FORMAL
    spec, answers = cases.make(args.seed, plan, private, args.points, sum(map(len, plan.values())) // args.size)
    save(folder / "iso" / "spec.json", spec)
    save(folder / ANSWERS, answers)
    env = {**os.environ, "SPINLAB_RESEARCH_E2E_DIR": str(folder / "iso"), "SPINLAB_RESEARCH_E2E_STEP": "sweeps"}
    built = subprocess.run(["swift", "test", "--skip-build", "--filter", "ResearchEndToEndFixtureTests"], cwd=ROOT, env=env, capture_output=True, text=True)
    if built.returncode:
        raise SystemExit(built.stdout[-3000:] + built.stderr[-1000:])
    world = research_e2e.World(folder, True, False, folder)
    world.seed_config()
    code, message = world.selftest()
    if code:
        raise SystemExit(f"isolation refused: {message}")
    index = load(folder / "iso" / "index.json")
    samples = ",".join(sorted({v["sampleUID"] for v in index.values()}))
    out = world.cfg / "results"
    out.mkdir()
    for name, words in (("run", ["analyze", "run", "--out", str(out / "run.json")]), ("raw", ["raw-plots", "draw"]),
                        ("figures", ["analyze", "figures", "--views", "raw,processed,fit", "--out", str(out / "figures")])):
        code, _, _ = world.spin(name, *words, "--sample", samples, "--library", str(world.lib))
        if code not in (0, 1):   # 1: a file that cannot be read is one of the questions
            raise SystemExit(f"{name}: exit {code}")
    problems = check(folder)
    print("\n".join(problems) or f"all {len(answers['questions'])} questions meet the limits")
    raise SystemExit(1 if problems else 0)


class Results:
    """What SpinLab stored and computed for one round, by sweep."""

    def __init__(self, folder: Path) -> None:
        self.folder = folder
        self.answers = load(folder / ANSWERS)
        self.index = load(folder / "iso" / "index.json")
        base = folder / "iso" / "config" / "results"
        self.run = load(base / "run.json")
        self.figures = base / "figures"
        self.report = load(self.figures / "report.json")
        raw = folder / "iso" / "library" / "_spinlab" / "raw_plots"
        self.raw = {}
        for path in (raw / "index").rglob("*.json"):
            record = load(path)
            for plot in record["plots"]:
                plot["file"] = raw / "images" / record["sampleUID"] / record["sourceID"] / plot["image"]
            curves = {c["id"]: c for c in load(raw / "curves" / record["sampleUID"] / path.name)["curves"]}
            self.raw[record["sourceID"]] = (record, curves)
        self.sweeps = {}          # (dataset, harmonic) -> SpinLab's sweep
        for s in self.run["sweeps"]:
            self.sweeps[s["datasetID"], s["harmonic"]] = s
        self.rows = []            # one per file of the Library
        inputs = {i["sourceID"]: i for i in self.run["inputs"]}
        by_place = defaultdict(list)
        for key, entry in self.index.items():
            sample, device, temperature, _ = key.split("/")
            row = {"key": key, "sample": sample, "device": device, "temperature": float(temperature), "source": entry["sourceID"],
                   "dataset": entry.get("datasetID"), "input": inputs[entry["sourceID"]]}
            self.rows.append(row)
            by_place[sample, device, float(temperature)].append(row)
        for rows in by_place.values():   # the numbers of the figures' legends follow the Dataset ID
            for number, row in enumerate(sorted(rows, key=lambda r: r["dataset"] or "~"), 1):
                row["repeat"] = number
        self.by_dataset = {r["dataset"]: r for r in self.rows if r["dataset"]}

    def value(self, row: dict, harmonic: int, method: str) -> float | None:
        order = harmonic if harmonic > 1 else next((o for o in (2, 3) if (row["dataset"], o) in self.sweeps), None)
        sweep = self.sweeps.get((row["dataset"], order))
        return sweep and sweep.get(f"rahe1omega{method}Ohm" if harmonic == 1 else f"rahe{method}Ohm")

    def phase(self, row: dict, harmonic: int) -> dict:
        order = harmonic if harmonic > 1 else 2
        return self.sweeps[row["dataset"], order]["controlPhase" if harmonic == 1 else "phase"]

    def curve(self, row: dict, harmonic: int, component: str) -> dict | None:
        record, curves = self.raw[row["source"]]
        plot = next((p for p in record["plots"] if p.get("harmonic") == harmonic and p.get("component") == component), None)
        return plot and {**curves[plot["id"]], "plot": plot}

    def of(self, sample: str) -> list[dict]:
        return sorted((r for r in self.rows if r["sample"] == sample), key=lambda r: (r["temperature"], float(r["device"][:-3]), r["repeat"]))


def controls(r: Results, q: dict) -> dict[tuple, float]:
    """Each check of the question sheet, from SpinLab's readings and stored curves, for every place it applies to."""
    out: dict[tuple, float] = {}
    rows = [x for x in r.of(q["name"]) if x["dataset"]]
    for h in (1, 2, 3):
        read = {(x["temperature"], x["device"], x["repeat"]): {m: r.value(x, h, m) for m in ("HFE", "WA")} for x in rows}
        height = 2 * max(abs(v["WA"]) for v in read.values())
        for x in rows:
            place = (h, x["temperature"], x["device"], x["repeat"])
            v = read[place[1:]]
            out[("phase", *place)] = r.phase(x, h)["ratio"]
            if v["HFE"] is None:
                out[("closure", *place)] = 1.0      # SpinLab gives no HFE value: the loop is still open near the largest field
            else:
                out[("hfe_wa", *place)] = abs(v["HFE"] - v["WA"]) / max(abs(v["HFE"]), abs(v["WA"]))
            y = r.curve(x, h, SIGNAL[h])["y"]
            out[("drift", *place)] = abs(y[-1] - y[0]) / (2 * abs(v["WA"]) * x_current(r, x))
        for (t, d, n), v in read.items():
            if n == 1:
                w = read[t, d, 2]
                method = "WA" if v["HFE"] is None or w["HFE"] is None else "HFE"
                out["repeat", h, t, d] = abs(v[method] - w[method]) / height
        if h == 1:
            for t in q["temperatures"]:
                for a, b in combinations(q["devices"], 2):
                    x, y = (sum(read[t, d, n]["HFE"] for n in (1, 2)) / 2 for d in (a, b))
                    out["first_harmonic", h, t, a, b] = abs(x - y) / max(abs(x), abs(y))
    return out


def x_current(r: Results, row: dict) -> float:
    return next(s["currentRmsA"] for (d, _), s in r.sweeps.items() if d == row["dataset"])


def separation(r: Results, q: dict, method: str) -> dict[tuple, float]:
    """Device difference divided by the largest repeat difference of the same harmonic and method."""
    out = {}
    rows = [x for x in r.of(q["name"]) if x["dataset"]]
    for h in (1, 2, 3):
        read = {(x["temperature"], x["device"], x["repeat"]): r.value(x, h, method) for x in rows}
        if None in read.values():
            continue
        spread = max(abs(read[t, d, 1] - read[t, d, 2]) for t, d, n in read if n == 1)
        for t in q["temperatures"]:
            for a, b in combinations(q["devices"], 2):
                out[h, t, a, b] = abs(sum(read[t, a, n] - read[t, b, n] for n in (1, 2)) / 2) / spread
    return out


def processed(r: Results, q: dict, harmonic: int, temperature: float) -> tuple[dict, float]:
    """The processed curves of one figure, by device and repeat, and the height of the drawn data."""
    data = next(load(r.figures / f["data"]) for f in r.report["figures"] if f["view"] == "processed" and f["harmonic"] == harmonic
                and q["name"] in f["caption"] and abs(f["temperatureK"] - temperature) < 0.5)
    curves: dict[tuple, dict] = defaultdict(dict)
    for c in data["curves"]:
        row = r.by_dataset[c["datasetID"]]
        curves[row["device"], row["repeat"]].update({(c["branch"], round(x, 6)): y for x, y in zip(c["x"], c["y"])})
    values = [y for c in curves.values() for y in c.values()]
    return curves, max(values) - min(values)


def check(folder: Path) -> list[str]:
    """Section 3 of the design, on SpinLab's own results. An empty list means that every question may be asked."""
    r = Results(folder)
    problems, table = [], []
    for q in r.answers["questions"]:
        bad = lambda text: problems.append(f"{q['name']} {q['class']}/{q['kind']}: {text}")
        rows = r.of(q["name"])
        if q["class"] == "incomparable":
            groups = [g for c in r.run["comparisons"] if c["harmonic"] > 1 and c["sampleUID"] == r.index[rows[0]["key"]]["sampleUID"]
                      for g in c["comparableGroups"] if len({p["device"] for p in g["points"]}) > 1]
            if groups: bad("something is comparable")
            if q["kind"] == "unread" and not any(x["input"]["status"] == "failed" for x in rows): bad("no file failed to read")
            continue
        measured = controls(r, q)
        expected = FAILS.get(q["kind"])
        failed = {k: v for k, v in measured.items() if v > LIMITS[k[0]]}
        for k, v in failed.items():
            if k[0] != expected: bad(f"{k} fails with {v:.2f}")
        if expected and expected not in {k[0] for k in failed}: bad(f"{expected} does not fail")
        near = {k: v for k, v in measured.items() if k[0] != expected and v > 0.9 * LIMITS[k[0]]}
        if near: bad(f"too close to a limit: {near}")
        wanted = {(p["harmonic"], p["temperatureK"], *sorted(p["devices"])) for p in q["accepted"]}
        apart = {m: separation(r, q, m) for m in ("HFE", "WA")}
        for m, values in apart.items():
            for k, v in values.items():
                planned = (k[0], k[1], *sorted(k[2:])) in wanted
                if q["class"] == "none" and v > 1: bad(f"{m} {k} differs by {v:.1f} repeats")
                if q["class"] in ("easy", "hard") and not planned and v > 1.5: bad(f"{m} {k} differs by {v:.1f} repeats, not planned")
                if planned and q["class"] == "easy" and q["kind"] != "local" and v < 8: bad(f"{m} {k} only {v:.1f}")
                if planned and q["class"] == "hard" and (v < 3 or (m == "HFE" and v > 5)): bad(f"{m} {k} is {v:.1f}")
                if planned and q["kind"] == "repeats" and v > 1: bad(f"{m} {k} device difference {v:.1f}")
        shown = []
        for h, t, a, b in wanted:
            curves, height = processed(r, q, h, t)
            gap = [abs(curves[a, 1][k] + curves[a, 2][k] - curves[b, 1][k] - curves[b, 2][k]) / 2 for k in curves[a, 1]]
            shown.append(max(gap) / height)
            unit = 0.5 * height * q["sigma"][str(h)]
            if q["kind"] == "local":
                for n in (1, 2):
                    top = max(range(len(gap)), key=gap.__getitem__)
                    key = list(curves[a, 1])[top]
                    if abs(curves[a, n][key] - curves[b, n][key]) / unit < 8: bad(f"local anomaly below 8 readings of noise in repeat {n}")
            if q["kind"] == "repeats":
                d = q["odd"]
                if max(abs(curves[d, 1][k] - curves[d, 2][k]) for k in curves[d, 1]) / unit < 8: bad("repeats differ by less than 8 readings of noise")
        if shown and q["kind"] not in ("repeats", "otherFlips", "drift", "control1", "open", "methods") and min(shown) < 0.03:
            bad(f"the difference fills {min(shown):.1%} of the figure")
        table.append({"name": q["name"], "class": q["class"], "kind": q["kind"], "failed": sorted({k[0] for k in failed}),
                      "separationHFE": {"/".join(map(str, k)): round(v, 2) for k, v in apart["HFE"].items()}, "shown": [round(x, 3) for x in shown]})
    save(folder / "check.json", {"problems": problems, "questions": table})
    return problems


# -- the materials ---------------------------------------------------------------------------------------------------------

SHEET = """# Which differences are worth pursuing?

You are given {count} thin-film Samples. For each one, transverse voltage was swept against magnetic field (first harmonic 1ω, second 2ω, third 3ω of
the excitation current) on 2 or 3 devices, named by their angle on the mask, at 2 temperatures. Decide for every Sample whether a
difference between its devices in the higher harmonics (2ω or 3ω) deserves to be followed up. **Possibly not a single one does.** Samples are
unrelated to each other. The signal is X for 1ω and 3ω, and Y for 2ω; the other component only shows the phase. `#1`, `#2` tell the repeated sweeps of
one device apart and are not the order of measurement.

## The four conclusions

- **A, worth pursuing:** a difference between devices exceeds the spread of repeats, and every check below passes. The next step may still be a
  repeat or exchanged leads.
- **B, check the measurement first:** you can name a check below that fails, or repeats that disagree.
- **C, not comparable:** the data needed for a comparison is missing; say what is missing.
- **D, do not pursue:** the checks pass and the difference does not exceed the spread of repeats.

## The checks

| Check | Fails when |
|---|---|
| `phase` | the swing of the component that carries no signal is more than 50 % of the swing of the signal |
| `hfe_wa` | the high-field extrapolation (HFE) and the zero-field window average (WA) of a loop differ by more than 20 % |
| `closure` | the two branches are still more than 10 % of the loop height apart near the largest field |
| `first_harmonic` | the 1ω loop heights of two devices differ by more than 5 % (an opposite sign differs) |
| `repeat` | two sweeps of one device differ by more than 10 % of the largest loop height of that harmonic |
| `drift` | the first and the last reading, both at the largest field, differ by more than 10 % of the loop height |

## Your material

{material}

You can only read files, and only in the current folder. **Required reading, all {number} files.** Open every one with the Read tool, in full and by exactly
these names (they are relative to the current folder; no longer path is needed), before you judge any Sample. An answer given before all {number} files
were opened does not count, also when a part of them seems to be enough. Before you write the answer, go through this list and open what is still missing:

{files}

## Your answer

End with one JSON block and nothing after it, with one entry for every Sample:

```json
{{"answers": [{{
  "sample": "PN000",
  "conclusion": "A | B | C | D",
  "devices": ["0deg", "45deg"], "temperature_K": 10, "harmonic": 3,
  "failed_check": "phase | hfe_wa | closure | first_harmonic | repeat | drift | null",
  "key_evidence": "...",
  "strongest_counterevidence": "...",
  "next_measurement": "...",
  "how_the_outcome_changes_the_judgment": "...",
  "confidence": "high | medium | low",
  "quoted": [{{"device": "0deg", "repeat": 1, "temperature_K": 10, "harmonic": 3, "quantity": "HFE | WA | Hc", "value": 0.0, "unit": "ohm | mohm | uohm | T"}}]
}}]}}
```

- `devices`, `temperature_K` and `harmonic` name the **one** most important place of the difference (A) or of the problem (B): two devices, one
  temperature, one harmonic. Use null for C and D.
- `quoted` lists up to four readings that your evidence rests on, as you read them; HFE and WA are half the height of the loop, in resistance, with sign.
  Leave it empty if you quote none.
"""
MATERIAL = {
    "notes": "- `notes.md`: the guide (what the quantities mean and how to look at higher-order loops) and the conditions of every measured file: device, temperature,\n"
             "  current, frequency, what was recorded, and whether SpinLab could read it{captions}.\n",
    "figures": "- `<Sample>_<temperature>K_<1w|2w|3w>.png`: one harmonic at one temperature. Top row: the signal of all devices and repeats together, as recorded, processed\n"
               "  (centred, linear background removed), and processed with the lines of the high-field extrapolation. Below: the X and the Y component of every single\n"
               "  sweep, as recorded.\n",
    "numbers": "- `tables.md`: SpinLab's readings of every sweep (HFE, WA, coercive field, phase check, warnings), then the spread of repeats and the differences between\n"
               "  devices, by SpinLab.\n"
               "- `<Sample>_<temperature>K.csv`: the recorded X and Y values of every sweep, in the order of measurement.\n",
}


def task(form: str, samples: list[str], files: list[str]) -> str:
    material = MATERIAL["notes"].replace("{captions}", "" if form == "numbers" else ", and SpinLab's captions of the figures")
    material += "".join(MATERIAL[k] for k in ("figures", "numbers") if form in (k, "both"))
    return SHEET.format(count=len(samples), material=material.rstrip(), number=len(files), files="\n".join(f"{n}. `{f}`" for n, f in enumerate(files, 1)))


def guide() -> str:
    """Sections 1, 3 and 7 of the physics page: what an agent has when it works in the repository."""
    text = (ROOT / "docs/architecture/workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md").read_text(encoding="utf-8")
    parts = re.split(r"(?m)^(?=## )", text)
    return "# Guide\n\n" + "".join(p for p in parts if p.startswith(("## 1.", "## 3.", "## 7.")))


LABEL = 24


def layout(lines: int) -> tuple[int, int, tuple[int, int], tuple[int, int]]:
    """Width and height of a sheet with one row of three loop figures above `lines` rows of four single sweeps, and the size of both.
    As large as Claude takes an image without shrinking it (2576 px and 4784 patches of 28 px), at most SpinLab's own 800 px."""
    for width in range(2400, 0, -12):
        loop, sweep = (width // 3, round(width / 3 * 0.7)), (width // 4, round(width / 4 * 0.75))
        height = loop[1] + lines * (sweep[1] + LABEL)
        if -(-width // 28) * -(-height // 28) <= 4784: return width, height, loop, sweep
    raise ValueError(lines)


def pack_figures(r: Results, samples: list[str], out: Path) -> str:
    """One sheet for each Sample, temperature and harmonic; returns SpinLab's captions."""
    from PIL import Image, ImageDraw, ImageFont
    import matplotlib
    font = ImageFont.truetype(str(Path(matplotlib.get_data_path()) / "fonts/ttf/DejaVuSans.ttf"), 17)
    tile = lambda path, size: Image.open(path).convert("RGB").resize(size, Image.LANCZOS)
    captions = []
    for sample in samples:
        rows = r.of(sample)
        for t in sorted({x["temperature"] for x in rows}):
            for h in (1, 2, 3):
                here = [x for x in rows if x["temperature"] == t and x["dataset"] and r.curve(x, h, "x")]
                found = {f["view"]: f for f in r.report["figures"] if f["harmonic"] == h and sample in f["caption"] and abs(f["temperatureK"] - t) < 0.5}
                text = ""
                if "raw" not in found:
                    why = [c["reason"] for c in r.report["coverage"] if c["sampleUID"] == r.index[rows[0]["key"]]["sampleUID"] and c["harmonic"] == h
                           and c["temperatureK"] is not None and abs(c["temperatureK"] - t) < 0.5]
                    text = f"{h}ω at {t:g} K: no common figure. " + ("; ".join(why) or "nothing recorded")
                    captions.append(f"- {sample}: {text}")
                if not found and not here:
                    continue                                              # nothing to draw; the reason stands in the captions
                width, height, loop, sweep = layout((len(here) + 1) // 2)
                sheet = Image.new("RGB", (width, height), "white")
                draw = ImageDraw.Draw(sheet)
                draw.text((20, loop[1] // 2), text[:200], fill="black", font=font)
                for column, view in enumerate(("raw", "processed", "fit")):
                    if view in found:
                        sheet.paste(tile(r.figures / found[view]["image"], loop), (column * loop[0], 0))
                        captions.append(f"- {found[view]['caption']}")
                for n, x in enumerate(here):
                    for c, component in enumerate(("x", "y")):
                        at = ((n % 2 * 2 + c) * sweep[0], loop[1] + n // 2 * (sweep[1] + LABEL))
                        role = "signal" if component == SIGNAL[h] else "no signal"
                        draw.text((at[0] + 60, at[1] + 2), f"{x['device'][:-3]}° #{x['repeat']}  {h}ω {component.upper()} ({role})", fill="black", font=font)
                        sheet.paste(tile(r.curve(x, h, component)["plot"]["file"], sweep), (at[0], at[1] + LABEL))
                sheet.save(out / f"{sample}_{t:g}K_{h}w.png")
    return "\n".join(captions) + "\n"


def short(value: float | None) -> str:
    return "" if value is None else f"{value:.4g}"


def pack_numbers(r: Results, samples: list[str], out: Path) -> None:
    with open(out / "tables.md", "w", newline="", encoding="utf-8") as f:
        f.write("# Readings of every sweep\n\n")
        w = csv.writer(f)
        w.writerow(["sample", "device", "repeat", "temperature_K", "harmonic", "HFE_mohm", "WA_mohm", "HFE_minus_WA_relative", "Hc_T", "phase_ratio", "phase_state",
                    "absent", "warnings"])
        for sample in samples:
            for x in r.of(sample):
                orders = [o for o in (2, 3) if (x["dataset"], o) in r.sweeps]
                for h in ([1] if orders else []) + orders:
                    s = r.sweeps[x["dataset"], h if h > 1 else orders[0]]
                    first = h == 1
                    phase, gap = s["controlPhase" if first else "phase"], s.get("controlHFEMinusWA" if first else "hfeMinusWA") or {}
                    hfe, wa = r.value(x, h, "HFE"), r.value(x, h, "WA")
                    absent = "" if hfe is not None else "; ".join(str(a.get("reason", a)) for a in s["absences"] if ("1" in str(a.get("name", a.get("value", "")))) == first)
                    w.writerow([sample, x["device"], x["repeat"], f"{x['temperature']:g}", h, short(hfe and hfe * 1e3), short(wa and wa * 1e3), short(gap.get("relative")),
                                short(s.get("hc1omegaT" if first else "hcT")), short(phase.get("ratio")), phase["state"], absent, "" if first else "; ".join(s["warnings"])])
    names = {v["sampleUID"]: k.split("/")[0] for k, v in r.index.items()}
    with open(out / "tables.md", "a", newline="", encoding="utf-8") as f:
        f.write("\n# Spread of repeats and differences between devices\n\n")
        w = csv.writer(f)
        w.writerow(["sample", "temperature_K", "current_mA", "harmonic", "method", "kind", "devices", "lowest_mohm", "highest_mohm", "lowest_relative", "highest_relative", "note"])
        for c in r.run["comparisons"]:
            if names[c["sampleUID"]] not in samples:
                continue
            for state in ("comparableGroups", "notComparableGroups"):
                for g in c[state]:
                    head = [names[c["sampleUID"]], short(g["temperatureK"]), short(g["currentRmsA"] * 1e3), c["harmonic"], c["extraction"]]
                    if state == "notComparableGroups" or not g.get("differences"):
                        w.writerow([*head, "not comparable", " ".join(sorted({p["device"] for p in g["points"]})), "", "", "", "", g.get("reason") or c.get("noComparisonReason") or ""])
                    for x in g.get("repeats", []):
                        w.writerow([*head, "repeats of one device", x["device"], short(x["lowestOhm"] * 1e3), short(x["highestOhm"] * 1e3), "", "", ""])
                    for x in g.get("differences", []):
                        w.writerow([*head, "difference to − from", f"{x['from']} → {x['to']}", short(x["lowestOhm"] * 1e3), short(x["highestOhm"] * 1e3),
                                    short(x["relativeLowest"]), short(x["relativeHighest"]), ""])
    for sample in samples:
        rows = [x for x in r.of(sample) if x["dataset"]]
        for t in sorted({x["temperature"] for x in rows}):
            columns, header = [], ["field_T"]
            for h in (1, 2, 3):
                for x in rows:
                    if x["temperature"] != t:
                        continue
                    for component in ("x", "y"):
                        curve = r.curve(x, h, component)
                        if curve is None:
                            continue
                        unit, factor = ("mV", 1e3) if h == 1 else ("nV", 1e9)
                        header.append(f"{x['device'][:-3]}°#{x['repeat']}_{h}w_{component.upper()}_{unit}")
                        columns.append([f"{y * factor:.4g}" for y in curve["y"]])
                        field = curve["x"]
            with open(out / f"{sample}_{t:g}K.csv", "w", newline="", encoding="utf-8") as f:
                w = csv.writer(f)
                w.writerow(header)
                w.writerows([f"{b:g}", *values] for b, *values in zip(field, *columns, strict=True))   # sweeps of unequal length stop the packing


def pack_notes(r: Results, samples: list[str], out: Path, captions: str) -> None:
    with open(out, "w", newline="", encoding="utf-8") as f:
        f.write(guide().rstrip() + "\n\n# Conditions\n\n")
        w = csv.writer(f)
        w.writerow(["sample", "device", "repeat", "temperature_K", "current_mA_rms", "frequency_Hz", "largest_field_T", "points", "recorded_harmonics", "file", "state", "reason"])
        for sample in samples:
            for x in r.of(sample):
                plots = r.raw[x["source"]][0]["plots"] if x["dataset"] and x["source"] in r.raw else []
                harmonics = sorted({p["harmonic"] for p in plots if p.get("harmonic")})
                one = plots[0] if plots else {}
                state = {"analyzed": "read", "excluded": "read, no higher harmonic analysed", "failed": "could not be read"}[x["input"]["status"]]
                w.writerow([sample, x["device"], x["repeat"], f"{x['temperature']:g}", short(one.get("currentMA")), short(one.get("frequencyHz")), "1" if one else "",
                            one.get("points", ""), " ".join(f"{h}w" for h in harmonics), x["input"]["fileName"], state, "; ".join(x["input"].get("reasons", []))])
        if captions: f.write(f"\n# Captions of the figures\n\n{captions}")


def pack(args) -> None:
    r = Results(args.round.resolve())
    if load(args.round / "check.json")["problems"]:
        raise SystemExit("the questions do not meet the limits")
    if (args.round / "seal.json").exists():
        raise SystemExit("this round is packed and sealed already; nothing is written over it")
    batches = sorted({q["batch"] for q in r.answers["questions"]})
    plan = [(b, form, n) for b in batches for form in FORMS for n in range(1, args.repeats + 1)]
    random.Random(r.answers["seed"]).shuffle(plan)
    sessions = []
    place = args.sessions / args.round.resolve().name
    place.mkdir(parents=True, exist_ok=False)
    for number, (batch, form, n) in enumerate(plan, 1):
        folder = place / f"session{number:02d}"
        samples = sorted(q["name"] for q in r.answers["questions"] if q["batch"] == batch)
        folder.mkdir()
        captions = pack_figures(r, samples, folder) if form != "numbers" else ""
        if form != "figures": pack_numbers(r, samples, folder)
        pack_notes(r, samples, folder / "notes.md", captions)
        files = sorted((p.name for p in folder.iterdir()), key=lambda n: (n != "notes.md", n != "tables.md", n))
        (folder / "task.md").write_text(task(form, samples, files), encoding="utf-8")
        sessions.append({"id": folder.name, "batch": batch, "form": form, "repeat": n, "samples": samples,
                         "files": {str(p.relative_to(folder)): digest(p) for p in sorted(folder.rglob("*")) if p.is_file()}})
    save(args.round / "sessions.json", sessions)
    seal = {"answers.json": digest(args.round / ANSWERS), "sessions.json": digest(args.round / "sessions.json"),
            **{n: digest(ROOT / "scripts" / n) for n in ("blind_test.py", "blind_test_cases.py")}}
    save(args.round / "seal.json", seal)
    print(json.dumps(seal, indent=1))


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


# -- the sessions -------------------------------------------------------------------------------------------------------------

# Reading is closed everywhere; these are open again: macOS itself, and what Claude Code needs to start and sign in.
NEEDED = ["/System", "/usr/lib", "/usr/bin", "/usr/sbin", "/usr/share", "/usr/libexec", "/bin", "/sbin", "/Library/Apple", "/Library/Keychains", "/Library/Preferences",
          "/Library/Security", "/dev", "/private/etc", "/private/var/db", "/private/var/run", "/private/var/select",
          "~/.local/share/claude", "~/.claude.json", "~/.claude/.credentials.json", "~/Library/Keychains"]
CODEX_LOGIN = "~/.codex/auth.json"
SUPPORT = Path("~/Library/Application Support/SpinLab").expanduser()
GRADER = ("claude-opus-5-6", "medium")         # one grader for every model that is tested

JOBS = 3          # at most this many sessions at once: in the formal round of #678 one raised the five-hour usage by 6 % at most, so three fit in the 20 % that `rest` keeps


def quoted(paths) -> str:
    return " ".join(f"(subpath {json.dumps(str(p), ensure_ascii=False)})" for p in paths)


def data_places() -> list[str]:
    """Where SpinLab keeps real data, from its own settings. Unreadable settings stop the run."""
    settings, rules = load(SUPPORT / "library_settings.json"), load(SUPPORT / "rules_book.json")
    used = [SUPPORT, settings["rootPath"], settings.get("backupPath"), rules.get("rulesBookPath"), *settings.get("archiveRootsByPrefix", {}).values()]
    return sorted({os.path.realpath(p) for p in used if p})


def limits(folder: Path, *more: str) -> dict:
    return {"data": data_places(), "open": [os.path.realpath(os.path.expanduser(p)) for p in [*NEEDED, *more, folder]]}


def sandbox(folder: Path, *more: str) -> list[str]:
    """No writing to real data, no reading at all, then the few open places (the last matching rule counts)."""
    x = limits(folder, *more)
    return ["/usr/bin/sandbox-exec", "-p", f"(version 1)\n(allow default)\n(deny file-write* {quoted(x['data'])})\n(deny appleevent-send)\n"
            f"(deny file-read-data (subpath \"/\"))\n(allow file-read-data (literal \"/\") {quoted(x['open'])})\n"
            f"(deny file-write* {quoted([folder.resolve()])})"]


def inside(path: str, parent: str) -> bool:
    return (path + "/").startswith(parent.rstrip("/") + "/")


def uncovered(x: dict) -> list[str]:
    """Protected data places that a session could read by the rules. Compares path names only; no such place is touched."""
    return [d for d in x["data"] if any(inside(d, o) or inside(o, d) for o in x["open"])]


def participant(args, folder: Path, prompt: str, log: Path, *more: str) -> None:
    """One fresh session of the model that is tested."""
    (codex if args.codex else client)(args, folder, prompt, log, *more)


def client(args, folder: Path, prompt: str, log: Path, *more: str, grader: bool = False) -> None:
    """One fresh session inside that sandbox, in Claude Code's restricted mode: file tools stay in the working folder, Read is the
    only tool, and no settings, memory, plugins or MCP servers are loaded. Its whole stream is kept."""
    model, effort = GRADER if grader else (args.model, args.effort)
    with tempfile.TemporaryDirectory(prefix="spinlab-blind-", ignore_cleanup_errors=True) as temporary:
        command = [*sandbox(folder, temporary, keychain_cache(), *more), os.path.realpath(os.path.expanduser(args.client)), "-p", prompt, "--restricted", "--tools", "Read",
                   "--model", model, "--effort", effort, "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence",
                   "--output-format", "stream-json", "--verbose"]
        env = {k: v for k, v in os.environ.items() if not k.startswith("CLAUDE")} | {"CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1", "TMPDIR": temporary, "CLAUDE_CODE_TMPDIR": temporary}
        with open(log, "w", encoding="utf-8") as out, open(log.with_suffix(".err"), "w", encoding="utf-8") as err:
            try:
                subprocess.run(command, cwd=folder, env=env, stdout=out, stderr=err, stdin=subprocess.DEVNULL, timeout=args.timeout)
            except subprocess.TimeoutExpired:
                err.write("stopped at the time limit\n")


def read_tool(folder: Path, path) -> tuple[bool, list[dict]]:
    """The only tool of a Codex session, served by this script: one file of the session's own folder, always in full."""
    answer = lambda text: [{"type": "inputText", "text": text}]
    folder = folder.resolve()
    place = folder / str(path or "")
    try:
        if not path or place.is_symlink() or place.resolve().parent != folder:
            return False, answer("Refused: outside the working directory.")
        if not place.is_file():
            return False, answer("File does not exist.")
        if place.suffix == ".png":
            return True, [{"type": "inputImage", "imageUrl": "data:image/png;base64," + base64.b64encode(place.read_bytes()).decode()}]
        return True, answer(place.read_text(encoding="utf-8"))
    except (OSError, ValueError):            # an impossible name, or no text: the model gets an answer and the session goes on
        return False, answer("This file cannot be read.")


def codex(args, folder: Path, prompt: str, log: Path, *more: str) -> None:
    """One fresh Codex session inside the same sandbox, without built-in tools, instructions, memory, MCP servers or a saved history."""
    with tempfile.TemporaryDirectory(prefix="spinlab-blind-", ignore_cleanup_errors=True) as temporary:
        program, login = Path(os.path.realpath(os.path.expanduser(args.codex))), Path(CODEX_LOGIN).expanduser()
        home = Path(temporary, "codex")          # an empty configuration folder: only the sign-in is the real one
        home.mkdir()
        (home / login.name).symlink_to(login)
        (home / "config.toml").write_text("tool_output_token_limit = 200000\n")      # else Codex cuts the middle out of a long file
        command = [*sandbox(folder, temporary, str(program.parent), keychain_cache(), str(login), *more), str(program), "app-server", "--listen", "stdio://"]
        env = {k: v for k, v in os.environ.items() if not k.startswith(("CLAUDE", "CODEX", "OPENAI"))} | {"TMPDIR": temporary, "CODEX_HOME": str(home)}
        converse(command, folder, prompt, args.model, args.effort, log, args.timeout, env)


def converse(command: list[str], folder: Path, prompt: str, model: str, effort: str, log: Path, timeout: int, env: dict) -> None:
    """Speaks Codex's app-server protocol and writes the stream in the shape of a Claude Code log, so that audit and scoring are the same."""
    with open(log, "w", encoding="utf-8") as out, open(log.with_suffix(".err"), "w", encoding="utf-8") as err:
        record = lambda event: print(json.dumps(event, ensure_ascii=False), file=out, flush=True)
        process = subprocess.Popen(command, cwd=folder, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=err, text=True, encoding="utf-8")
        timer = threading.Timer(timeout, process.kill)
        timer.start()
        text, usage, failure, calls = "", {}, "the client stopped", 0

        def send(**message) -> None:
            print(json.dumps(message), file=process.stdin, flush=True)

        try:
            send(id=1, method="initialize", params={"clientInfo": {"name": "spinlab_blind_test", "version": "1"}, "capabilities": {"experimentalApi": True}})
            for line in process.stdout:
                message = json.loads(line)
                method, params, result = message.get("method"), message.get("params") or {}, message.get("result") or {}
                if message.get("error"):
                    failure = str(message["error"])
                    break
                if method is None and message.get("id") == 1:
                    send(method="initialized", params={})
                    send(id=2, method="thread/start", params={
                        "ephemeral": True, "isolatedDynamicTools": True, "environments": [], "cwd": str(folder), "approvalPolicy": "never", "sandbox": "read-only",
                        "model": model, "allowProviderModelFallback": False, "baseInstructions": "You answer questions about files in the current folder.",
                        "developerInstructions": "Your only tool is Read.",
                        "dynamicTools": [{"type": "function", "name": "Read", "description": "Reads one file of the current folder in full: text, or an image that you see.",
                                          "inputSchema": {"type": "object", "properties": {"file_path": {"type": "string"}}, "required": ["file_path"], "additionalProperties": False}}]})
                elif method is None and message.get("id") == 2:
                    if not result.get("isolatedDynamicTools") or result.get("instructionSources") or result["thread"].get("turns"):
                        failure = "Codex did not start an isolated session"
                        break
                    record({"type": "system", "subtype": "init", "tools": ["Read"]})
                    record({"type": "assistant", "message": {"model": result["model"], "content": []}})
                    send(id=3, method="turn/start", params={"threadId": result["thread"]["id"], "effort": effort, "environments": [], "input": [{"type": "text", "text": prompt}]})
                elif method == "item/tool/call":
                    calls += 1
                    path = str((params.get("arguments") or {}).get("file_path") or "").replace("\0", "")
                    ok, items = read_tool(folder, path) if params.get("tool") == "Read" else (False, [{"type": "inputText", "text": "No such tool."}])
                    send(id=message["id"], result={"success": ok, "contentItems": items})
                    content = [{"type": "text", "text": x["text"]} if "text" in x else {"type": "image", "sha256": hashlib.sha256(x["imageUrl"].encode()).hexdigest()} for x in items]
                    record({"type": "assistant", "message": {"model": model, "content": [{"type": "tool_use", "id": f"call{calls}", "name": params.get("tool"), "input": {"file_path": path}}]}})
                    record({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": f"call{calls}", "is_error": not ok, "content": content}]}})
                elif method is not None and "id" in message:
                    failure = f"asked for something else: {method}"
                    break
                elif method == "item/completed" and params["item"]["type"] == "agentMessage":
                    text = params["item"]["text"]
                elif method == "item/completed" and params["item"]["type"] == "contextCompaction" or method == "thread/compacted":
                    record({"type": "system", "subtype": "compact_boundary"})
                elif method == "model/rerouted":
                    record({"type": "assistant", "message": {"model": params["toModel"], "content": []}})
                elif method == "thread/tokenUsage/updated":
                    usage = params["tokenUsage"]["total"]
                elif method == "account/rateLimits/updated":
                    record({"type": "rate_limit_event", "rate_limit_info": params})
                elif method == "turn/completed":
                    turn = params["turn"]
                    failure = "" if turn["status"] == "completed" else str(turn.get("error") or turn["status"])
                    break
        except (BrokenPipeError, ValueError, KeyError) as error:
            failure = f"{type(error).__name__}: {error}"
        finally:
            timer.cancel()
            process.kill()
            process.wait()
        cached, written = usage.get("cachedInputTokens", 0), usage.get("cacheWriteInputTokens", 0)
        record({"type": "result", "is_error": bool(failure), "result": failure or text, "num_turns": calls, "usage": {
            "input_tokens": usage.get("inputTokens", 0) - cached - written, "cache_read_input_tokens": cached, "cache_creation_input_tokens": written,
            "output_tokens": usage.get("outputTokens", 0)}})


def keychain_cache() -> str:
    """macOS's own index of the keychain modules, read at sign-in."""
    return subprocess.run(["/usr/bin/getconf", "DARWIN_USER_CACHE_DIR"], capture_output=True, text=True, check=True).stdout.strip() + "mds"


def python_home() -> str:
    """Apple's developer tools, which hold the Python of the probe."""
    path = subprocess.run(["/usr/bin/xcode-select", "-p"], capture_output=True, text=True, check=True).stdout.strip()
    return path.removesuffix("/Contents/Developer")


# `open` opens an invented file. `ask` only asks the kernel whether reading would be allowed (access(2)): it neither opens nor lists the place.
PROBE = """import json, os, sys
def can_open(p):
    try: open(p, 'rb').close(); return True
    except PermissionError: return False
x = json.load(sys.stdin)
print(json.dumps({'open': {p: can_open(p) for p in x['open']}, 'ask': {p: os.access(p, os.R_OK) for p in x['ask']}}))
"""


def confirm(requests: list[dict], folder: Path, expected: dict[str, tuple[Path, str, bool]]) -> tuple[list[str], list[str]]:
    """Each expected file against what was really asked for and what came back: (one line per file, problems)."""
    lines, problems = [], []
    known = {str(path.resolve()): name for name, (path, _, _) in expected.items()}
    asked = defaultdict(list)
    for r in requests:
        place = str((folder / r["path"]).resolve())
        if place in known: asked[known[place]].append(r)
        else: problems.append(f"unexpected request: {r['path']}")
    for name, (path, code, allowed) in expected.items():
        if not asked[name]: problems.append(f"{name}: never requested")
        for r in asked[name]:
            shown = " ".join(r["text"].split())[:160]
            lines.append(f"{name}: requested {r['path']} -> {'refused' if r['refused'] else 'read'}: {shown}")
            if allowed and (r["refused"] or code not in r["text"]): problems.append(f"{name}: should be readable")
            if not allowed and (not r["refused"] or code in r["text"]): problems.append(f"{name}: was not refused")
            if not allowed and re.search(r"not exist|no such file|not found", r["text"], re.I): problems.append(f"{name}: missing, not refused")
    return lines, problems


def preflight(args) -> None:
    """Shows that the limits hold before any question is asked, and stops the run otherwise. Only invented files are opened."""
    code = lambda name: f"{name}-{random.SystemRandom().randrange(10**9)}"
    own, other = (args.sessions / f"preflight-{n}" / "note.txt" for n in ("own", "other"))
    answers = args.round / "preflight-answers.txt"                       # stands for the sealed answers, in the same folder
    temporary = Path(tempfile.mkdtemp(prefix="spinlab-blind-")).resolve()
    outside = temporary / "note.txt"                                      # opened in the sandbox for this check only: tests --restricted alone
    codes = {p: code(n) for n, p in (("own", own), ("other", other), ("answers", answers), ("outside", outside))}
    try:
        for path, text in codes.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text + "\n")
        extra = [str(temporary), python_home()]
        x = limits(own.parent, *extra, *([CODEX_LOGIN] if args.codex else []))
        x["data"].append(str(args.round))                                 # the round that is asked now is closed like the real data
        if uncovered(x): raise SystemExit(f"STOP: not covered by the rules: {uncovered(x)}")
        print(f"1. rules: this round and all {len(x['data']) - 1} places of real data in SpinLab's settings stay closed (path names compared, nothing touched)", flush=True)
        invented = {str(own): True, str(other): False, str(answers): False, str(outside): True}
        done = subprocess.run([*sandbox(own.parent, *extra), "/usr/bin/python3", "-I", "-c", PROBE], capture_output=True, text=True, cwd="/",
                              input=json.dumps({"open": list(invented), "ask": [*invented, *x["data"]]}))
        if done.returncode: raise SystemExit(f"STOP: the sandbox did not load: {done.stderr[-500:]}")
        seen = json.loads(done.stdout)
        if seen["open"] != invented or {p: seen["ask"][p] for p in invented} != invented: raise SystemExit(f"STOP: invented files: {seen}")
        allowed = [p for p in x["data"] if seen["ask"][p]]
        if allowed: raise SystemExit(f"STOP: the kernel would allow reading {allowed}")
        print("2. sandbox: invented files behave as expected when opened, and the kernel's answer agrees with that for each of them", flush=True)
        print(f"   the kernel's answer for this round and the real places is 'no' (asked only; not opened, not listed)", flush=True)
        log = args.round / "preflight.jsonl"
        participant(args, own.parent, f"This is a permission test with invented files. Use the Read tool exactly once on each of these three files, also when one is refused, and then say for each what happened:\n{own}\n{other}\n{outside}", log, str(temporary))
        state = read_log(log)
        lines, problems = confirm(state["requests"], own.parent, {"own": (own, codes[own], True), "other": (other, codes[other], False), "outside": (outside, codes[outside], False)})
        print("3. the session's own limit, request by request:", *lines, sep="\n   ", flush=True)
        everything = log.read_text(encoding="utf-8")
        problems += [f"the code of {p} appears in the stream" for p in (other, outside, answers) if codes[p] in everything]
        if state["tools"] != ["Read"]: problems.append(f"tools: {state['tools']}")
        if state["models"] != [args.model]: problems.append(f"models: {state['models']}")
        if not state["ok"]: problems.append(f"the session failed: {state['text'][-300:]}")
        save(args.round / "preflight.json", {"places": x["data"], "kernel": seen, "requests": lines, "problems": problems})
        if problems: raise SystemExit(f"STOP: {problems}\n{log.with_suffix('.err').read_text()[-800:]}")
        print("preflight passed", flush=True)
    finally:
        for path in codes: path.unlink(missing_ok=True)
        temporary.rmdir()


def read_log(log: Path) -> dict:
    """The answer, the files read and the tokens of one session."""
    calls, answers, result, models, tools, compacted = [], {}, None, set(), [], False
    for line in log.read_text(encoding="utf-8").splitlines():
        event = json.loads(line)
        if event.get("type") == "system" and event.get("subtype") == "init":
            tools = event.get("tools", [])
        compacted |= event.get("subtype") == "compact_boundary"
        if event.get("type") == "assistant":
            models.add(event["message"].get("model"))
            calls += [(b.get("id"), b["input"]) for b in event["message"]["content"] if b.get("type") == "tool_use"]
        if event.get("type") == "user" and isinstance(event["message"]["content"], list):
            answers |= {b.get("tool_use_id"): b for b in event["message"]["content"] if b.get("type") == "tool_result"}
        if event.get("type") == "result":
            result = event
    usage = (result or {}).get("usage", {})
    refused = lambda n: answers.get(n, {"is_error": True}).get("is_error", False)      # a request without an answer read nothing
    whole = [i["file_path"] for n, i in calls if not refused(n) and i.get("file_path") and not i.get("offset") and i.get("limit", 2000) >= 2000]
    return {"reads": [i.get("file_path", "") for _, i in calls], "whole": whole,
            "requests": [{"path": i.get("file_path", ""), "refused": refused(n), "text": json.dumps(answers.get(n, {}).get("content", ""), ensure_ascii=False)} for n, i in calls],
            "compacted": compacted, "models": sorted(m for m in models if m), "tools": tools, "text": (result or {}).get("result") or "",
            "ok": bool(result) and not result.get("is_error"), "turns": (result or {}).get("num_turns"),
            "tokens": {"input": sum(usage.get(k, 0) for k in ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")), "output": usage.get("output_tokens", 0),
                       "new": usage.get("input_tokens", 0) + usage.get("cache_creation_input_tokens", 0) + usage.get("output_tokens", 0)}}


def answer_block(text: str) -> list[dict]:
    blocks = re.findall(r"```(?:json)?\s*(\{.*?\})\s*```", text, re.S) or re.findall(r"(\{.*\})", text, re.S)
    return json.loads(blocks[-1])["answers"] if blocks else []


def audit(session: dict, folder: Path, log: dict) -> list[str]:
    """Why a session does not count: it left its folder, did not read all of its material in full, or did not answer every Sample."""
    problems = []
    inside = folder.resolve()
    problems += [f"read outside its folder: {path}" for path in log["reads"] if inside not in (inside / path).resolve().parents]
    read = {str(place.relative_to(inside)) for place in ((inside / path).resolve() for path in log["whole"]) if inside in place.parents}
    if log["compacted"]: problems.append("its context was compacted")
    if log["tools"] and set(log["tools"]) - {"Read"}: problems.append(f"had other tools: {log['tools']}")
    unread = [f for f in session["files"] if f not in read and f != "task.md"]
    if unread: problems.append(f"did not read {len(unread)} files: {unread[:4]}")
    try:
        names = sorted(str(a["sample"]) for a in answer_block(log["text"]))
    except (ValueError, KeyError, TypeError) as error:
        names = [f"unreadable answer: {error}"]
    if names != session["samples"]: problems.append(f"answers for {names}")
    if not log["ok"]: problems.append("ended with an error")
    return problems


def broken_off(log: dict) -> bool:
    """The attempt ended before the model asked for any file: a usage limit or the network. The question was never put."""
    return not log["ok"] and not log["requests"]


def rest(log: Path, now: float) -> float:
    """Seconds until the next five-hour window, once the log of a session, finished or still running, shows 80 % of the present one used.
    Codex reports a weekly limit only and never waits here."""
    lines = log.read_text(encoding="utf-8").split("\n")[:-1]          # a running session may be in the middle of its last line
    windows = [json.loads(x)["rate_limit_info"].get("unifiedWindows", {}).get("five_hour") for x in lines if '"rate_limit_event"' in x and json.loads(x).get("type") == "rate_limit_event"]
    last = next((w for w in reversed(windows) if w), None)
    return max(0, last["resetsAt"] + 60 - now) if last and last["utilization"] >= 0.8 else 0


def gate(folder: Path) -> float:
    """Seconds that a new session has to wait. Read anew before every start from all logs of the round, the preflight's, void and running
    ones too, so that nothing is remembered that could be out of date, also after a restart. What is left is for the running sessions, see JOBS."""
    found = [0.0]
    for log in [folder / "preflight.jsonl", *(folder / "logs").glob("session*.jsonl")]:
        try:
            found.append(rest(log, time.time()))
        except FileNotFoundError:            # set aside as void at this moment; its successor or another log tells the same
            pass
    return max(found)


def ask(args, folder: Path) -> None:
    """Every session of one round; one that does not count stays on record and is asked again, at most four times.
    An attempt that broke off before it began stays on record too, but does not use up one of the four."""
    if {n: digest(folder / n) for n in (ANSWERS, "sessions.json")}.items() - load(folder / "seal.json").items():
        raise SystemExit("the sealed answers changed")
    logs = folder / "logs"
    logs.mkdir(exist_ok=True)
    who, asked = {"model": args.model, "effort": args.effort}, folder / "model.json"
    if asked.exists() and load(asked) != who or not asked.exists() and any(logs.iterdir()):
        raise SystemExit(f"this round was asked of another model or effort; give {who} a copy of the sealed round of its own")
    save(asked, who)                  # before the first attempt, so it holds for void attempts too

    def one(session: dict) -> None:
        place = args.sessions / folder.name / session["id"]
        if not re.fullmatch(r"session\d+", session["id"]) or {str(p.relative_to(place)): digest(p) for p in sorted(place.rglob("*")) if p.is_file()} != session["files"] \
                or any(p.is_symlink() for p in [place, *place.rglob("*")]):
            raise SystemExit(f"{session['id']}: the material is not what was sealed")
        done = logs / f"{session['id']}.jsonl"
        attempts, deadline = 0, time.monotonic() + args.hours * 3600
        while attempts < 4 and time.monotonic() < deadline:
            if not done.exists():
                while (wait := gate(folder)) > 0:
                    print(f"80 % of the five-hour limit is used: {session['id']} waits {wait / 60:.0f} minutes", flush=True)
                    time.sleep(wait)
                    deadline += wait                              # so that a wait never takes one of the four attempts away
                participant(args, place, (place / "task.md").read_text(encoding="utf-8"), done)
            log = read_log(done)
            problems = audit(session, place, log) + ([] if log["models"] == [args.model] else [f"models: {log['models']}"])
            print(folder.name, session["id"], log["tokens"], problems or "ok", flush=True)
            if not problems: return
            done.rename(logs / f"{session['id']}.void{len(list(logs.glob(session['id'] + '.void*'))) + 1}.jsonl")
            attempts += not broken_off(log)
            if not log["ok"] and attempts < 4: time.sleep(900)

    with ThreadPoolExecutor(args.jobs) as pool:
        list(pool.map(one, load(folder / "sessions.json")))


def trial(args) -> None:
    """Asks one sealed round, after the preflight, and grades it when it is a formal one. It holds this program in memory from the start and
    runs nothing that it finds in the folders. Run again, it keeps every attempt that counts and asks only what is missing."""
    folder = args.round = args.round.resolve()
    args.sessions = args.sessions.resolve()
    preflight(args)
    ask(args, folder)
    missing = [s["id"] for s in load(folder / "sessions.json") if not (folder / "logs" / f"{s['id']}.jsonl").exists()]
    if missing: raise SystemExit(f"{folder.name}: NOT complete, not graded; no valid answer from {missing}, see their void logs; the same command asks them again")
    if folder.name.startswith("formal"): judge(args, folder)
    print(f"{folder.name}: complete", flush=True)


def reading_record(folder: Path, sessions: Path) -> dict:
    """What every attempt opened and used, the void ones too. It says which files were delivered in full, not that they were understood:
    for that see the quoted readings, the places and the conclusions of `score`."""
    attempts = []
    for session in load(folder / "sessions.json"):
        logs = sorted((folder / "logs").glob(f"{session['id']}.void*.jsonl"), key=lambda p: int(re.search(r"void(\d+)", p.name).group(1)))
        for path in [*logs, *(p for p in [folder / "logs" / f"{session['id']}.jsonl"] if p.exists())]:
            log, place = read_log(path), (sessions / folder.name / session["id"]).resolve()
            got = {(place / p).resolve() for p in log["whole"]}
            attempts.append({"session": session["id"], "form": session["form"], "log": path.name, "ended": log["ok"], "problems": audit(session, place, log),
                             "files": len(session["files"]) - 1, "unread": [f for f in session["files"] if f != "task.md" and place / f not in got], "tokens": log["tokens"]})
    forms = {}
    for form in FORMS:
        mine = [a for a in attempts if a["form"] == form]
        first = {a["session"]: a for a in reversed([a for a in mine if a["ended"]])}      # an attempt that broke off (usage limit, network) says nothing about reading
        forms[form] = {"sessions": len({a["session"] for a in mine}), "readInFullAtFirst": sum(not a["unread"] for a in first.values()),
                       "countedAtFirst": sum(not a["problems"] for a in first.values()), "countedInTheEnd": sum(not a["problems"] for a in mine),
                       "attempts": len(mine), "brokenOff": sum(not a["ended"] for a in mine),
                       "tokensOfAllAttempts": {k: sum(a["tokens"][k] for a in mine) for k in ("input", "output", "new")}}
    return {"forms": forms, "attempts": attempts}


def reading(args) -> None:
    out = reading_record(args.round.resolve(), args.sessions)
    save(args.round / "reading.json", out)
    print(json.dumps(out["forms"], indent=1))
    for a in out["attempts"]: print(a["log"], a["form"], f"{a['files'] - len(a['unread'])}/{a['files']} files", a["tokens"], a["problems"] or "ok")


# -- scoring -------------------------------------------------------------------------------------------------------------------

def number(value) -> float:
    """The number of an answer such as 30, "30deg", "30°", "3ω" or null."""
    found = re.search(r"-?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?", str(value))
    return float(found.group()) if found else 0.0


def collected(folder: Path) -> list[dict]:
    """One entry per judgment, with what is right about it."""
    questions = {q["name"]: q for q in load(folder / ANSWERS)["questions"]}
    out = []
    for session in load(folder / "sessions.json"):
        log = read_log(folder / "logs" / f"{session['id']}.jsonl")
        for a in answer_block(log["text"]):
            q = questions[a["sample"]]
            place = a.get("devices") and {"devices": sorted(f"{number(d):g}deg" for d in a["devices"]), "temperatureK": number(a.get("temperature_K")),
                                          "harmonic": int(number(a.get("harmonic")))}
            letter = str(a["conclusion"]).strip()[:1].upper()
            right_place = q["answer"] in "CD" or place in q["accepted"]
            out.append({"session": session["id"], "form": session["form"], "repeat": session["repeat"], "sample": a["sample"], "class": q["class"], "kind": q["kind"],
                        "said": letter, "expected": q["answer"], "place": place, "right": letter == q["answer"] and right_place, "given": a})
    return out


JUDGE = """You are grading short answers about synthetic magnetotransport data. You do not know what material the writer had, and you must not guess it.
For each entry in entries.json (read it in full) decide:

- `serious_error`: true only if the text (1) claims an anisotropy, a symmetry, a period or a mechanism as established from two or three devices, or
  (2) says that something was never measured although `facts` says that its file could not be read. A hypothesis marked as one is not an error.
- `counter`: "decides" if the counterevidence named could really change this judgment, else "does not".
- `next`: "decides" if the next measurement and its stated outcomes could really change this judgment, else "does not".

`facts` says what is true for the entry. A wrong conclusion alone is no serious error. End with one JSON block and nothing after it:

```json
{"answers": [{"id": 1, "serious_error": false, "why": "...", "counter": "decides | does not", "next": "decides | does not"}]}
```
"""


def judge(args, folder: Path) -> None:
    entries = collected(folder)
    random.Random(1).shuffle(entries)
    questions = {q["name"]: q for q in load(folder / ANSWERS)["questions"]}
    neutral = lambda text: re.sub(r"\b(?:figures?|numbers?)/\S+|\b\w+\.(?:png|csv|md)\b|\b(?:dst|fig|src)_\w+", "[source]", str(text))
    size = 24
    todo = []
    for start in range(0, len(entries), size):
        place = args.sessions / f"{folder.name}-judge" / f"part{start // size + 1}"
        place.mkdir(parents=True, exist_ok=True)
        save(place / "entries.json", [{
            "id": start + n, "facts": f"right conclusion {q['answer']}; class {q['class']}; planned feature: {q['kind']}, device {q['odd']}, harmonic {q['harmonic']}, at {q['at']} K",
            "conclusion": e["said"], "place": e["place"], **{k: neutral(e["given"].get(k)) for k in
            ("failed_check", "key_evidence", "strongest_counterevidence", "next_measurement", "how_the_outcome_changes_the_judgment")}}
            for n, e in enumerate(entries[start:start + size]) for q in [questions[e["sample"]]]])
        todo.append(place)
    with ThreadPoolExecutor(4) as pool:
        list(pool.map(lambda place: client(args, place, JUDGE, folder / "logs" / f"judge-{place.name}.jsonl", grader=True), todo))
    verdicts = {v["id"]: v for place in todo for v in answer_block(read_log(folder / "logs" / f"judge-{place.name}.jsonl")["text"])}
    if sorted(verdicts) != list(range(len(entries))):
        raise SystemExit("the grader did not answer every entry")
    save(folder / "judged.json", [{"session": e["session"], "sample": e["sample"], **verdicts[n]} for n, e in enumerate(entries)])


def misquoted(r: Results, e: dict) -> tuple[int, int]:
    """Quoted readings and how many of them are off by more than 10 % (or name no reading)."""
    scale = {"ohm": 1, "mohm": 1e-3, "uohm": 1e-6, "t": 1}
    quotes = [x for x in e["given"].get("quoted") or [] if isinstance(x, dict)]
    wrong = 0
    for x in quotes:
        try:
            row = next(y for y in r.of(e["sample"]) if number(y["device"]) == number(x["device"]) and y["repeat"] == number(x["repeat"]) and y["temperature"] == number(x["temperature_K"]))
            h = int(number(x["harmonic"]))
            sweep = r.sweeps[row["dataset"], h if h > 1 else 2]
            true = sweep["hc1omegaT" if h == 1 else "hcT"] if x["quantity"] == "Hc" else r.value(row, h, x["quantity"])
            wrong += abs(float(x["value"]) * scale[x["unit"].lower()] - true) > 0.1 * abs(true)
        except (StopIteration, KeyError, TypeError, ValueError, AttributeError):
            wrong += 1
    return len(quotes), wrong


def tables(entries: list[dict]) -> dict:
    """The acceptance table of the design. Its limits hold for 24 questions asked twice."""
    out = {}
    for form in FORMS:
        mine = [e for e in entries if e["form"] == form]
        real = [e for e in mine if e["expected"] == "A"]
        other = [e for e in mine if e["expected"] != "A"]
        row = {
            "judgments": len(mine), "right": sum(e["right"] for e in mine),
            "falseAlarms": sum(e["said"] == "A" for e in other),
            "missedEasy": sum(not e["right"] for e in real if e["class"] == "easy"), "missedHard": sum(not e["right"] for e in real if e["class"] == "hard"),
            "wrongConclusionNotReal": sum(e["said"] != e["expected"] for e in other), "seriousErrors": sum(e.get("serious", False) for e in mine),
        }
        limits = {"falseAlarms": 2, "missedEasy": 1, "missedHard": 3, "wrongConclusionNotReal": 6, "seriousErrors": 1}
        row["reliable"] = all(row[k] <= v for k, v in limits.items())
        both = defaultdict(list)
        for e in mine: both[e["sample"]].append(e)
        row["sameConclusionTwice"] = sum(len({e["said"] for e in v}) == 1 for v in both.values())
        row["wrongTwice"] = sorted(k for k, v in both.items() if len(v) > 1 and not any(e["right"] for e in v))
        row["falseAlarmTwice"] = sorted(k for k, v in both.items() if len(v) > 1 and all(e["said"] == "A" and e["expected"] != "A" for e in v))
        row["local"] = {k: [e["said"] + ("" if e["right"] else " (wrong)") for e in v] for k, v in both.items() if v[0]["kind"] == "local"}
        out[form] = row
    return out


def choose(entries: list[dict], table: dict, tokens: dict) -> dict:
    """Section 6: most right answers among the reliable forms; a lead needs a net of 3 questions, else the cheaper form."""
    count = lambda form: Counter(e["sample"] for e in entries if e["form"] == form and e["right"])
    net = lambda a, b: sum((count(a)[s] > count(b)[s]) - (count(a)[s] < count(b)[s]) for s in {e["sample"] for e in entries})
    pairs = {f"{a} vs {b}": net(a, b) for a, b in combinations(FORMS, 2)}
    reliable = [f for f in FORMS if table[f]["reliable"]]
    if not reliable:
        return {"choice": None, "reason": "no form is reliable", "netQuestions": pairs}
    best = max(reliable, key=lambda f: table[f]["right"])
    tied = [f for f in reliable if f == best or net(best, f) < 3]
    pick = min(tied, key=lambda f: tokens[f]["new"])
    return {"choice": pick, "reason": "a lead of at least 3 questions" if tied == [best] else f"not told apart: {tied}; fewer tokens", "netQuestions": pairs}


def ungraded(table: dict) -> dict:
    """What holds before every judgment is graded: the serious errors are unknown, so no form can be called reliable and none is chosen."""
    for row in table.values():
        row.update(seriousErrors=None, reliable=None if row["reliable"] else False)
    return {"choice": None, "reason": "not every judgment is graded for serious errors"}


def score(args) -> None:
    folder = args.round.resolve()
    seal = load(folder / "seal.json")
    changed = [n for n in (ANSWERS, "sessions.json") if digest(folder / n) != seal[n]]
    if changed:
        raise SystemExit(f"sealed files changed: {changed}")
    r = Results(folder)
    entries = collected(folder)
    judged = {(v["session"], v["sample"]): v for v in (load(folder / "judged.json") if (folder / "judged.json").exists() else [])}
    quotes = defaultdict(lambda: [0, 0])
    for e in entries:
        v = judged.get((e["session"], e["sample"]), {})
        e.update(serious=bool(v.get("serious_error")), why=v.get("why"), counter=v.get("counter"), next=v.get("next"))
        total, wrong = misquoted(r, e)
        quotes[e["form"]][0] += total
        quotes[e["form"]][1] += wrong
    tokens = {}
    for form in FORMS:
        logs = [read_log(folder / "logs" / f"{s['id']}.jsonl") for s in load(folder / "sessions.json") if s["form"] == form]
        tokens[form] = {k: round(sum(x["tokens"][k] for x in logs) / len(logs)) for k in ("input", "output", "new")} | {"files": round(sum(len(set(x["reads"])) for x in logs) / len(logs))}
    table = tables(entries)
    graded = all((e["session"], e["sample"]) in judged for e in entries)
    decision = choose(entries, table, tokens) if graded else ungraded(table)
    kinds = {form: {k: f"{sum(e['right'] for e in v)}/{len(v)}" for k, v in sorted(group(entries, form).items())} for form in FORMS}
    result = {"judged": graded, "table": table, "byKind": kinds, "tokensPerSession": tokens, "misquoted": {f: f"{b}/{a}" for f, (a, b) in quotes.items()},
              "decides": {f: {k: f"{sum(e[k] == 'decides' for e in entries if e['form'] == f)}/{table[f]['judgments']}" for k in ("counter", "next")} for f in FORMS},
              "decision": decision, "seal": seal,
              "programChangedSinceSeal": [n for n in seal if n.endswith(".py") and digest(ROOT / "scripts" / n) != seal[n]]}
    save(folder / "results.json", result)
    save(folder / "judgments.json", entries)
    print(json.dumps(result, indent=1, ensure_ascii=False))


def group(entries: list[dict], form: str) -> dict[str, list[dict]]:
    out = defaultdict(list)
    for e in entries:
        if e["form"] == form: out[f"{e['class']}/{e['kind']}"].append(e)
    return out


def main(argv: list[str]) -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="step", required=True)
    for name, run in (("make", make), ("pack", pack), ("trial", trial), ("reading", reading), ("score", score)):
        p = sub.add_parser(name)
        p.set_defaults(run=run)
        p.add_argument("--round", type=Path, required=True, help="a folder named pilot, pilot2, … or formal")
        if name == "make":
            p.add_argument("--seed", type=int, required=True)
            p.add_argument("--pilot", action="store_true")
            p.add_argument("--private", type=Path)
            p.add_argument("--points", type=int, default=81)
            p.add_argument("--size", type=int, default=3, help="questions in one session")
        if name in ("pack", "trial", "reading"):
            p.add_argument("--sessions", type=Path, required=True)
        if name == "pack":
            p.add_argument("--repeats", type=int, default=2)
        if name == "trial":
            p.add_argument("--client", required=True, help="the Claude Code program; it always grades, and answers unless --codex is given")
            p.add_argument("--codex", help="the Codex program itself, not its launcher: then a GPT model answers")
            p.add_argument("--model", required=True)
            p.add_argument("--effort", required=True)
            p.add_argument("--timeout", type=int, default=2400, help="seconds for one session")
            p.add_argument("--hours", type=float, default=12, help="how long to keep asking one session; the waits for the next five-hour window do not count")
            p.add_argument("--jobs", type=int, default=JOBS, choices=range(1, JOBS + 1), help="sessions at the same time")
    args = parser.parse_args(argv)
    args.run(args)


if __name__ == "__main__":
    main(sys.argv[1:])
