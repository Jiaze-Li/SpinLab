from __future__ import annotations

from pathlib import Path
from typing import Any

from .chart_assets import AssetRecord, summarize_thresholds
from .common import gather_string_list, read_json, unique_names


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


def build_library_export(
    index: dict[str, Any],
    asset_records: list[AssetRecord],
    source_root: Path,
    growth_projection: dict[str, Any] | None = None,
    library_id: str | None = None,
    exported_at: str | None = None,
    publish_version: str | None = None,
) -> dict[str, Any]:
    batches = index.get("batches", [])
    samples = index.get("samples", [])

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
        "libraryId": library_id,
        "exportedAt": exported_at,
        "publishVersion": publish_version,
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
