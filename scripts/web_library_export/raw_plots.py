"""Publishes the raw-value plots SpinLab drew (`_spinlab/raw_plots/`), sorted by Sample, method, temperature and angle.

A picture is addressed by its content, so a publish adds only the pictures that are new and touches no other. Each
Sample has its own small list, which the page loads only when that Sample is opened. The overview page gets the labels
of every recorded loop in one file and the curves of each Sample in another. Nothing is drawn, arranged, or judged here;
`measured_kind.py` says which test a plot is (#936).
"""
from __future__ import annotations

import hashlib
import json
import re
import shutil
from pathlib import Path
from typing import Any

from .common import natural_key, read_json, write_json
from .measured_kind import channel_geometry, measured_kind, rotation_plane

RECORD_SCHEMA = "spinlab.raw-plots/v1"
WEB_SCHEMA = "spinlab.raw-plots-web/v1"
CURVES_SCHEMA = "spinlab.raw-plot-curves/v1"
OVERVIEW_SCHEMA = "spinlab.raw-plot-overview/v1"
# The lock-in component that carries a harmonic (docs/architecture/workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md, section 1).
SIGNAL = {1: "x", 2: "y", 3: "x"}
OUTPUT_NAME = "raw-plots"
# A Cloudflare Pages site holds at most 20000 files; the rest of the site needs only a few thousand.
FAIL_RAW_PLOT_COUNT = 15000
WARN_RAW_PLOT_COUNT = 12000
_UID = re.compile(r"^[A-Za-z0-9_-]+$")
_IMAGE = re.compile(r"^[A-Za-z0-9._-]+\.png$")
_SHA = re.compile(r"^[0-9a-f]{64}$")
# Matches explicit filename temperature tokens like `_T_50.000 K_`, `_T_50.003K_`, or `_300K_` without matching kHz/kOhm.
_TEMP_TOKEN_T = re.compile(r"(?:^|[_\s-])T[_\s=]+(\d+(?:\.\d+)?)\s*K(?:$|[_\s.-])", re.IGNORECASE)
_TEMP_TOKEN_BARE = re.compile(r"(?:^|[_\s-])(\d+(?:\.\d+)?)\s*K(?:$|[_\s.-])", re.IGNORECASE)


def temperature_from_filename(file_name: str | None) -> float | None:
    """Extracts an explicit Kelvin temperature token from a measurement filename, or None."""
    if not file_name:
        return None
    for pattern in (_TEMP_TOKEN_T, _TEMP_TOKEN_BARE):
        match = pattern.search(file_name)
        if match:
            try:
                value = float(match.group(1))
            except ValueError:
                return None
            return value if value >= 0 else None
    return None


def _resolved_temperature(record: dict[str, Any], plot: dict[str, Any]) -> float | None:
    temperature = plot.get("temperatureK")
    if temperature is None:
        temperature = record.get("temperatureK")
    if temperature is None and plot.get("xQuantity") != "temperature":
        temperature = temperature_from_filename(record.get("fileName"))
    return temperature_group(temperature)


GROUPS_SCHEMA = "spinlab.raw-plots-groups/v1"


def _finite_number(value: Any) -> float | None:
    if not isinstance(value, (int, float)) or isinstance(value, bool):
        return None
    val = float(value)
    return val if val == val and abs(val) != float("inf") else None


def temperature_group(value: Any) -> float | None:
    """Exact finite temperature value (no rounding/grouping in Python; Swift owns condition grouping)."""
    return _finite_number(value)


def _load_sample_groups(root: Path, uid: str, expected_fingerprints: dict[str, str]) -> tuple[dict[str, Any] | None, str | None]:
    path = root / "groups" / f"{uid}.json"
    if not path.is_file():
        return None, "raw_plot_groups_missing"
    try:
        stored = read_json(path)
    except (OSError, ValueError):
        return None, "raw_plot_groups_stale"
    if not isinstance(stored, dict) or stored.get("schema") != GROUPS_SCHEMA or stored.get("sampleUID") != uid:
        return None, "raw_plot_groups_stale"
    if not isinstance(stored.get("groups"), list):
        return None, "raw_plot_groups_stale"
    stored_fps = stored.get("sourceFingerprints")
    if not isinstance(stored_fps, dict) or stored_fps != expected_fingerprints:
        return None, "raw_plot_groups_stale"
    return stored, None


def plot_id(record: dict[str, Any], plot: dict[str, Any]) -> str:
    return f"{record.get('sourceID')}/{plot.get('id')}"


def _is_signal(plot: dict[str, Any], test: str | None) -> bool:
    """Whether a plot shows the signal itself: the component of its harmonic, or the height of an AFM image. Without a label that decides, yes."""
    component = plot.get("component")
    if test == "AFM":
        return str(plot.get("signal") or "height").lower().startswith("height")
    return component is None or SIGNAL.get(plot.get("harmonic"), component) == component


def _beside(record: dict[str, Any], plot: dict[str, Any], test: str | None) -> bool:
    """Whether a plot only accompanies the signal that the same file has as well. The page folds these."""
    return not _is_signal(plot, test) and any(
        isinstance(other, dict) and _is_signal(other, test)
        for other in (record.get("plots") or [])
        if isinstance(other, dict) and other.get("harmonic") == plot.get("harmonic")
    )


def _curves_with_reason(root: Path, uid: str, source_id: str, digest: Any) -> tuple[dict[str, dict[str, Any]], str | None, set[str], bool]:
    """(drawn points by plot id, file-level warning code, malformed curve plot ids, whether an entry lacked a valid id)."""
    path = root / "curves" / uid / f"{source_id}.json"
    if not path.is_file():
        return {}, None, set(), False
    try:
        data = path.read_bytes()
        stored = json.loads(data)
    except (OSError, ValueError):
        return {}, "raw_plot_curve_unreadable", set(), False
    if digest is not None and hashlib.sha256(data).hexdigest() != digest:
        return {}, "raw_plot_curve_digest_mismatch", set(), False
    if not isinstance(stored, dict) or stored.get("schema") != CURVES_SCHEMA:
        return {}, "raw_plot_curve_unreadable", set(), False
    if stored.get("sampleUID") != uid or stored.get("sourceID") != source_id:
        return {}, "raw_plot_curve_identity_mismatch", set(), False
    raw_curves = stored.get("curves")
    if not isinstance(raw_curves, list):
        return {}, "raw_plot_curve_unreadable", set(), False
    curves_out: dict[str, dict[str, Any]] = {}
    seen_ids: set[str] = set()
    bad_ids: set[str] = set()
    has_unindexed_error = False
    for curve in raw_curves:
        if not isinstance(curve, dict) or not isinstance(curve.get("id"), str) or not curve["id"]:
            has_unindexed_error = True
            continue
        cid = curve["id"]
        if cid in seen_ids:
            curves_out.pop(cid, None)
            bad_ids.add(cid)
            continue
        seen_ids.add(cid)
        x, y = curve.get("x"), curve.get("y")
        if not isinstance(x, list) or not isinstance(y, list) or len(x) != len(y):
            bad_ids.add(cid)
            continue
        entry: dict[str, Any] = {"x": x, "y": y}
        mr = curve.get("mr")
        if mr is not None:
            if not isinstance(mr, list) or len(mr) != len(x):
                bad_ids.add(cid)
                continue
            entry["mr"] = mr
        curves_out[cid] = entry
    return curves_out, None, bad_ids, has_unindexed_error


def _test(record: dict[str, Any], plot: dict[str, Any]) -> dict[str, Any]:
    return {"test": measured_kind(record, plot)}


def _harmonic_int(value: Any) -> int | None:
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, str) and value.strip().isdigit():
        return int(value.strip())
    return None


def _loop_entry(record: dict[str, Any], plot: dict[str, Any]) -> dict[str, Any] | None:
    """A lock-in loop for the overview: the signal component of its harmonic, or any component while the harmonic is not known."""
    loop, component, harmonic = plot.get("loop"), plot.get("component"), _harmonic_int(plot.get("harmonic"))
    comp_norm = component.lower() if isinstance(component, str) else component
    if not isinstance(loop, dict) or comp_norm is None or SIGNAL.get(harmonic, comp_norm) != comp_norm:
        return None
    entry = {
        "id": plot_id(record, plot), "harmonic": harmonic, "component": comp_norm, "device": record.get("device"),
        "temperatureK": _resolved_temperature(record, plot),
        "currentMA": plot.get("currentMA"), "deltaR": loop.get("height"), "unit": loop.get("unit"), "ratio": loop.get("ratio"),
        "centre": loop.get("centre"), "measuredAt": record.get("measuredAt"), "file": record.get("fileName"),
        "review": [], "origins": dict(plot.get("origins") or {}),
    }
    freq = _finite_number(plot.get("frequencyHz"))
    if freq is not None and freq > 0:
        entry["frequencyHz"] = freq
    if isinstance(loop.get("hcT"), (int, float)) and not isinstance(loop.get("hcT"), bool):
        entry["hcT"] = loop["hcT"]
    if loop.get("absent"):
        entry["absent"] = loop["absent"]
    return entry


def _series_entry(record: dict[str, Any], plot: dict[str, Any], test_info: dict[str, Any]) -> dict[str, Any] | None:
    """Any non-map recorded curve for combined figures: lock-in signal components (1x, 2y, 3x) and bridge sweeps."""
    x_quantity = plot.get("xQuantity")
    if x_quantity in ("position", "reciprocal", None):
        return None
    component, harmonic = plot.get("component"), _harmonic_int(plot.get("harmonic"))
    comp_norm = component.lower() if isinstance(component, str) else component
    if comp_norm is not None and SIGNAL.get(harmonic, comp_norm) != comp_norm:
        return None
    signal_name = plot.get("signal")
    geometry = channel_geometry(str(record.get("fileName") or ""), str(signal_name or ""))
    entry: dict[str, Any] = {
        "id": plot_id(record, plot),
        "test": test_info.get("test"),
        "xQuantity": x_quantity,
        "signal": signal_name,
        "harmonic": harmonic,
        "component": comp_norm,
        "device": record.get("device"),
        "temperatureK": _resolved_temperature(record, plot),
        "currentMA": plot.get("currentMA"),
        "fieldT": plot.get("fieldT"),
        "geometry": geometry,
        "measuredAt": record.get("measuredAt"),
        "file": record.get("fileName"),
        "review": [],
        "origins": dict(plot.get("origins") or {}),
    }
    freq = _finite_number(plot.get("frequencyHz"))
    if freq is not None and freq > 0:
        entry["frequencyHz"] = freq
    if test_info.get("test") == "rotation":
        plane = rotation_plane(record.get("method"), record.get("fileName"))
        entry["plane"] = plane or "XY"
        if plane is None:
            entry["planeDefaulted"] = True
    loop = plot.get("loop")
    if isinstance(loop, dict):
        entry["deltaR"] = loop.get("height")
        entry["unit"] = loop.get("unit")
        entry["ratio"] = loop.get("ratio")
        entry["centre"] = loop.get("centre")
        if isinstance(loop.get("hcT"), (int, float)) and not isinstance(loop.get("hcT"), bool):
            entry["hcT"] = loop["hcT"]
        if loop.get("absent"):
            entry["absent"] = loop["absent"]
    mr_r0 = plot.get("mrR0")
    if isinstance(mr_r0, (int, float)) and not isinstance(mr_r0, bool):
        entry["mrR0"] = mr_r0
    iv_fit = plot.get("ivFit")
    if (
        isinstance(iv_fit, dict)
        and isinstance(iv_fit.get("slope"), (int, float)) and not isinstance(iv_fit.get("slope"), bool)
        and isinstance(iv_fit.get("intercept"), (int, float)) and not isinstance(iv_fit.get("intercept"), bool)
    ):
        entry["ivFit"] = {"slope": iv_fit["slope"], "intercept": iv_fit["intercept"]}
    return entry


def collect_overview(library_root: Path, samples: list[dict[str, Any]], uid_to_key: dict[str, str], disk_samples: dict[str, dict[str, Any]]) -> tuple[list[dict[str, Any]], dict[str, dict[str, Any]], list[dict[str, Any]]]:
    """(each published Sample that has plots or a star, with its tests, loops and series, the curves of each Sample by UID, what could not be used)."""
    root = library_root / "_spinlab" / "raw_plots"
    overview: list[dict[str, Any]] = []
    curves: dict[str, dict[str, Any]] = {}
    warnings: list[dict[str, Any]] = []
    unverified = 0
    facts = {sample.get("id"): sample for sample in samples if isinstance(sample, dict)}
    for uid, key in uid_to_key.items():
        if not _UID.match(uid):
            continue
        sample = facts[key]
        if sample.get("deletedAt") is not None:
            continue
        loops: list[dict[str, Any]] = []
        series: list[dict[str, Any]] = []
        files: dict[str, set[str]] = {}
        plot_ids: list[str] = []
        source_fingerprints: dict[str, str] = {}
        newest = ""
        for path in sorted((root / "index" / uid).glob("*.json")):
            try:
                record = read_json(path)
            except (OSError, ValueError):
                continue  # reported with its pictures
            if not isinstance(record, dict) or record.get("schema") != RECORD_SCHEMA or record.get("sampleUID") != uid or record.get("sourceID") != path.stem:
                continue
            if isinstance(record.get("fingerprint"), str):
                source_fingerprints[path.stem] = record["fingerprint"]
            raw_plots_list = record.get("plots")
            if raw_plots_list is not None and not isinstance(raw_plots_list, list):
                warnings.append({
                    "code": "raw_plot_record_unreadable",
                    "message": "A raw-value plot record could not be read, so its plots are not published.",
                    "asset_key": f"index/{uid}/{path.name}",
                })
                continue
            points, curve_error, bad_curve_ids, has_unindexed_error = _curves_with_reason(root, uid, path.stem, record.get("curvesSHA256"))
            if points and record.get("curvesSHA256") is None:
                unverified += 1
            warned_ids: set[str] = set()
            for plot in raw_plots_list or []:
                if not isinstance(plot, dict):
                    warnings.append({
                        "code": "raw_plot_record_unreadable",
                        "message": "A raw-value plot record could not be read, so its plots are not published.",
                        "asset_key": f"index/{uid}/{path.name}",
                    })
                    continue
                test_info = _test(record, plot)
                files.setdefault(test_info["test"] or "unknown", set()).add(path.stem)
                plot_ids.append(plot_id(record, plot))
                newest = max(newest, record.get("measuredAt") or "")
                loop_entry = _loop_entry(record, plot)
                series_entry = _series_entry(record, plot, test_info)
                pid = plot.get("id")
                if (loop_entry or series_entry) and pid not in points:
                    if pid not in warned_ids:
                        warned_ids.add(pid)
                        if curve_error:
                            code = curve_error
                        elif pid in bad_curve_ids or has_unindexed_error:
                            code = "raw_plot_curve_unreadable"
                        else:
                            code = "raw_plot_curve_missing"
                        if code == "raw_plot_curve_identity_mismatch":
                            message = "A recorded loop curve file belongs to another Sample or Source and was rejected."
                        elif code == "raw_plot_curve_digest_mismatch":
                            message = "A recorded loop curve file was changed after it was drawn; run raw-plots draw to rebuild it."
                        elif code == "raw_plot_curve_unreadable":
                            message = "A recorded loop curve file could not be read or has an unexpected schema."
                        else:
                            message = "A recorded loop has no curve and is not on the overview page."
                        warnings.append({"code": code, "message": message, "asset_key": f"index/{uid}/{path.name}"})
                    continue
                if loop_entry:
                    loops.append(loop_entry | test_info)
                    curves.setdefault(uid, {"schema": CURVES_SCHEMA, "sampleUID": uid, "curves": {}})["curves"][loop_entry["id"]] = points[pid]
                if series_entry:
                    series.append(series_entry)
                    curves.setdefault(uid, {"schema": CURVES_SCHEMA, "sampleUID": uid, "curves": {}})["curves"][series_entry["id"]] = points[pid]
        condition_groups: list[dict[str, Any]] | None = None
        if loops:
            group_doc, group_error = _load_sample_groups(root, uid, source_fingerprints)
            if group_doc is not None:
                condition_groups = []
                by_plot: dict[str, dict[str, Any]] = {}
                for grp in group_doc["groups"]:
                    if not isinstance(grp, dict) or not isinstance(grp.get("groupID"), str):
                        continue
                    condition_groups.append({
                        "groupID": grp["groupID"],
                        "excitationGroupID": grp.get("excitationGroupID"),
                        "temperatureK": grp.get("temperatureK"),
                        "currentMA": grp.get("currentMA"),
                        "frequencyHz": grp.get("frequencyHz"),
                        "harmonics": grp.get("harmonics") or {},
                    })
                    for g_pid in grp.get("plotIDs") or []:
                        if isinstance(g_pid, str):
                            by_plot[g_pid] = grp
                for item in loops + series:
                    grp = by_plot.get(item.get("id", ""))
                    if grp is not None:
                        item["conditionGroupID"] = grp["groupID"]
                        if grp.get("excitationGroupID") is not None:
                            item["excitationGroupID"] = grp["excitationGroupID"]
                        if grp.get("temperatureK") is not None:
                            item["groupTemperatureK"] = grp["temperatureK"]
                        if grp.get("currentMA") is not None:
                            item["groupCurrentMA"] = grp["currentMA"]
                        if grp.get("frequencyHz") is not None:
                            item["groupFrequencyHz"] = grp["frequencyHz"]
            elif group_error:
                msg = (
                    "Swift condition groups are missing; run raw-plots draw to rebuild them."
                    if group_error == "raw_plot_groups_missing"
                    else "Swift condition groups are stale or unreadable; run raw-plots draw to rebuild them."
                )
                warnings.append({"code": group_error, "message": msg, "asset_key": f"groups/{uid}.json"})
        disk_entry = disk_samples.get(uid, {})
        starred = bool(disk_entry.get("starred"))
        paused = bool(disk_entry.get("paused"))
        need_angles = bool(disk_entry.get("needAngles"))
        if files or starred or paused or need_angles:
            sample_obj: dict[str, Any] = {
                "uid": uid, "id": key, "name": sample.get("displayName") or key, "batch": sample.get("batchId"), "loops": loops, "series": series,
                # How many files each test has, when the last one was measured, and a mark that changes when a measurement is added.
                "tests": {name: len(names) for name, names in sorted(files.items())}, "newest": newest,
                "stamp": hashlib.sha256("\n".join(sorted(plot_ids)).encode()).hexdigest()[:12],
            }
            if condition_groups is not None:
                sample_obj["conditionGroups"] = condition_groups
            overview.append(sample_obj)
            if starred:
                overview[-1]["starred"] = True
            if paused:
                overview[-1]["paused"] = True
            if need_angles:
                overview[-1]["needAngles"] = True
    if unverified:
        warnings.append({
            "code": "raw_plot_curves_unverified",
            "message": "Curve files drawn before their digest was recorded cannot be verified; run raw-plots draw to rebuild them.",
            "value": unverified,
        })
    return overview, curves, warnings


def _write_compact(path: Path, payload: Any) -> None:
    """Without line breaks: a curve is hundreds of numbers, and a phone loads it."""
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")


def write_overview(output_dir: Path, overview: list[dict[str, Any]], curves: dict[str, dict[str, Any]], library_id: str | None) -> None:
    target = output_dir / OUTPUT_NAME
    if not overview:
        (target / "overview.json").unlink(missing_ok=True)
        shutil.rmtree(target / "curves", ignore_errors=True)
        return
    _write_compact(target / "overview.json", {"schema": OVERVIEW_SCHEMA, "libraryId": library_id, "samples": overview})
    for uid, sample in curves.items():
        _write_compact(target / "curves" / f"{uid}.json", sample)
    for path in (target / "curves").glob("*.json"):
        if path.stem not in curves:
            path.unlink()


def _plot_entry(record: dict[str, Any], plot: dict[str, Any]) -> dict[str, Any]:
    entry = {
        "id": plot_id(record, plot),
        "image": f"images/{plot['sha256'][:2]}/{plot['sha256']}.png",
        "method": record.get("method") or "unknown",
        "temperatureK": _resolved_temperature(record, plot),
        "device": record.get("device"),
        "harmonic": plot.get("harmonic"),
        "signal": plot.get("signal"),
        "file": record.get("fileName"),
        "review": [],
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
        if not isinstance(record, dict) or record.get("schema") != RECORD_SCHEMA or record.get("sampleUID") != uid or record.get("sourceID") != path.stem or not _UID.match(uid):
            warn("raw_plot_record_unreadable", "A raw-value plot record could not be read, so its plots are not published.", path)
            continue
        if uid not in uid_to_key:
            continue
        raw_plots_list = record.get("plots")
        if raw_plots_list is not None and not isinstance(raw_plots_list, list):
            warn("raw_plot_record_unreadable", "A raw-value plot record could not be read, so its plots are not published.", path)
            continue
        for plot in raw_plots_list or []:
            if not isinstance(plot, dict):
                warn("raw_plot_record_unreadable", "A raw-value plot record could not be read, so its plots are not published.", path)
                continue
            image, sha = str(plot.get("image")), str(plot.get("sha256"))
            source = root / "images" / uid / path.stem / image
            if not _IMAGE.match(image) or not _SHA.match(sha) or not source.is_file():
                warn("raw_plot_picture_missing", "A raw-value plot has no picture and is not published.", source)
                continue
            pictures.setdefault(sha, source)
            samples.setdefault(uid, {"schema": WEB_SCHEMA, "sampleUID": uid, "plots": []})["plots"].append(_plot_entry(record, plot) | _test(record, plot))
            if _beside(record, plot, samples[uid]["plots"][-1]["test"]):
                samples[uid]["plots"][-1]["beside"] = True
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
    """Writes the lists and the pictures that are not there yet or no longer hold their bytes, removes what no list names; returns the pictures added."""
    target = output_dir / OUTPUT_NAME
    if not samples:
        if target.exists():
            shutil.rmtree(target)
        return 0
    added = 0
    for sha, source in pictures.items():
        destination = target / "images" / sha[:2] / f"{sha}.png"
        if destination.is_file() and hashlib.sha256(destination.read_bytes()).hexdigest() == sha:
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
