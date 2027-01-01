from __future__ import annotations

import hashlib
import json
import sqlite3
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable
from urllib.parse import quote

from .common import natural_key, safe_slug, short_hash

IMAGE_EXTENSIONS = {".png", ".jpg", ".jpeg", ".webp", ".gif", ".svg"}

WARN_CHART_BYTES = 200 * 1024 * 1024
FAIL_CHART_BYTES = 500 * 1024 * 1024
WARN_IMAGE_BYTES = 5 * 1024 * 1024
FAIL_IMAGE_BYTES = 20 * 1024 * 1024
WARN_IMAGE_COUNT = 2000
FAIL_IMAGE_COUNT = 5000


@dataclass(frozen=True)
class AssetRecord:
    asset_key: str
    url: str
    sample_key: str | None
    source_file: str
    size_bytes: int
    source_relpath: str
    source_path: Path
    destination_path: Path


@dataclass(frozen=True)
class ActiveChartSource:
    sample_key: str | None
    source_file: str
    source_relpath: str
    source_path: Path


def sample_keys_by_uid(index: dict[str, Any], disk_samples_by_id: dict[str, dict[str, Any]] | None) -> dict[str, str]:
    """Maps each published sample's `sampleUID` to the `id` the web page keys charts by."""
    mapping: dict[str, str] = {}
    for sample in index.get("samples", []):
        if not isinstance(sample, dict) or not isinstance(sample.get("id"), str):
            continue
        uid = sample.get("sampleUID")
        if not isinstance(uid, str) and disk_samples_by_id is not None:
            uid = (disk_samples_by_id.get(sample["id"]) or {}).get("sampleUID")
        if isinstance(uid, str) and uid:
            mapping[uid] = sample["id"]
    return mapping


# A Plot's Samples are derived, never stored (spec 03 K5): Plot -> input Datasets (through derived
# Datasets) -> each Dataset's Source -> that Source's active Sample ownership.
_V2_PLOT_SAMPLES_SQL = """
WITH RECURSIVE inputs(dataset_id) AS (
    SELECT upstream_asset_id FROM asset_dependencies
    WHERE consumer_asset_id = ? AND dependency_kind IN ('live_input', 'snapshot_input')
    UNION
    SELECT d.upstream_asset_id FROM asset_dependencies d JOIN inputs ON d.consumer_asset_id = inputs.dataset_id
    WHERE d.dependency_kind IN ('live_input', 'snapshot_input')
)
SELECT DISTINCT l.sample_uid FROM inputs
JOIN asset_dependencies s ON s.consumer_asset_id = inputs.dataset_id AND s.dependency_kind = 'dataset_source'
JOIN sample_asset_links l ON l.asset_id = s.upstream_asset_id AND l.ownership_status = 'active'
ORDER BY l.sample_uid
"""


def _plot_label(plot_dir: Path, plot_id: str) -> str:
    try:
        manifest = json.loads((plot_dir / "manifest.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        manifest = None
    if isinstance(manifest, dict):
        for key in ("resolvedTitle", "title", "workflowLabel"):
            value = manifest.get(key)
            if isinstance(value, str) and value.strip():
                return value.strip()
    return plot_id


def collect_active_chart_sources(
    library_root: Path, uid_to_key: dict[str, str]
) -> tuple[list[ActiveChartSource], list[dict[str, Any]]]:
    """Ready Plots in a V2 Library, one source per Sample the Plot's inputs belong to."""
    sources: list[ActiveChartSource] = []
    warnings: list[dict[str, Any]] = []
    db_path = library_root / "_spinlab" / "library.sqlite"
    if not db_path.exists():
        warnings.append({"code": "v2_asset_database_missing", "message": "V2 Library has no asset database; no Plots exported."})
        return sources, warnings
    try:
        connection = sqlite3.connect(f"{db_path.resolve().as_uri()}?mode=ro", uri=True)
    except sqlite3.Error as error:
        warnings.append({"code": "v2_asset_database_unreadable", "message": f"Cannot open the asset database: {error}"})
        return sources, warnings
    try:
        plots = connection.execute(
            "SELECT asset_id, storage_rel_path, files_json FROM assets "
            "WHERE kind = 'plot' AND status = 'ready' ORDER BY created_at, asset_id"
        ).fetchall()
        for plot_id, rel_dir, files_json in plots:
            try:
                digests = {entry.get("name"): entry.get("sha256") for entry in json.loads(files_json or "[]") if isinstance(entry, dict)}
            except ValueError:
                digests = {}
            images = sorted(
                (name for name in digests if isinstance(name, str) and Path(name).suffix.lower() in IMAGE_EXTENSIONS),
                key=lambda name: (Path(name).suffix.lower() != ".png", name),
            )
            sample_keys = [
                uid_to_key[uid]
                for (uid,) in connection.execute(_V2_PLOT_SAMPLES_SQL, (plot_id,)).fetchall()
                if uid in uid_to_key
            ]
            if not sample_keys:
                continue  # every owning Sample is gone from the published index (e.g. in the Trash)
            if not images:
                warnings.append(
                    {"code": "plot_without_image", "message": "Ready Plot has no image file.", "plot_id": plot_id}
                )
                continue
            source_relpath = f"{rel_dir}/{images[0]}"
            source_path = library_root / source_relpath
            if not source_path.exists():
                warnings.append(
                    {
                        "code": "missing_active_chart_png",
                        "message": "Ready Plot points to a missing image.",
                        "plot_id": plot_id,
                        "chart_image_path": source_relpath,
                    }
                )
                continue
            if hashlib.sha256(source_path.read_bytes()).hexdigest() != digests[images[0]]:
                warnings.append(
                    {
                        "code": "damaged_active_chart_image",
                        "message": "The image of a ready Plot is not the one that was registered; it is not exported.",
                        "plot_id": plot_id,
                        "chart_image_path": source_relpath,
                    }
                )
                continue
            label = _plot_label(source_path.parent, plot_id)
            for sample_key in sample_keys:
                sources.append(
                    ActiveChartSource(
                        sample_key=sample_key,
                        source_file=f"{label}{source_path.suffix.lower()}",
                        source_relpath=source_relpath,
                        source_path=source_path,
                    )
                )
    except sqlite3.Error as error:
        warnings.append({"code": "v2_asset_database_unreadable", "message": f"Cannot read Plots: {error}"})
    finally:
        connection.close()
    return sources, warnings


def build_asset_records(output_dir: Path, sources: Iterable[ActiveChartSource]) -> list[AssetRecord]:
    records: list[AssetRecord] = []
    assets_dir = output_dir / "assets"
    for source in sources:
        rel_text = source.source_relpath
        digest = short_hash(rel_text)
        ext = source.source_path.suffix.lower()
        file_name = f"{safe_slug(source.sample_key or 'orphan')}--{digest}{ext}"
        destination_path = assets_dir / file_name
        asset_key = f"{source.sample_key or 'orphan'}::{source.source_file}::{digest}"
        url = f"assets/{quote(file_name)}"
        records.append(
            AssetRecord(
                asset_key=asset_key,
                url=url,
                sample_key=source.sample_key,
                source_file=source.source_file,
                size_bytes=source.source_path.stat().st_size,
                source_relpath=rel_text,
                source_path=source.source_path,
                destination_path=destination_path,
            )
        )
    records.sort(key=lambda record: natural_key(Path(record.source_relpath).stem))
    return records


def summarize_thresholds() -> dict[str, int]:
    return {
        "chartBytesWarn": WARN_CHART_BYTES,
        "chartBytesFail": FAIL_CHART_BYTES,
        "imageBytesWarn": WARN_IMAGE_BYTES,
        "imageBytesFail": FAIL_IMAGE_BYTES,
        "imageCountWarn": WARN_IMAGE_COUNT,
        "imageCountFail": FAIL_IMAGE_COUNT,
    }


def build_warnings_and_errors(asset_records: list[AssetRecord]) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    warnings: list[dict[str, Any]] = []
    errors: list[dict[str, Any]] = []
    total_bytes = sum(record.size_bytes for record in asset_records)
    count = len(asset_records)
    largest = max(asset_records, key=lambda record: record.size_bytes, default=None)

    if total_bytes > WARN_CHART_BYTES:
        warnings.append(
            {
                "code": "chart_bytes_warn",
                "message": "Total chart assets exceed the warning threshold.",
                "value": total_bytes,
                "limit": WARN_CHART_BYTES,
            }
        )
    if total_bytes > FAIL_CHART_BYTES:
        errors.append(
            {
                "code": "chart_bytes_fail",
                "message": "Total chart assets exceed the hard limit.",
                "value": total_bytes,
                "limit": FAIL_CHART_BYTES,
            }
        )

    if largest and largest.size_bytes > WARN_IMAGE_BYTES:
        warnings.append(
            {
                "code": "image_bytes_warn",
                "message": "At least one image exceeds the warning threshold.",
                "asset_key": largest.asset_key,
                "value": largest.size_bytes,
                "limit": WARN_IMAGE_BYTES,
            }
        )
    if largest and largest.size_bytes > FAIL_IMAGE_BYTES:
        errors.append(
            {
                "code": "image_bytes_fail",
                "message": "At least one image exceeds the hard limit.",
                "asset_key": largest.asset_key,
                "value": largest.size_bytes,
                "limit": FAIL_IMAGE_BYTES,
            }
        )

    if count > WARN_IMAGE_COUNT:
        warnings.append(
            {
                "code": "image_count_warn",
                "message": "Image count exceeds the warning threshold.",
                "value": count,
                "limit": WARN_IMAGE_COUNT,
            }
        )
    if count > FAIL_IMAGE_COUNT:
        errors.append(
            {
                "code": "image_count_fail",
                "message": "Image count exceeds the hard limit.",
                "value": count,
                "limit": FAIL_IMAGE_COUNT,
            }
        )

    return warnings, errors
