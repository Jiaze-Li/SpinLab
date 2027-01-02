#!/usr/bin/env python3
from __future__ import annotations

import argparse
import os
import json
import re
import sys
from pathlib import Path
from typing import Any, Iterable

# Runs from inside the signed app bundle: a __pycache__ written there would break its signature.
sys.dont_write_bytecode = True

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))


ABSOLUTE_LOCAL_PATH_RE = re.compile(r"^(?:/|[A-Za-z]:[\\/]|\\\\|file://)", re.IGNORECASE)
JSON_PATH_RE = re.compile(r'(?i)(?:/|\\\\)[^"\n]*\.(?:dat|lvm)(?=$|[^A-Za-z0-9_])')
_SAFE_NEWS_SHA_RE = re.compile(r"^[0-9a-f]{64}$")


def is_safe_news_thumbnail_src(raw: Any) -> bool:
    """Single Python validator contract for `data/news.json` thumbnail paths (matches Swift `WebLibraryNewsExporter`)."""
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
        return bool(_SAFE_NEWS_SHA_RE.match(stem) and prefix == stem[:2])
    return src.startswith("./research/") and len(parts) >= 3


def repo_root() -> Path:
    return Path(__file__).resolve().parents[1]


# Keep in step with WEB_TEMPLATE_FILES in export_static_library.py (a test checks both).
WEB_TEMPLATE_FILES = [
    "index.html",
    "news.html",
    "styles.css",
    "app-search.js",
    "app-notes-report.js",
    "app.js",
    "app-results.js",
    "photo-upload.js",
    "app-photos.js",
    "raw-plots.js",
    "raw-plots.css",
    "new-sample.html",
    "new-sample.css",
    "growth-form.js",
    "op-crypto.js",
    "mobile-store.js",
    "sw.js",
    "growth.html",
    "growth.js",
    "new-sample.js",
    "compare.js",
    "compare.css",
    "compare-overview.css",
    "topics.html",
    "topics.css",
    "topics-core.js",
    "topics-claims.js",
    "topics-screening.js",
    "topics-tools.js",
    "topics-figures.js",
    "topics-harmonics.js",
    "topics-harmonics.css",
    "research-plan.js",
    "topics.js",
    "research-link.js",
    "topics-news.js",
    "site-nav.js",
    "overview.css",
    "overview-model.js",
    "overview-draw.js",
    "combined-figures.js",
    "overview-large.js",
    "overview-stars.js",
    "overview.js",
    "_headers",
]


def template_dir(override: Path | str | None = None) -> Path:
    if override is not None:
        return Path(override).expanduser().resolve()
    root = repo_root()
    bundled = root / "WebLibraryTemplate"
    if bundled.exists():
        return bundled
    return root / "Resources" / "WebLibraryTemplate"


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Validate the exported SpinLab web library bundle.")
    parser.add_argument(
        "--output-dir",
        required=True,
        help="Export output directory to validate (e.g. <web_repo>/public)",
    )
    parser.add_argument(
        "--template-dir",
        help="Web Library template directory (default: bundled WebLibraryTemplate/ or Resources/WebLibraryTemplate/)",
    )
    parser.add_argument(
        "--library-root",
        help="Source Library directory; when provided for a V2 Library, verifies live samples match library.json and overview.json excludes trashed samples.",
    )
    parser.add_argument("--verbose", action="store_true", help="Print validation progress")
    return parser.parse_args()


def load_json(path: Path, errors: list[str]) -> Any | None:
    if not path.exists():
        errors.append(f"Missing required JSON file: {path}")
        return None
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        errors.append(f"Invalid JSON in {path}: {exc.msg} (line {exc.lineno}, column {exc.colno})")
        return None


def iter_json_files(output_dir: Path) -> Iterable[Path]:
    if not output_dir.exists():
        return []
    return sorted(path for path in output_dir.rglob("*.json") if path.is_file())


def is_absolute_local_path(value: str) -> bool:
    return bool(ABSOLUTE_LOCAL_PATH_RE.match(value.strip()))


def validate_asset_key(value: Any, context: str, errors: list[str]) -> None:
    if not isinstance(value, str):
        errors.append(f"{context}.asset_key must be a string")
        return
    text = value.strip()
    if not text:
        errors.append(f"{context}.asset_key must be non-empty")
    if text.startswith(("http://", "https://")):
        errors.append(f"{context}.asset_key must not start with http:// or https://")
    if "/Users/" in text:
        errors.append(f"{context}.asset_key must not contain /Users/")
    if is_absolute_local_path(text):
        errors.append(f"{context}.asset_key must not be an absolute local path")


def validate_url(value: Any, context: str, errors: list[str]) -> None:
    if not isinstance(value, str):
        errors.append(f"{context}.url must be a string")
        return
    text = value.strip()
    if not text:
        errors.append(f"{context}.url must be non-empty")
    if "/Users/" in text:
        errors.append(f"{context}.url must not contain /Users/")
    if is_absolute_local_path(text):
        errors.append(f"{context}.url must not be an absolute local path")


def validate_chart_assets(report: Any, errors: list[str]) -> None:
    if not isinstance(report, dict):
        errors.append("data/export_report.json must contain a JSON object")
        return

    asset_stats = report.get("assetStats")
    if not isinstance(asset_stats, dict):
        errors.append("data/export_report.json must contain assetStats")
        return

    assets = asset_stats.get("assets")
    if not isinstance(assets, list):
        errors.append("data/export_report.json assetStats.assets must be a list")
        return

    for index, asset in enumerate(assets):
        context = f"data/export_report.json assetStats.assets[{index}]"
        if not isinstance(asset, dict):
            errors.append(f"{context} must be an object")
            continue
        if "asset_key" not in asset:
            errors.append(f"{context} must contain asset_key")
        else:
            validate_asset_key(asset.get("asset_key"), context, errors)
        if "url" not in asset:
            errors.append(f"{context} must contain url")
        else:
            validate_url(asset.get("url"), context, errors)


def validate_new_sample_form(form: Any, errors: list[str]) -> None:
    if form is None:
        return
    if not isinstance(form, dict):
        errors.append("data/new_sample_form.json must contain a JSON object")
        return
    substrate = form.get("substrate")
    lists = {
        "labs": form.get("labs"),
        "growthMaterials": form.get("growthMaterials"),
        "substrate.materials": substrate.get("materials") if isinstance(substrate, dict) else None,
        "substrate.orientations": substrate.get("orientations") if isinstance(substrate, dict) else None,
    }
    for name, values in lists.items():
        if not isinstance(values, list) or not values or not all(isinstance(v, str) and v for v in values):
            errors.append(f"data/new_sample_form.json {name} must be a non-empty list of strings")
    for name in ("required", "numberFields", "rheedFields"):
        entries = form.get(name)
        if not isinstance(entries, list) or not entries or not all(isinstance(e, dict) and e.get("key") for e in entries):
            errors.append(f"data/new_sample_form.json {name} must be a non-empty list of fields with keys")
    default_treatment = substrate.get("defaultTreatment") if isinstance(substrate, dict) else None
    if not isinstance(default_treatment, str) or not default_treatment:
        errors.append("data/new_sample_form.json substrate.defaultTreatment must be a non-empty string")


def validate_frontend(app_js: Path, errors: list[str]) -> None:
    if not app_js.exists():
        errors.append(f"Missing required frontend file: {app_js}")
        return

    text = app_js.read_text(encoding="utf-8")
    chart_block_start = text.find("function renderCharts(sample) {")
    chart_block_end = text.find("function renderDetail() {")
    chart_block = text[chart_block_start:chart_block_end] if chart_block_start != -1 and chart_block_end != -1 else text

    if 'src="${escapeHtml(chart.url)}"' not in chart_block:
        errors.append("public/app.js must render chart images using chart.url")

    if "assets/" in text:
        errors.append("public/app.js must not hard-code assets/ image paths")

    if re.search(r'src="[^"]*(?:asset_key|sample|batch|assets/)[^"]*"', chart_block):
        errors.append("public/app.js must not build chart image paths from asset_key, sample, batch, or assets/")


def validate_generated_ui_matches_templates(output_dir: Path, errors: list[str], source_dir: Path | None = None) -> None:
    source_dir = source_dir or template_dir()
    if not source_dir.exists():
        errors.append(f"Missing Web Library template directory: {source_dir}")
        return

    for name in WEB_TEMPLATE_FILES:
        generated_path = output_dir / name
        template_path = source_dir / name
        if not template_path.exists():
            errors.append(f"Missing Web Library template file: {template_path}")
            continue
        if not generated_path.exists():
            errors.append(f"Missing generated Web Library file: {generated_path}")
            continue
        generated_text = generated_path.read_text(encoding="utf-8")
        from export_static_library import render_web_template
        template_text = render_web_template(name, source_dir)
        if generated_text != template_text:
            errors.append(
                "Generated Web Library output was edited directly. "
                "Move UI changes to Resources/WebLibraryTemplate/."
            )
            return


FUNCTION_DECL_RE = re.compile(r"^function\s+([A-Za-z_$][\w$]*)\s*\(", re.M)
LOCAL_ASSET_RE = re.compile(r"""(?:src|href)=["'](\./[^"'?]+\.(?:js|css))(\?[^"']*)?["']""")
ASSET_VERSION_RE = re.compile(r"\?v=[0-9A-Za-z]+$")


def find_runtime_overrides(sources: dict[str, str]) -> list[str]:
    """Names of functions declared in one template script and re-assigned at runtime (any script).

    Features must extend the page through its `features` registry, never by replacing a function that
    another file declared. The declared-function list is derived from the sources, not hand-written.
    """
    declared: dict[str, str] = {}
    for name, text in sources.items():
        for match in FUNCTION_DECL_RE.finditer(text):
            declared.setdefault(match.group(1), name)
    problems: list[str] = []
    for name, text in sources.items():
        for func, owner in declared.items():
            pattern = re.compile(rf"^\s*(?:window\.)?{re.escape(func)}\s*=(?!=)", re.M)
            for match in pattern.finditer(text):
                line = text.count("\n", 0, match.start()) + 1
                problems.append(f"{name}:{line} re-assigns function {func}() declared in {owner}")
    return problems


def validate_no_runtime_function_overrides(output_dir: Path, errors: list[str]) -> None:
    sources = {path.name: path.read_text(encoding="utf-8") for path in sorted(output_dir.glob("*.js"))}
    for problem in find_runtime_overrides(sources):
        errors.append(f"Web Library script replaces a function at runtime ({problem}); extend through registerFeature() instead")


def validate_asset_versioning(output_dir: Path, errors: list[str]) -> None:
    """Exported pages must address every script/stylesheet with a content version, and not be cached."""
    for page in ("index.html", "news.html", "new-sample.html", "growth.html", "topics.html"):
        path = output_dir / page
        if not path.exists():
            continue
        text = path.read_text(encoding="utf-8")
        if "__ASSET_VERSION__" in text:
            errors.append(f"{page} still contains the __ASSET_VERSION__ placeholder")
        for match in LOCAL_ASSET_RE.finditer(text):
            if not ASSET_VERSION_RE.search(match.group(2) or ""):
                errors.append(f"{page} loads {match.group(1)} without a ?v=<version> address")
    headers = output_dir / "_headers"
    if not headers.exists() or "Cache-Control: no-cache" not in headers.read_text(encoding="utf-8"):
        errors.append("_headers must set Cache-Control: no-cache")


def validate_live_sample_alignment(
    output_dir: Path,
    library_root: Path,
    library_data: Any,
    errors: list[str],
) -> None:
    """For a V2 Library, checks that live samples in library.json match disk and trashed samples stay hidden."""
    layout_path = library_root / "_spinlab" / "layout_version.json"
    if not layout_path.is_file():
        return
    try:
        layout = json.loads(layout_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        errors.append(f"Cannot read layout_version.json in {library_root}: {exc}")
        return
    if not isinstance(layout, dict) or layout.get("version") != 2:
        return
    if not isinstance(library_data, dict):
        return

    live_uids: set[str] = set()
    trashed_uids: set[str] = set()
    for sample_path in sorted((library_root / "records" / "samples").glob("*/sample.json")):
        try:
            sample = json.loads(sample_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            errors.append(f"Cannot read sample record {sample_path}: {exc}")
            continue
        if not isinstance(sample, dict):
            continue
        uid = sample.get("sampleUID")
        if not isinstance(uid, str) or not uid.strip():
            continue
        uid = uid.strip()
        if sample.get("deletedAt") is not None:
            trashed_uids.add(uid)
        else:
            live_uids.add(uid)

    exported_samples = library_data.get("samples")
    if not isinstance(exported_samples, list):
        errors.append("data/library.json samples must be a list")
        return

    exported_live_uids: set[str] = set()
    for sample in exported_samples:
        if not isinstance(sample, dict):
            continue
        uid = sample.get("sampleUID")
        if not isinstance(uid, str) or not uid.strip():
            continue
        uid = uid.strip()
        if sample.get("deletedAt") is None:
            exported_live_uids.add(uid)
            if uid in trashed_uids:
                errors.append(f"Trashed sample '{uid}' is exposed without deletedAt in data/library.json")

    missing_live = sorted(live_uids - exported_live_uids)
    extra_live = sorted(exported_live_uids - live_uids - trashed_uids)
    if missing_live:
        errors.append(f"Live samples missing from data/library.json: {', '.join(missing_live)}")
    if extra_live:
        errors.append(f"Unexpected non-deleted samples in data/library.json not live in Library: {', '.join(extra_live)}")

    overview_path = output_dir / "raw-plots" / "overview.json"
    if overview_path.is_file():
        overview = load_json(overview_path, errors)
        if isinstance(overview, dict) and isinstance(overview.get("samples"), list):
            leaked = sorted({
                str(s.get("uid"))
                for s in overview["samples"]
                if isinstance(s, dict) and s.get("uid") in trashed_uids
            })
            if leaked:
                errors.append(f"Trashed samples present in raw-plots/overview.json: {', '.join(leaked)}")


def validate_news_feed(
    news_data: Any,
    library_data: Any,
    output_dir: Path,
    errors: list[str],
) -> None:
    if news_data is None:
        return
    if not isinstance(news_data, dict):
        errors.append("data/news.json must contain a JSON object")
        return
    if news_data.get("schema") != "spinlab.news/v1":
        errors.append("data/news.json schema must be 'spinlab.news/v1'")
    generated_at = news_data.get("generatedAt")
    if not isinstance(generated_at, str) or not generated_at.strip():
        errors.append("data/news.json generatedAt must be a non-empty string")
    items = news_data.get("items")
    if not isinstance(items, list):
        errors.append("data/news.json items must be a list")
        return

    trashed_uids = {
        str(s.get("sampleUID")).strip()
        for s in (library_data.get("samples") or [] if isinstance(library_data, dict) else [])
        if isinstance(s, dict) and s.get("deletedAt") is not None and isinstance(s.get("sampleUID"), str)
    }
    seen_ids: set[str] = set()
    valid_categories = {"new-data", "analysis-note"}
    for index, item in enumerate(items):
        ctx = f"data/news.json items[{index}]"
        if not isinstance(item, dict):
            errors.append(f"{ctx} must be an object")
            continue
        item_id = item.get("id")
        if not isinstance(item_id, str) or not item_id.strip():
            errors.append(f"{ctx}.id must be a non-empty string")
        elif item_id in seen_ids:
            errors.append(f"{ctx}.id is duplicate: '{item_id}'")
        else:
            seen_ids.add(item_id)
        category = item.get("category")
        if category not in valid_categories:
            errors.append(f"{ctx}.category must be one of {sorted(valid_categories)}")
        for field in ("createdAt", "message"):
            val = item.get(field)
            if not isinstance(val, str) or not val.strip():
                errors.append(f"{ctx}.{field} must be a non-empty string")
        samples = item.get("samples")
        if not isinstance(samples, list):
            errors.append(f"{ctx}.samples must be a list")
        else:
            for s in samples:
                uid = s.get("uid") if isinstance(s, dict) else None
                if isinstance(uid, str) and uid in trashed_uids:
                    errors.append(f"{ctx} references trashed sample '{uid}'")
        thumb = item.get("thumbnail")
        if thumb is not None:
            src = thumb.get("src") if isinstance(thumb, dict) else None
            if not is_safe_news_thumbnail_src(src):
                errors.append(f"{ctx}.thumbnail.src must be a safe relative path under ./raw-plots/images/ or ./research/")
            elif src.startswith("./raw-plots/"):
                target = output_dir / src.removeprefix("./")
                if not target.is_file():
                    errors.append(f"{ctx}.thumbnail.src file does not exist: {src}")


def validate_output_directory(
    output_dir: Path,
    verbose: bool,
    source_template_dir: Path | None = None,
    library_root: Path | None = None,
) -> list[str]:
    errors: list[str] = []
    if verbose:
        print(f"[validate-web] validating {output_dir}")

    if not output_dir.exists():
        errors.append(f"Missing output directory: {output_dir}")
        return errors
    if not output_dir.is_dir():
        errors.append(f"Output path is not a directory: {output_dir}")
        return errors

    library_json = output_dir / "data" / "library.json"
    report_json = output_dir / "data" / "export_report.json"
    app_js = output_dir / "app.js"

    library_data = load_json(library_json, errors)
    report_data = load_json(report_json, errors)

    if library_data is not None and not isinstance(library_data, dict):
        errors.append("data/library.json must contain a JSON object")
    if library_root is not None:
        validate_live_sample_alignment(output_dir, library_root, library_data, errors)

    validate_chart_assets(report_data, errors)
    validate_news_feed(load_json(output_dir / "data" / "news.json", errors), library_data, output_dir, errors)
    validate_new_sample_form(load_json(output_dir / "data" / "new_sample_form.json", errors), errors)
    validate_frontend(app_js, errors)
    validate_generated_ui_matches_templates(output_dir, errors, source_dir=source_template_dir)
    validate_no_runtime_function_overrides(output_dir, errors)
    validate_asset_versioning(output_dir, errors)

    for json_path in iter_json_files(output_dir):
        try:
            raw_text = json_path.read_text(encoding="utf-8")
        except OSError as exc:
            errors.append(f"Unable to read JSON file {json_path}: {exc}")
            continue
        if "/Users/jack/" in raw_text:
            errors.append(f"{json_path} must not contain /Users/jack/")
        if JSON_PATH_RE.search(raw_text):
            errors.append(f"{json_path} must not contain raw .dat or .lvm paths")

    forbidden_files = [
        path
        for path in output_dir.rglob("*")
        if path.is_file() and path.suffix.lower() in {".dat", ".lvm"}
    ]
    for path in forbidden_files:
        errors.append(f"public/ must not contain {path.suffix.lower()} files: {path}")

    return errors


def main() -> int:
    args = parse_args()
    output_dir = Path(args.output_dir).expanduser().resolve()
    source_template_dir = template_dir(args.template_dir)
    library_root = Path(args.library_root).expanduser().resolve() if args.library_root else None
    errors = validate_output_directory(output_dir, args.verbose, source_template_dir=source_template_dir, library_root=library_root)

    if errors:
        print("Web Library validation failed:")
        for error in errors:
            print(f"- {error}")
        return 1

    print("Web Library validation passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
