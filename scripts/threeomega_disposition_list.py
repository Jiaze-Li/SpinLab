#!/usr/bin/env python3
"""Make the 3ω disposition list that the real V1 -> V2 migration needs (#439, #322; design #381 §4.4).

Reads a V1 Library (never writes it) and classifies every 3ω (`3w`) Zurich LVM field-sweep file
(first column `Field`) the way the measurement-semantics audit did, on the front column group:

  - noise floor: the file's 1st lock-in amplitude (mean of |1st R|) is below the instrument noise
    level, 50 µV  -> "declined" (not standardized). On the real Library the files fall on either side
    of that level with a gap of more than 5x, so the exact level does not decide any file; the script
    checks that gap every run.
  - two channels agree (among the other files): |1st R - 2nd R| / |1st R| < 0.2 % at every row
    -> "oneOmegaOnly"

The script reads the files on its own rules, not with the app's loader, so it pins the audit's numbers:
it writes a list only when it finds the audit's 820 Field files, every one of them with readable rows,
and exactly 6 + 107 entries. The migration then checks the list again on its side: its preflight stops
if any listed SHA-256 is not the content of a measurement file of the Library it migrates.

`--diagnose` prints the aggregate numbers behind the rule (counts, gap ratios, histograms) and writes
nothing; that is how the rule was matched to the audit's counts on the real Library (#322).

The migration tool only accepts a list with exactly 6 oneOmegaOnly and 107 declined entries and the
recorded digest, so this script writes the list only when it finds exactly those counts with a clear
noise gap. Otherwise it writes nothing and prints the numbers it found.

The list holds content SHA-256 values only, but it is made from private data: keep it on this machine,
outside the repository (`--out` must not be inside the repository or the Library). It prints counts
and the digest only, never file names or paths, so the summary can be posted publicly.

Usage: python3 -I scripts/threeomega_disposition_list.py --library-root <V1 Library> --out <file>
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import re
import statistics
import sys
from pathlib import Path

EXPECTED_ONE_OMEGA_ONLY = 6
EXPECTED_DECLINED = 107
EXPECTED_FIELD_FILES = 820
AGREE_TOLERANCE = 0.002
MIN_NOISE_GAP = 5.0
NOISE_LEVEL_V = 5e-5
MIN_COLUMNS = 10
COL_1ST_R = 3
COL_2ND_R = 7


def first_column_name(header: str) -> str | None:
    """Mirrors ZurichLVMLoader._parseHeaderMetadata: the name before `1st X` in the first line."""
    parts = [p.strip() for p in header.split("\t") if p.strip()]
    if len(parts) >= MIN_COLUMNS:
        return parts[0]
    text = re.sub("is zurich", "\t", header, flags=re.IGNORECASE)
    for segment in [s.strip() for s in text.split("\t") if s.strip()]:
        index = segment.find("1st X")
        if index > 0:
            return segment[:index].strip() or None
    return None


def data_rows(lines: list[str]) -> list[list[float]]:
    """Rows after the `Tableau:` marker, or from the first numeric row (same fallback as the loader)."""
    start = next((i + 1 for i, line in enumerate(lines) if line.strip().startswith("Tableau:")), None)
    if start is None:
        start = next((i for i, line in enumerate(lines) if _number(line.split("\t")[0]) is not None), None)
    if start is None:
        return []
    rows = []
    for line in lines[start:]:
        fields = line.rstrip("\r\n").split("\t")
        if len(fields) <= COL_2ND_R:
            continue
        r1, r2 = _number(fields[COL_1ST_R]), _number(fields[COL_2ND_R])
        if r1 is not None and r2 is not None:
            x1, x2 = _number(fields[1]), _number(fields[5])
            rows.append([r1, r2, x1 if x1 is not None else math.nan, x2 if x2 is not None else math.nan, len(fields)])
    return rows


def _number(text: str) -> float | None:
    try:
        value = float(text.strip())
    except ValueError:
        return None
    return value if math.isfinite(value) else None


def workflow_of(sidecar: Path) -> str | None:
    try:
        data = json.loads(sidecar.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return data.get("workflowOverride") or data.get("workflow")


def candidate_files(root: Path):
    """Every `.lvm` under a sample's measurements folder whose sidecar says workflow `3w`."""
    for measurements in sorted(root.glob("batches/**/samples/*/measurements")):
        for path in sorted(measurements.rglob("*")):
            if path.is_file() and path.suffix.lower() == ".lvm":
                if workflow_of(Path(str(path) + ".spinlab.json")) == "3w":
                    yield path


def field_files(root: Path, unreadable: list[int] | None = None) -> list[dict]:
    files = []
    for path in candidate_files(root):
        raw = path.read_bytes()
        lines = raw.decode("utf-8", errors="replace").splitlines()
        if not lines or first_column_name(lines[0]) != "Field":
            continue
        rows = data_rows(lines)
        if not rows:
            if unreadable is not None:
                unreadable.append(1)
            continue
        files.append({
            "sha256": hashlib.sha256(raw).hexdigest(),
            "amplitude": statistics.fmean(abs(r[0]) for r in rows),
            "agree": all(abs(r[0]) > 0 and abs(r[0] - r[1]) / abs(r[0]) < AGREE_TOLERANCE for r in rows),
            "rows": rows,
        })
    return files


def classify(root: Path) -> dict:
    unreadable: list[int] = []
    files = field_files(root, unreadable)
    threshold = NOISE_LEVEL_V
    below = [f["amplitude"] for f in files if f["amplitude"] < threshold]
    above = [f["amplitude"] for f in files if f["amplitude"] >= threshold]
    if not below or not above:
        gap = 0.0
    else:
        low, high = max(below), min(above)
        gap = math.inf if low <= 0 else high / low
    by_sha: dict[str, str] = {}
    conflicts = 0
    for f in files:
        disposition = "declined" if f["amplitude"] < threshold else ("oneOmegaOnly" if f["agree"] else None)
        if disposition is None:
            continue
        if by_sha.setdefault(f["sha256"], disposition) != disposition:
            conflicts += 1
    return {
        "fieldFiles": len(files),
        "unreadableFieldFiles": len(unreadable),
        "noiseGapRatio": gap,
        "noiseThresholdV": threshold,
        "declinedFiles": sum(1 for f in files if f["amplitude"] < threshold),
        "agreeFiles": sum(1 for f in files if f["amplitude"] >= threshold and f["agree"]),
        "entries": by_sha,
        "conflicts": conflicts,
    }


def _rel(a: float, b: float) -> float:
    return abs(a - b) / abs(a) if a != 0 else math.inf


def diagnose(root: Path) -> list[str]:
    """Aggregate numbers only (no names, paths or per-file values), to find the audit's rule when the
    default rule does not give 6 / 107. Writes nothing."""
    files = field_files(root)
    if len(files) < 108:
        return [f"files {len(files)}: too few Field files to diagnose"]
    out = [f"files {len(files)}; 21-column (L1x) {sum(1 for f in files if max(r[4] for r in f['rows']) >= 21)}"]
    l1x = [max(r[4] for r in f["rows"]) >= 21 for f in files]
    zero = sum(1 for f in files if all(r[0] == 0 for r in f["rows"]))
    out.append(f"all-zero 1st R files {zero}")
    stats = {
        "median|R1|": lambda rows: statistics.median(abs(r[0]) for r in rows),
        "mean|R1|": lambda rows: statistics.fmean(abs(r[0]) for r in rows),
        "max|R1|": lambda rows: max(abs(r[0]) for r in rows),
        "min|R1|": lambda rows: min(abs(r[0]) for r in rows),
        "median|X1|": lambda rows: statistics.median(abs(r[2]) for r in rows if not math.isnan(r[2])) if any(not math.isnan(r[2]) for r in rows) else 0.0,
        "max-min R1": lambda rows: max(r[0] for r in rows) - min(r[0] for r in rows),
    }
    lowest107 = {}
    for name, fn in stats.items():
        values = [fn(f["rows"]) for f in files]
        order = sorted(range(len(files)), key=lambda i: values[i])
        v = [values[i] for i in order]
        def ratio(i):
            return math.inf if v[i - 1] <= 0 < v[i] else (v[i] / v[i - 1] if v[i - 1] > 0 else 1.0)
        best = sorted(((ratio(i), i) for i in range(1, max(2, len(v) // 2))), reverse=True)[:3]
        lowest107[name] = set(order[:107])
        out.append(f"{name}: gap at rank 107 x{ratio(107):.3g}; widest gaps (ratio@count) "
                   + ", ".join(f"x{r:.3g}@{i}" for r, i in best)
                   + f"; L1x among lowest 107: {sum(1 for i in order[:107] if l1x[i])}")
        bins: dict[int, int] = {}
        for x in v:
            key = -99 if x <= 0 else math.floor(math.log10(x) * 2)
            bins[key] = bins.get(key, 0) + 1
        out.append("  half-decade counts: " + ", ".join(
            ("<=0" if k == -99 else f"1e{k / 2:g}") + f":{c}" for k, c in sorted(bins.items())))
    bins = {}
    for f in files:
        a = statistics.median(abs(r[0]) for r in f["rows"])
        b = statistics.median(abs(r[1]) for r in f["rows"])
        key = "n/a" if a <= 0 else ("<=0" if b <= 0 else f"1e{math.floor(math.log10(b / a) * 2) / 2:g}")
        bins[key] = bins.get(key, 0) + 1
    out.append("median|R2|/median|R1| half-decade counts: " + ", ".join(f"{k}:{c}" for k, c in sorted(bins.items())))
    agree_rules = {
        "R all rows": lambda rows: all(_rel(r[0], r[1]) < AGREE_TOLERANCE for r in rows),
        "R median": lambda rows: statistics.median(_rel(r[0], r[1]) for r in rows) < AGREE_TOLERANCE,
        "R 95th pct": lambda rows: sorted(_rel(r[0], r[1]) for r in rows)[int(0.95 * (len(rows) - 1))] < AGREE_TOLERANCE,
        "R of medians": lambda rows: _rel(statistics.median(abs(r[0]) for r in rows), statistics.median(abs(r[1]) for r in rows)) < AGREE_TOLERANCE,
        "X all rows": lambda rows: all(not math.isnan(r[2]) and _rel(r[2], r[3]) < AGREE_TOLERANCE for r in rows),
    }
    noise = lowest107["median|R1|"]
    for name, fn in agree_rules.items():
        hits = [i for i, f in enumerate(files) if fn(f["rows"])]
        out.append(f"agree {name}: {len(hits)}; outside lowest-107 median|R1| {sum(1 for i in hits if i not in noise)}; L1x {sum(1 for i in hits if l1x[i])}")
    return out


def digest(entries: dict[str, str]) -> str:
    """Same as ThreeOmegaDispositionList.digest: sorted `sha256=disposition` lines joined by newlines."""
    text = "\n".join(sorted(f"{sha}={disposition}" for sha, disposition in entries.items()))
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--library-root", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--diagnose", action="store_true", help="print aggregate numbers to find the rule; write nothing")
    args = parser.parse_args(argv)
    root = args.library_root.resolve()
    out = args.out.expanduser().resolve()
    repo = Path(__file__).resolve().parent.parent
    for forbidden in (root, repo):
        if out == forbidden or forbidden in out.parents:
            print(f"--out must be outside the {'Library' if forbidden == root else 'repository'}", file=sys.stderr)
            return 2
    if not (root / "batches").is_dir():
        print("--library-root has no batches/ folder: not a V1 Library", file=sys.stderr)
        return 2
    if args.diagnose:
        for line in diagnose(root):
            print("diag " + line)
        return 1

    result = classify(root)
    entries = result["entries"]
    one = sum(1 for d in entries.values() if d == "oneOmegaOnly")
    declined = sum(1 for d in entries.values() if d == "declined")
    print(f"3w Field LVM files: {result['fieldFiles']} (audit: {EXPECTED_FIELD_FILES}); without readable rows: {result['unreadableFieldFiles']}")
    print(f"noise floor: {result['declinedFiles']} files below {result['noiseThresholdV']:.3g} V, gap around it x{result['noiseGapRatio']:.3g} (need >= {MIN_NOISE_GAP:g})")
    print(f"two channels agree: {result['agreeFiles']} files")
    print(f"list entries (unique content): oneOmegaOnly {one}, declined {declined}; conflicts {result['conflicts']}")
    ok = (one == EXPECTED_ONE_OMEGA_ONLY and declined == EXPECTED_DECLINED
          and result["fieldFiles"] == EXPECTED_FIELD_FILES and result["unreadableFieldFiles"] == 0
          and result["noiseGapRatio"] >= MIN_NOISE_GAP and result["conflicts"] == 0)
    if not ok:
        print(f"NOT WRITTEN: the migration needs the audit's {EXPECTED_FIELD_FILES} readable Field files, "
              f"exactly {EXPECTED_ONE_OMEGA_ONLY} and {EXPECTED_DECLINED} entries and a clear gap")
        return 1
    out.parent.mkdir(parents=True, exist_ok=True)
    body = {"version": 1, "entries": [{"sha256": s, "disposition": d} for s, d in sorted(entries.items())]}
    fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        json.dump(body, handle, indent=2)
    print(f"WRITTEN: list digest {digest(entries)}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
