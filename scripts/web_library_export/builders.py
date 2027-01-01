from __future__ import annotations

import hashlib
import json
import math
import sqlite3
from pathlib import Path
from typing import Any

from .chart_assets import AssetRecord, summarize_thresholds
from .common import gather_string_list, read_json, short_hash, unique_names


def default_new_sample_schema_path() -> Path:
    root = Path(__file__).resolve().parents[2]
    bundled = root / "config" / "new_sample_form_schema.json"
    if bundled.exists():
        return bundled
    return root / "Sources" / "SpinLabApp" / "config" / "new_sample_form_schema.json"


NEW_SAMPLE_SCHEMA_PATH = default_new_sample_schema_path()


def default_rules_book_dir() -> Path:
    settings = Path.home() / "Library" / "Application Support" / "SpinLab" / "rules_book.json"
    try:
        return Path(read_json(settings)["rulesBookPath"]).expanduser()
    except (OSError, KeyError, TypeError, ValueError) as error:
        raise RuntimeError(f"Cannot find the Rules Book location ({settings}): {error}") from error


def _normalize_substrate_token(token: Any) -> str:
    """Same normalisation as `FilenameRuleSet.normalizeForSubstrate` in the app."""
    text = str(token or "").upper()
    for ch in (" ", "_", "-", "(", ")", "（", "）"):
        text = text.replace(ch, "")
    return text


def default_substrate_treatment(treatments: list[dict[str, Any]], names: list[str]) -> str:
    """The treatment used when none is picked: the Rules Book's "original / untreated" entry.

    Mirrors `NativeSampleSubstrateChoices` in the app (an entry whose display name or any match value
    normalises to "O"; otherwise a treatment named "o"; otherwise "o"), so the phone page and the
    desktop window show the same default."""
    for entry in treatments:
        name = entry.get("displayName")
        if not isinstance(name, str) or name not in names:
            continue
        values = [name] + [m.get("value") for m in entry.get("matches", []) if isinstance(m, dict)]
        if any(_normalize_substrate_token(v) == "O" for v in values):
            return name
    return next((n for n in names if n.lower() == "o"), "o")


def batch_prefix_entries(rules_book_dir: Path) -> list[dict[str, Any]]:
    """The sample-identification entries that can name a batch prefix; malformed shapes are skipped, not fatal."""
    sample_id = read_json(rules_book_dir / "sample_identification.json").get("sampleId", {})
    matches = sample_id.get("matches", []) if isinstance(sample_id, dict) else []
    return [m for m in matches if isinstance(m, dict)]


def build_new_sample_form(
    rules_book_dir: Path,
    schema_path: Path | None = None,
    growth_projection: dict[str, Any] | None = None,
    library_id: str | None = None,
    exported_at: str | None = None,
    publish_version: str | None = None,
) -> dict[str, Any]:
    """Options for the phone New Sample page, read from the Rules Book (the only copy of these lists)."""
    registry = read_json(rules_book_dir / "library_import_rules.json").get("registry", {})
    substrate = read_json(rules_book_dir / "sample_identification.json").get("substrate", {})

    def display_names(key: str) -> list[str]:
        return unique_names(entry.get("displayName") for entry in substrate.get(key, []))

    schema = read_json(schema_path or NEW_SAMPLE_SCHEMA_PATH)
    form = {
        "version": 1,
        # Field names, units and required fields: SpinLab's one New Sample definition, shared with the desktop window.
        "required": schema["required"],
        "numberFields": schema["numberFields"],
        "rheedFields": schema["rheedFields"],
        # Batch prefixes: the Rules Book's sample-identification "starts with" entries, the only list of them.
        "batchPrefixes": unique_names(
            str(m.get("value", "")).strip().upper()
            for m in batch_prefix_entries(rules_book_dir)
            if m.get("type") == "starts-with"
        ),
        "labs": unique_names(registry.get("labOptions", [])),
        "growthMaterials": unique_names(registry.get("growthMaterialOptions", [])),
        "substrate": {
            "treatments": display_names("treatments"),
            "defaultTreatment": default_substrate_treatment(
                substrate.get("treatments", []), display_names("treatments")
            ),
            "materials": display_names("materials"),
            "orientations": display_names("orientations"),
        },
    }
    missing = [
        name
        for name, values in [
            ("lab options", form["labs"]),
            ("growth material options", form["growthMaterials"]),
            ("substrate materials", form["substrate"]["materials"]),
            ("substrate orientations", form["substrate"]["orientations"]),
        ]
        if not values
    ]
    if missing:
        raise RuntimeError(
            f"Rules Book at {rules_book_dir} has no {', '.join(missing)}. "
            "Open SpinLab once so it fills in the new options, then export again."
        )
    if growth_projection is not None:
        form["growthContract"] = 2
        form["growthForms"] = growth_projection["forms"]
    if library_id is not None:
        form["libraryId"] = library_id
    if exported_at is not None:
        form["exportedAt"] = exported_at
    if publish_version is not None:
        form["publishVersion"] = publish_version
    return form


def load_library_identity(library_root: Path) -> str | None:
    """Reads the stable Library UUID from `_spinlab/library_identity.json` if present."""
    path = library_root / "_spinlab" / "library_identity.json"
    if not path.exists():
        return None
    data = read_json(path)
    if not isinstance(data, dict) or data.get("schemaVersion") != 1:
        raise RuntimeError(f"Unsupported library_identity.json in {path}")
    lib_id = data.get("libraryId")
    if not isinstance(lib_id, str) or not lib_id.strip():
        raise RuntimeError(f"Missing libraryId in {path}")
    return lib_id.strip()


GROWTH_PROJECTION_NAME = "growth_projection.json"


def load_growth_projection(library_root: Path) -> dict[str, Any] | None:
    """The derived Growth projection SpinLab writes beside the index (V2 Libraries only).

    This module never interprets Growth: Tag IDs, English labels, units, per-sample layers and the published
    form definitions are copied exactly as SpinLab produced them, so there is no second alias/unit authority.
    """
    path = library_root / "index" / GROWTH_PROJECTION_NAME
    if not path.exists():
        return None
    projection = read_json(path)
    if not isinstance(projection, dict) or projection.get("schemaVersion") != 1:
        raise RuntimeError(f"Unsupported Growth projection in {path}")
    for key in ("tags", "forms", "batches", "growths"):
        if not isinstance(projection.get(key), list):
            raise RuntimeError(f"Growth projection {path} has no '{key}' list")
    return projection


RESULT_DEFINITIONS_NAME = "result_definitions.json"
LIBRARY_LAYOUT_VERSION = 2


def validate_library_layout(library_root: Path) -> None:
    """Refuse legacy, mixed or incomplete Libraries before changing the previous export."""
    old_layout = "Old Library layout. Open it with an older version of SpinLab."
    for name in ("batches", "samples"):
        path = library_root / name
        if path.is_symlink() or path.exists():
            raise RuntimeError(f"Unexpected '{name}/'. {old_layout}")

    marker_path = library_root / "_spinlab" / "layout_version.json"
    if marker_path.parent.is_symlink() or marker_path.is_symlink() or not marker_path.is_file():
        if not marker_path.exists() and not (library_root / "records").exists():
            raise RuntimeError(f"Missing layout_version.json. {old_layout}")
        raise RuntimeError("Expected a regular file at '_spinlab/layout_version.json'.")
    try:
        marker = read_json(marker_path)
    except (OSError, ValueError) as error:
        raise RuntimeError(f"Corrupt layout_version.json: {error}") from error
    version = marker.get("version") if isinstance(marker, dict) else None
    if type(version) is not int or version != LIBRARY_LAYOUT_VERSION:
        reason = old_layout if type(version) is int and version == 1 else "Unsupported Library layout."
        raise RuntimeError(f"Invalid layout_version.json. {reason}")
    for name in ("records", "records/batches", "records/samples"):
        path = library_root / name
        if path.is_symlink() or not path.is_dir():
            raise RuntimeError(f"Expected a directory at '{name}'.")


def load_result_catalog(library_root: Path) -> dict[str, Any]:
    """Reads `_spinlab/result_definitions.json`. Absent = empty catalog; unreadable/invalid = fail-closed."""
    path = library_root / "_spinlab" / RESULT_DEFINITIONS_NAME
    if not path.exists():
        return {"version": 1, "definitions": []}
    try:
        data = read_json(path)
    except (OSError, ValueError) as error:
        raise RuntimeError(f"Result Definitions file is unreadable ({path}): {error}") from error
    if not isinstance(data, dict):
        raise RuntimeError(f"Result Definitions file must be a JSON object ({path})")
    version = data.get("version", 1)
    if not isinstance(version, int) or isinstance(version, bool) or version < 1:
        raise RuntimeError(f"Result Definitions file has invalid version ({path})")
    raw_defs = data.get("definitions")
    if not isinstance(raw_defs, list):
        raise RuntimeError(f"Result Definitions file has no 'definitions' list ({path})")
    seen: set[str] = set()
    definitions: list[dict[str, str]] = []
    for entry in raw_defs:
        if not isinstance(entry, dict):
            raise RuntimeError(f"Result Definition entry must be an object ({path})")
        def_id = entry.get("definitionID")
        name = entry.get("name")
        unit = entry.get("unit")
        qualifier = entry.get("qualifier")
        if (
            not isinstance(def_id, str)
            or not def_id.strip()
            or not isinstance(name, str)
            or not name.strip()
            or not isinstance(unit, str)
            or not isinstance(qualifier, str)
        ):
            raise RuntimeError(f"Invalid Result Definition entry in {path}")
        if def_id in seen:
            raise RuntimeError(f"Duplicate definitionID '{def_id}' in {path}")
        seen.add(def_id)
        definitions.append(
            {
                "definitionID": def_id,
                "name": name,
                "unit": unit,
                "qualifier": qualifier,
            }
        )
    return {"version": version, "definitions": definitions}


def _resolve_disk_notes(sample: dict[str, Any], sample_path: Path) -> dict[str, str]:
    """Resolves formal `notes` (or legacy `metadata["note"]` when `notes` is absent) and its SHA-256 hash."""
    raw_notes = sample.get("notes")
    if raw_notes is not None:
        if not isinstance(raw_notes, str):
            raise RuntimeError(f"Sample 'notes' must be a string ({sample_path})")
        resolved = raw_notes.replace("\r\n", "\n")
    else:
        meta = sample.get("metadata")
        raw_meta_note = meta.get("note") if isinstance(meta, dict) else None
        if raw_meta_note is not None and not isinstance(raw_meta_note, str):
            raw_meta_note = str(raw_meta_note)
        resolved = raw_meta_note.strip().replace("\r\n", "\n") if isinstance(raw_meta_note, str) else ""
    digest = hashlib.sha256(resolved.encode("utf-8")).hexdigest()
    return {
        "notes": resolved,
        "notesHash": f"sha256:{digest}",
    }


def _load_live_dataset_revisions(library_root: Path) -> dict[str, tuple[int, str]] | None:
    """Reads live Dataset revisions from `_spinlab/assets.sqlite` in read-only mode; None when absent."""
    db_path = library_root / "_spinlab" / "assets.sqlite"
    if not db_path.is_file():
        return None
    conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        rows = conn.execute("SELECT asset_id, current_revision, status FROM assets WHERE kind = 'dataset';").fetchall()
        return {str(asset_id): (int(rev), str(status)) for asset_id, rev, status in rows}
    finally:
        conn.close()


def load_disk_sample_results(library_root: Path) -> dict[str, dict[str, Any]]:
    """Reads authoritative `sampleUID` and `results` directly from disk `sample.json` files."""
    sample_files = sorted((library_root / "records" / "samples").glob("*/sample.json"))
    live_revisions = _load_live_dataset_revisions(library_root)
    by_key: dict[str, dict[str, Any]] = {}
    for sample_path in sample_files:
        try:
            sample = read_json(sample_path)
        except (OSError, ValueError) as error:
            raise RuntimeError(f"Sample record is unreadable ({sample_path}): {error}") from error
        if not isinstance(sample, dict):
            raise RuntimeError(f"Sample record is not a JSON object ({sample_path})")
        if sample.get("deletedAt") is not None:
            continue

        raw_uid = sample.get("sampleUID")
        sample_uid = raw_uid.strip() if isinstance(raw_uid, str) and raw_uid.strip() else None
        raw_id = sample.get("id")
        sample_id = raw_id.strip() if isinstance(raw_id, str) and raw_id.strip() else None

        raw_results = sample.get("results")
        normalized_results: dict[str, dict[str, Any]] = {}
        if raw_results is not None:
            if not isinstance(raw_results, dict):
                raise RuntimeError(f"Sample 'results' must be a JSON object ({sample_path})")
            for def_id, slot in raw_results.items():
                if not isinstance(def_id, str) or not isinstance(slot, dict):
                    raise RuntimeError(f"Invalid result slot '{def_id}' in {sample_path}")
                val = slot.get("value")
                if isinstance(val, bool) or not isinstance(val, (int, float)) or not math.isfinite(float(val)):
                    raise RuntimeError(f"Invalid numeric result value for '{def_id}' in {sample_path}")
                entry: dict[str, Any] = {"value": float(val)}
                if slot.get("updatedAt") is not None:
                    entry["updatedAt"] = slot.get("updatedAt")
                method = slot.get("method")
                if isinstance(method, dict) and method:
                    sanitized_method: dict[str, Any] = {}
                    if method.get("handEntered") is True:
                        sanitized_method["handEntered"] = True
                    for key in ("extraction", "signal"):
                        if isinstance(method.get(key), str) and method[key]:
                            sanitized_method[key] = method[key]
                    alg = method.get("algorithm")
                    if isinstance(alg, int) and not isinstance(alg, bool):
                        sanitized_method["algorithm"] = alg
                    if sanitized_method:
                        entry["method"] = sanitized_method
                sources = slot.get("sources")
                sanitized_sources: list[dict[str, Any]] = []
                if isinstance(sources, list) and sources:
                    sanitized_sources = [
                        {
                            "sampleUID": src["sampleUID"],
                            "datasetID": src["datasetID"],
                            "revision": src["revision"],
                        }
                        for src in sources
                        if isinstance(src, dict)
                        and isinstance(src.get("sampleUID"), str)
                        and isinstance(src.get("datasetID"), str)
                        and isinstance(src.get("revision"), int)
                        and not isinstance(src.get("revision"), bool)
                    ]
                    if sanitized_sources:
                        entry["sources"] = sanitized_sources
                confirmations = slot.get("confirmations")
                if isinstance(confirmations, list) and confirmations:
                    sanitized_conf = [c for c in confirmations if isinstance(c, str) and c]
                    if sanitized_conf:
                        entry["confirmations"] = sanitized_conf
                hand_entered = isinstance(method, dict) and method.get("handEntered") is True
                if not hand_entered:
                    if sanitized_sources:
                        if live_revisions is not None:
                            reasons: list[str] = []
                            for src in sanitized_sources:
                                live = live_revisions.get(src["datasetID"])
                                if live is None or live[1] != "ready":
                                    reasons.append(f"Dataset {src['datasetID']} is no longer available")
                                elif live[0] != src["revision"]:
                                    reasons.append(f"Dataset {src['datasetID']} updated (r{src['revision']} -> r{live[0]})")
                            if reasons:
                                entry["staleness"] = {"status": "stale", "reasons": reasons}
                    else:
                        entry["staleness"] = {"status": "unverified", "reasons": ["Dataset revision not recorded"]}
                normalized_results[def_id] = entry

        record = {
            "sampleUID": sample_uid,
            "results": normalized_results,
            "starred": sample.get("starred") is True,
            "paused": sample.get("paused") is True,
            "needAngles": sample.get("needAngles") is True,
            **_resolve_disk_notes(sample, sample_path),
        }
        if sample_uid:
            by_key[sample_uid] = record
        if sample_id:
            by_key[sample_id] = record
    return by_key


def result_projection_digest(
    result_catalog: dict[str, Any],
    disk_samples_by_id: dict[str, dict[str, Any]],
) -> str:
    payload = {
        "layoutVersion": LIBRARY_LAYOUT_VERSION,
        "resultCatalog": result_catalog,
        "samples": {k: disk_samples_by_id[k] for k in sorted(disk_samples_by_id)},
    }
    return short_hash(json.dumps(payload, sort_keys=True, ensure_ascii=False))


def build_library_export(
    index: dict[str, Any],
    asset_records: list[AssetRecord],
    source_root: Path,
    growth_projection: dict[str, Any] | None = None,
    library_id: str | None = None,
    exported_at: str | None = None,
    publish_version: str | None = None,
    result_catalog: dict[str, Any] | None = None,
    disk_samples_by_id: dict[str, dict[str, Any]] | None = None,
) -> dict[str, Any]:
    batches = index.get("batches", [])
    raw_samples = index.get("samples", [])
    samples: list[dict[str, Any]] = []
    for raw_sample in raw_samples:
        sample = dict(raw_sample)
        if disk_samples_by_id is not None:
            disk_entry = (
                disk_samples_by_id.get(sample.get("sampleUID") or "")
                or disk_samples_by_id.get(sample.get("id") or "")
            )
            if disk_entry is not None:
                if disk_entry["sampleUID"] is not None:
                    sample["sampleUID"] = disk_entry["sampleUID"]
                sample["results"] = disk_entry["results"]
                sample["notes"] = disk_entry["notes"]
                sample["notesHash"] = disk_entry["notesHash"]
                for flag in ("starred", "paused", "needAngles"):
                    if disk_entry.get(flag) is True:
                        sample[flag] = True
                    else:
                        sample.pop(flag, None)
            else:
                sample.pop("results", None)
                sample.pop("notes", None)
                sample.pop("notesHash", None)
                for flag in ("starred", "paused", "needAngles"):
                    sample.pop(flag, None)
        samples.append(sample)

    batch_ids = gather_string_list(batch.get("id", "") for batch in batches if batch.get("id"))
    sheet_names = gather_string_list(
        value for value in (sample.get("sourceSheetName") or sample.get("sheetName") for sample in samples) if value
    )
    substrates = gather_string_list(
        sample.get("substrateDisplay") or sample.get("substrateRaw")
        for sample in samples
        if sample.get("substrateDisplay") or sample.get("substrateRaw")
    )
    numeric_tag_names = gather_string_list(
        key for sample in samples for key in (sample.get("numericTags") or {}).keys()
    )
    if growth_projection is not None:
        # Standard Growth: the facet names are the English Tag labels, never legacy Chinese numeric keys.
        numeric_tag_names = gather_string_list(
            parameter["label"]
            for growth in growth_projection["growths"]
            for parameter in growth.get("parameters", [])
            if isinstance(parameter.get("value"), (int, float)) and not isinstance(parameter.get("value"), bool)
        )
    metadata_keys = gather_string_list(
        key for sample in samples for key in (sample.get("metadata") or {}).keys()
    )
    asset_groups = gather_string_list(record.sample_key for record in asset_records if record.sample_key)

    chart_bytes = sum(record.size_bytes for record in asset_records)
    chart_count = len(asset_records)

    export = {
        "schemaVersion": 1,
        "layoutVersion": LIBRARY_LAYOUT_VERSION,
        "libraryId": library_id,
        "exportedAt": exported_at,
        "publishVersion": publish_version,
        "resultCatalog": result_catalog if result_catalog is not None else {"version": 1, "definitions": []},
        "sourceSummary": {
            "sourceRootName": source_root.name,
            "libraryId": library_id,
            "exportedAt": exported_at,
            "publishVersion": publish_version,
            "indexVersion": index.get("version", 1),
            "indexCreatedAt": index.get("createdAt"),
            "indexUpdatedAt": index.get("updatedAt"),
            "batchCount": len(batches),
            "sampleCount": len(samples),
            "chartCount": chart_count,
            "chartBytes": chart_bytes,
            "metadataColumnOrder": index.get("metadataColumnOrder", []),
        },
        "batches": batches,
        "samples": samples,
        "filters": {
            "batchIds": batch_ids,
            "sheetNames": sheet_names,
            "substrates": substrates,
            "numericTagNames": numeric_tag_names,
            "metadataKeys": metadata_keys,
            "assetGroups": asset_groups,
        },
    }
    if growth_projection is not None:
        # Same projection the desktop reads: one authority, never re-derived from per-page legacy keys.
        export["growth"] = {
            "rulesVersion": growth_projection.get("rulesVersion"),
            "tags": growth_projection["tags"],
            "batches": growth_projection["batches"],
            "growths": growth_projection["growths"],
        }
    return export


def build_report(
    asset_records: list[AssetRecord],
    warnings: list[dict[str, Any]],
    errors: list[dict[str, Any]],
    forced: bool,
    exported_at: str,
) -> dict[str, Any]:
    total_bytes = sum(record.size_bytes for record in asset_records)
    largest = max(asset_records, key=lambda record: record.size_bytes, default=None)
    sample_keys = gather_string_list(record.sample_key for record in asset_records if record.sample_key)
    return {
        "exportedAt": exported_at,
        "forced": forced,
        "thresholds": summarize_thresholds(),
        "assetStats": {
            "chartCount": len(asset_records),
            "chartBytes": total_bytes,
            "largestChartKey": largest.asset_key if largest else None,
            "largestChartBytes": largest.size_bytes if largest else 0,
            "sampleKeys": sample_keys,
            "assets": [
                {
                    "asset_key": record.asset_key,
                    "url": record.url,
                    "sample_key": record.sample_key,
                    "source_file": record.source_file,
                    "size_bytes": record.size_bytes,
                }
                for record in asset_records
            ],
        },
        "warnings": warnings,
        "errors": errors,
    }
