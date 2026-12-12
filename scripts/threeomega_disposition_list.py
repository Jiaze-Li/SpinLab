#!/usr/bin/env python3
"""Make the 3ω disposition list that the real V1 -> V2 migration needs (#439, #322; design #381 §4.4).

Reads a V1 Library (never writes it) and classifies every 3ω (`3w`) Zurich LVM field-sweep file
(first column `Field`) the way the measurement-semantics audit did, on the front column group:

  - noise floor: the file's 1st lock-in amplitude (median of |1st R|) sits below the instrument noise,
    seen as the widest gap in the low end of all files' amplitudes  -> "declined" (not standardized)
  - two channels agree: |1st R - 2nd R| / |1st R| < 0.2 % at every row  -> "oneOmegaOnly"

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
AGREE_TOLERANCE = 0.002
MIN_NOISE_GAP = 5.0
LOW_END_FRACTION = 0.3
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
            rows.append([r1, r2])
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


def classify(root: Path) -> dict:
    files = []
    for path in candidate_files(root):
        raw = path.read_bytes()
        lines = raw.decode("utf-8", errors="replace").splitlines()
        if not lines or first_column_name(lines[0]) != "Field":
            continue
        rows = data_rows(lines)
        if not rows:
            continue
        files.append({
            "sha256": hashlib.sha256(raw).hexdigest(),
            "amplitude": statistics.median(abs(r1) for r1, _ in rows),
            "agree": all(abs(r1) > 0 and abs(r1 - r2) / abs(r1) < AGREE_TOLERANCE for r1, r2 in rows),
        })
    amplitudes = sorted(f["amplitude"] for f in files)
    noise_count, gap = 0, 0.0
    low_end = max(2, int(len(amplitudes) * LOW_END_FRACTION))
    for i in range(1, min(low_end, len(amplitudes))):
        lower, upper = amplitudes[i - 1], amplitudes[i]
        ratio = math.inf if lower <= 0 < upper else (upper / lower if lower > 0 else 1.0)
        if ratio > gap:
            gap, noise_count = ratio, i
    threshold = amplitudes[noise_count] if files else 0.0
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
        "noiseGapRatio": gap,
        "noiseThresholdV": threshold,
        "declinedFiles": sum(1 for f in files if f["amplitude"] < threshold),
        "agreeFiles": sum(1 for f in files if f["amplitude"] >= threshold and f["agree"]),
        "entries": by_sha,
        "conflicts": conflicts,
    }


def digest(entries: dict[str, str]) -> str:
    """Same as ThreeOmegaDispositionList.digest: sorted `sha256=disposition` lines joined by newlines."""
    text = "\n".join(sorted(f"{sha}={disposition}" for sha, disposition in entries.items()))
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--library-root", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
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

    result = classify(root)
    entries = result["entries"]
    one = sum(1 for d in entries.values() if d == "oneOmegaOnly")
    declined = sum(1 for d in entries.values() if d == "declined")
    print(f"3w Field LVM files: {result['fieldFiles']} (audit: 820)")
    print(f"noise floor: {result['declinedFiles']} files below {result['noiseThresholdV']:.3g} V, gap x{result['noiseGapRatio']:.3g} (need >= {MIN_NOISE_GAP:g})")
    print(f"two channels agree: {result['agreeFiles']} files")
    print(f"list entries (unique content): oneOmegaOnly {one}, declined {declined}; conflicts {result['conflicts']}")
    ok = (one == EXPECTED_ONE_OMEGA_ONLY and declined == EXPECTED_DECLINED
          and result["noiseGapRatio"] >= MIN_NOISE_GAP and result["conflicts"] == 0)
    if not ok:
        print(f"NOT WRITTEN: the migration needs exactly {EXPECTED_ONE_OMEGA_ONLY} and {EXPECTED_DECLINED} with a clear gap")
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
