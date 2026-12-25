"""Publishes the raw-value plots SpinLab drew (`_spinlab/raw_plots/`), sorted by Sample, method, temperature and angle.

A picture is addressed by its content, so a publish adds only the pictures that are new and touches no other. Each
Sample has its own small list, which the page loads only when that Sample is opened. Nothing is drawn or judged here.
"""
from __future__ import annotations

import hashlib
import re
import shutil
from pathlib import Path
from typing import Any

from .common import natural_key, read_json, write_json

RECORD_SCHEMA = "spinlab.raw-plots/v1"
WEB_SCHEMA = "spinlab.raw-plots-web/v1"
OUTPUT_NAME = "raw-plots"
# A Cloudflare Pages site holds at most 20000 files; the rest of the site needs only a few thousand.
FAIL_RAW_PLOT_COUNT = 15000
WARN_RAW_PLOT_COUNT = 12000
_UID = re.compile(r"^[A-Za-z0-9_-]+$")
_IMAGE = re.compile(r"^[A-Za-z0-9._-]+\.png$")
_SHA = re.compile(r"^[0-9a-f]{64}$")


def temperature_group(value: Any) -> float | None:
    """The set temperature a recorded one belongs to: 10.02 K is filed under 10 K, 2.5 K stays 2.5 K."""
    if not isinstance(value, (int, float)) or isinstance(value, bool):
        return None
    nearest = round(value)
    return float(nearest) if abs(value - nearest) <= 0.01 * abs(value) else round(float(value), 1)


def _plot_entry(record: dict[str, Any], plot: dict[str, Any]) -> dict[str, Any]:
    temperature = plot.get("temperatureK")
    entry = {
        "image": f"images/{plot['sha256'][:2]}/{plot['sha256']}.png",
        "method": record.get("method") or "unknown",
        "temperatureK": temperature_group(record.get("temperatureK") if temperature is None else temperature),
        "device": record.get("device"),
        "harmonic": plot.get("harmonic"),
        "signal": plot.get("signal"),
        "file": record.get("fileName"),
        "review": plot.get("review") or [],
    }
    if (plot.get("segments") or 1) > 1:
        entry["part"] = [plot.get("segment"), plot["segments"]]
    return entry


def _order(entry: dict[str, Any]) -> tuple:
    temperature = entry["temperatureK"]
    return (
        entry["method"].lower(), temperature is None, temperature or 0.0, natural_key(entry["device"] or "~"),
        entry["file"] or "", entry.get("part") or [0, 0], entry["harmonic"] or 0, natural_key(entry["signal"] or ""),
    )


def collect_raw_plots(library_root: Path, uid_to_key: dict[str, str]) -> tuple[dict[str, dict[str, Any]], dict[str, Path], list[dict[str, Any]]]:
    """(list of each published Sample by UID, picture sources by content hash, what could not be used)."""
    root = library_root / "_spinlab" / "raw_plots"
    samples: dict[str, dict[str, Any]] = {}
    pictures: dict[str, Path] = {}
    warnings: list[dict[str, Any]] = []

    def warn(code: str, message: str, path: Path) -> None:
        warnings.append({"code": code, "message": message, "asset_key": path.relative_to(root).as_posix()})

    for path in sorted((root / "index").glob("*/*.json")):
        try:
            record = read_json(path)
        except (OSError, ValueError):
            record = None
        uid = path.parent.name
        if not isinstance(record, dict) or record.get("schema") != RECORD_SCHEMA or record.get("sampleUID") != uid or not _UID.match(uid):
            warn("raw_plot_record_unreadable", "A raw-value plot record could not be read, so its plots are not published.", path)
            continue
        if uid not in uid_to_key:
            continue
        for plot in record.get("plots") or []:
            image, sha = str(plot.get("image")), str(plot.get("sha256"))
            source = root / "images" / uid / path.stem / image
            if not _IMAGE.match(image) or not _SHA.match(sha) or not source.is_file():
                warn("raw_plot_picture_missing", "A raw-value plot has no picture and is not published.", source)
                continue
            pictures.setdefault(sha, source)
            samples.setdefault(uid, {"schema": WEB_SCHEMA, "sampleUID": uid, "plots": []})["plots"].append(_plot_entry(record, plot))
    for sample in samples.values():
        sample["plots"].sort(key=_order)
    return samples, pictures, warnings


def raw_plot_limits(count: int) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """(warnings, errors) about the number of pictures."""
    if count > FAIL_RAW_PLOT_COUNT:
        return [], [{"code": "raw_plot_count_fail", "message": "The raw-value plots exceed what the site can hold.", "value": count, "limit": FAIL_RAW_PLOT_COUNT}]
    if count > WARN_RAW_PLOT_COUNT:
        return [{"code": "raw_plot_count_warn", "message": "The raw-value plots come close to what the site can hold.", "value": count, "limit": WARN_RAW_PLOT_COUNT}], []
    return [], []


def add_raw_plot_counts(library_export: dict[str, Any], samples: dict[str, dict[str, Any]], uid_to_key: dict[str, str]) -> None:
    """`rawPlotCount` on every published Sample that has raw-value plots; the page loads a list only where it says so."""
    counts = {uid_to_key[uid]: len(sample["plots"]) for uid, sample in samples.items()}
    for sample in library_export["samples"]:
        if sample.get("id") in counts:
            sample["rawPlotCount"] = counts[sample["id"]]


def write_raw_plots(output_dir: Path, samples: dict[str, dict[str, Any]], pictures: dict[str, Path]) -> int:
    """Writes the lists and the pictures that are not there yet, removes what no list names; returns the pictures added."""
    target = output_dir / OUTPUT_NAME
    if not samples:
        if target.exists():
            shutil.rmtree(target)
        return 0
    added = 0
    for sha, source in pictures.items():
        destination = target / "images" / sha[:2] / f"{sha}.png"
        if destination.is_file():
            continue
        data = source.read_bytes()
        if hashlib.sha256(data).hexdigest() != sha:
            raise RuntimeError(f"the picture {source.name} of a raw-value plot is not the one its record names")
        destination.parent.mkdir(parents=True, exist_ok=True)
        partial = destination.with_suffix(".partial")
        partial.write_bytes(data)
        partial.replace(destination)
        added += 1
    for uid, sample in samples.items():
        write_json(target / "samples" / f"{uid}.json", sample)
    for path in list((target / "images").rglob("*")):
        if path.is_file() and path.stem not in pictures:
            path.unlink()
    for path in (target / "samples").glob("*.json"):
        if path.stem not in samples:
            path.unlink()
    return added
