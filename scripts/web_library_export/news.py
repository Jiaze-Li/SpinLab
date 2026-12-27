"""Exports the short-message News feed (`data/news.json`, `spinlab.news/v1`) from live raw plots and optional analysis notes (#936).

New-data items are grouped by `(sampleUID, YYYY-MM-DD)` with stable IDs so re-exporting never marks existing items unread.
Trashed samples, unknown samples, unconverted (empty-plot) records, unknown test types, and undated records are excluded.
"""
from __future__ import annotations

import math
import re
from pathlib import Path
from typing import Any

from .common import read_json, write_json
from .measured_kind import measured_kind
from .raw_plots import RECORD_SCHEMA, _UID, _beside, _harmonic_int

NEWS_SCHEMA = "spinlab.news/v1"
NOTES_SCHEMA = "spinlab.news-notes/v1"
NOTES_FILENAME = "news_notes.json"
_DAY_RE = re.compile(r"^(\d{4}-\d{2}-\d{2})")
_ANGLE_RE = re.compile(r"^(-?\d+(?:\.\d+)?)deg$")
_SAFE_SHA_RE = re.compile(r"^[0-9a-f]{64}$")
_SAFE_NOTE_ID_RE = re.compile(r"^[A-Za-z0-9_.-]+$")
_TEST_ORDER = ["AHE", "RT", "MR", "rotation", "IV", "AFM", "RSM"]
_TEST_LABEL = {"AHE": "AHE", "RT": "R–T", "MR": "MR", "rotation": "Rotation", "IV": "I–V", "AFM": "AFM", "RSM": "RSM"}
_HARMONIC_RANK = {3: 0, 1: 1, 2: 2, None: 3}


def _join_english(parts: list[str]) -> str:
    if not parts:
        return ""
    if len(parts) == 1:
        return parts[0]
    if len(parts) == 2:
        return f"{parts[0]} and {parts[1]}"
    return f"{', '.join(parts[:-1])}, and {parts[-1]}"


def _format_num(value: float) -> str:
    return str(int(value)) if float(value).is_integer() else f"{value:g}"


def is_safe_news_thumbnail_src(raw: Any) -> bool:
    """Single shared contract for `data/news.json` thumbnail paths (used by both exporter and validator)."""
    if not isinstance(raw, str):
        return False
    src = raw.strip()
    if (
        not src
        or src != raw
        or "\\" in src
        or "/Users/" in src
        or ":" in src
        or "?" in src
        or "#" in src
        or src.startswith("/")
        or src.endswith("/")
    ):
        return False
    parts = src.split("/")
    if any(seg in ("", "..") for seg in parts) or "." in parts[1:]:
        return False
    if src.startswith("./raw-plots/"):
        if len(parts) != 5 or parts[1] != "raw-plots" or parts[2] != "images":
            return False
        prefix, filename = parts[3], parts[4]
        stem = filename[:-4] if filename.endswith(".png") else ""
        return bool(_SAFE_SHA_RE.match(stem) and prefix == stem[:2])
    return src.startswith("./research/") and len(parts) >= 3


def _safe_thumbnail(raw: Any, raw_pictures: dict[str, Path]) -> dict[str, str] | None:
    if not isinstance(raw, dict):
        return None
    raw_src = raw.get("src")
    if not isinstance(raw_src, str):
        return None
    src = raw_src.strip()
    if not is_safe_news_thumbnail_src(src):
        return None
    if src.startswith("./raw-plots/images/"):
        stem = Path(src).stem
        if stem not in raw_pictures:
            return None
    alt = str(raw.get("alt") or "Plot thumbnail").strip()
    return {"src": src, "alt": alt or "Plot thumbnail"}


def _thumbnail_alt(test: str, harmonic: int | None) -> str:
    if test == "AHE" and harmonic:
        return f"{harmonic}ω harmonic loop"
    if test == "RT":
        return "R–T curve"
    if test == "MR":
        return "MR curve"
    if test == "rotation":
        return "Rotation curve"
    if test == "IV":
        return "I–V curve"
    return f"{_TEST_LABEL.get(test, test)} plot"


def _display_temperature(value: Any) -> float | None:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    temp = float(value)
    if not math.isfinite(temp) or temp <= 0:
        return None
    nearest = round(temp)
    return float(nearest) if abs(temp - nearest) <= 0.05 else round(temp, 1)


def _format_new_data_message(
    sample_name: str,
    *,
    angles: set[float],
    has_harmonics: bool,
    has_ahe: bool,
    temps: set[float],
    other_tests: set[str],
    paused: bool,
) -> str:
    clauses: list[str] = []
    if has_harmonics:
        angle_labels = [f"{_format_num(a)}°" for a in sorted(angles)]
        temp_labels = [f"{_format_num(t)} K" for t in sorted(temps)]
        ahe = "harmonic loops"
        if angle_labels:
            ahe = f"{_join_english(angle_labels)} harmonic loops"
        if temp_labels:
            ahe = f"{ahe} at {_join_english(temp_labels)}"
        clauses.append(ahe)
    elif has_ahe:
        temp_labels = [f"{_format_num(t)} K" for t in sorted(temps)]
        clauses.append(f"AHE data at {_join_english(temp_labels)}" if temp_labels else "AHE data")

    ordered_others = [_TEST_LABEL[t] for t in _TEST_ORDER if t != "AHE" and t in other_tests]
    if ordered_others:
        clauses.append(f"{_join_english(ordered_others)} data")

    message = f"{sample_name} added {_join_english(clauses)}"
    if paused:
        message += " (marked Paused, remains hidden in Library)"
    return message + "."


def _collect_new_data_items(
    library_root: Path,
    live_by_uid: dict[str, dict[str, Any]],
    uid_to_key: dict[str, str],
    disk_samples: dict[str, dict[str, Any]],
    raw_pictures: dict[str, Path],
) -> list[dict[str, Any]]:
    raw_index = library_root / "_spinlab" / "raw_plots" / "index"
    if not raw_index.is_dir():
        return []

    groups: dict[tuple[str, str], dict[str, Any]] = {}
    for uid in sorted(live_by_uid):
        if not _UID.match(uid) or uid not in uid_to_key:
            continue
        folder = raw_index / uid
        if not folder.is_dir():
            continue
        for path in sorted(folder.glob("*.json")):
            try:
                record = read_json(path)
            except (OSError, ValueError):
                continue
            if not isinstance(record, dict) or record.get("schema") != RECORD_SCHEMA or record.get("sampleUID") != uid or record.get("sourceID") != path.stem:
                continue
            measured_at = str(record.get("measuredAt") or "").strip()
            day_match = _DAY_RE.match(measured_at)
            if not day_match:
                continue
            plots = record.get("plots") or []
            if not isinstance(plots, list) or not plots:
                continue
            day = day_match.group(1)
            device = str(record.get("device") or "").strip()
            angle_match = _ANGLE_RE.match(device)
            angle_val = float(angle_match.group(1)) if angle_match else None

            valid_plots: list[tuple[dict[str, Any], str]] = []
            for plot in plots:
                if not isinstance(plot, dict):
                    continue
                test = measured_kind(record, plot)
                if test is None:
                    continue
                valid_plots.append((plot, test))
            if not valid_plots:
                continue

            key = (uid, day)
            group = groups.setdefault(
                key,
                {
                    "createdAt": measured_at,
                    "angles": set(),
                    "temps": set(),
                    "has_harmonics": False,
                    "has_ahe": False,
                    "other_tests": set(),
                    "thumb_candidate": None,
                },
            )
            if measured_at > group["createdAt"]:
                group["createdAt"] = measured_at

            for plot, test in valid_plots:
                harmonic = _harmonic_int(plot.get("harmonic"))
                if test == "AHE":
                    group["has_ahe"] = True
                    if harmonic is not None:
                        group["has_harmonics"] = True
                    if angle_val is not None:
                        group["angles"].add(angle_val)
                    temp_raw = plot.get("temperatureK")
                    temp = _display_temperature(record.get("temperatureK") if temp_raw is None else temp_raw)
                    if temp is not None:
                        group["temps"].add(temp)
                else:
                    group["other_tests"].add(test)

                sha = str(plot.get("sha256") or "")
                if _SAFE_SHA_RE.match(sha) and sha in raw_pictures:
                    is_beside = _beside(record, plot, test)
                    test_rank = _TEST_ORDER.index(test) if test in _TEST_ORDER else len(_TEST_ORDER)
                    harm_rank = _HARMONIC_RANK.get(harmonic, 3) if test == "AHE" else 0
                    rank = (1 if is_beside else 0, test_rank, harm_rank, str(plot.get("id") or ""))
                    prev = group["thumb_candidate"]
                    if prev is None or (measured_at > prev[0]) or (measured_at == prev[0] and rank < prev[1]):
                        group["thumb_candidate"] = (measured_at, rank, sha, _thumbnail_alt(test, harmonic))

    items: list[dict[str, Any]] = []
    for (uid, day), group in groups.items():
        sample = live_by_uid[uid]
        sample_key = uid_to_key[uid]
        sample_name = str(sample.get("displayName") or sample_key)
        paused = bool(disk_samples.get(uid, {}).get("paused"))
        message = _format_new_data_message(
            sample_name,
            angles=group["angles"],
            has_harmonics=group["has_harmonics"],
            has_ahe=group["has_ahe"],
            temps=group["temps"],
            other_tests=group["other_tests"],
            paused=paused,
        )
        sample_ref: dict[str, Any] = {"uid": uid, "id": sample_key, "name": sample_name}
        if paused:
            sample_ref["paused"] = True
        item: dict[str, Any] = {
            "id": f"newdata/{uid}/{day}",
            "category": "new-data",
            "createdAt": group["createdAt"],
            "message": message,
            "samples": [sample_ref],
        }
        cand = group["thumb_candidate"]
        if cand is not None:
            _, _, sha, alt = cand
            item["thumbnail"] = {"src": f"./raw-plots/images/{sha[:2]}/{sha}.png", "alt": alt}
        items.append(item)
    return items


def _collect_note_items(
    library_root: Path,
    live_by_uid: dict[str, dict[str, Any]],
    uid_to_key: dict[str, str],
    disk_samples: dict[str, dict[str, Any]],
    raw_pictures: dict[str, Path],
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    notes_path = library_root / "_spinlab" / NOTES_FILENAME
    if not notes_path.exists():
        return [], []
    warnings: list[dict[str, Any]] = []
    try:
        payload = read_json(notes_path)
    except (OSError, ValueError):
        return [], [{"code": "news_notes_unreadable", "message": "Optional _spinlab/news_notes.json could not be read."}]
    if not isinstance(payload, dict) or payload.get("schema") != NOTES_SCHEMA or not isinstance(payload.get("notes"), list):
        return [], [{"code": "news_notes_unreadable", "message": "Optional _spinlab/news_notes.json has an unexpected schema."}]

    items: list[dict[str, Any]] = []
    seen_ids: set[str] = set()
    for index, raw in enumerate(payload["notes"]):
        if not isinstance(raw, dict):
            warnings.append({"code": "news_note_invalid", "message": f"Skipped invalid news note at index {index}."})
            continue
        raw_id = str(raw.get("id") or "").strip().removeprefix("note/")
        created_at = str(raw.get("createdAt") or "").strip()
        message = str(raw.get("message") or "").strip()
        if not raw_id or not _SAFE_NOTE_ID_RE.match(raw_id) or not _DAY_RE.match(created_at) or not message:
            warnings.append({"code": "news_note_invalid", "message": f"Skipped incomplete news note at index {index}."})
            continue
        item_id = f"note/{raw_id}"
        if item_id in seen_ids:
            warnings.append({"code": "news_note_invalid", "message": f"Skipped duplicate news note '{item_id}'."})
            continue

        raw_uids = raw.get("sampleUIDs")
        if raw_uids is None and isinstance(raw.get("samples"), list):
            raw_uids = [s.get("uid") if isinstance(s, dict) else s for s in raw["samples"]]
        samples_out: list[dict[str, Any]] = []
        if isinstance(raw_uids, list) and raw_uids:
            for ref_uid in raw_uids:
                if not isinstance(ref_uid, str):
                    continue
                if ref_uid in live_by_uid and ref_uid in uid_to_key:
                    sample_key = uid_to_key[ref_uid]
                    sample_ref: dict[str, Any] = {
                        "uid": ref_uid,
                        "id": sample_key,
                        "name": str(live_by_uid[ref_uid].get("displayName") or sample_key),
                    }
                    if disk_samples.get(ref_uid, {}).get("paused"):
                        sample_ref["paused"] = True
                    samples_out.append(sample_ref)
            if not samples_out:
                continue

        seen_ids.add(item_id)
        item: dict[str, Any] = {
            "id": item_id,
            "category": "analysis-note",
            "createdAt": created_at,
            "message": message,
            "samples": samples_out,
        }
        author = str(raw.get("author") or "").strip()
        if author:
            item["author"] = author
        basis = str(raw.get("basis") or "").strip()
        if basis:
            item["basis"] = basis
        thumb = _safe_thumbnail(raw.get("thumbnail"), raw_pictures)
        if thumb is not None:
            item["thumbnail"] = thumb
        items.append(item)
    return items, warnings


def collect_news(
    library_root: Path,
    index_samples: list[dict[str, Any]],
    uid_to_key: dict[str, str],
    disk_samples: dict[str, dict[str, Any]],
    raw_pictures: dict[str, Path],
    exported_at: str,
) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    """Build the `spinlab.news/v1` payload from live raw-plot records and optional `_spinlab/news_notes.json`."""
    live_by_uid: dict[str, dict[str, Any]] = {}
    for sample in index_samples:
        if not isinstance(sample, dict) or sample.get("deletedAt") is not None:
            continue
        uid = sample.get("sampleUID")
        if isinstance(uid, str) and uid.strip() and uid.strip() in uid_to_key:
            live_by_uid[uid.strip()] = sample

    new_data = _collect_new_data_items(library_root, live_by_uid, uid_to_key, disk_samples, raw_pictures)
    notes, warnings = _collect_note_items(library_root, live_by_uid, uid_to_key, disk_samples, raw_pictures)
    items = new_data + notes
    items.sort(key=lambda it: it["id"])
    items.sort(key=lambda it: it["createdAt"], reverse=True)
    # Keep news.json deterministic across no-op re-exports so check_web_library_changes.py does not republish on timestamp churn.
    latest_ts = max((str(it["createdAt"]) for it in items if it.get("createdAt")), default="")
    generated_at = latest_ts or exported_at or "1970-01-01T00:00:00Z"
    return {"schema": NEWS_SCHEMA, "generatedAt": generated_at, "items": items}, warnings


def write_news(output_dir: Path, payload: dict[str, Any]) -> None:
    write_json(output_dir / "data" / "news.json", payload)
