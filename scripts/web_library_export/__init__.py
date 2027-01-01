"""Template helpers for the static Web Library bundle (data export lives in Swift)."""
from __future__ import annotations

from .common import (
    ensure_inside,
    gather_string_list,
    natural_key,
    read_json,
    safe_slug,
    short_hash,
    unique_names,
    utc_now_iso,
    write_json,
)
from .templates import (
    RETIRED_WEB_TEMPLATE_FILES,
    WEB_TEMPLATE_FILES,
    clean_generated_output,
    read_web_library_template,
    render_web_template,
    web_asset_version,
    web_library_template_dir,
    write_web_library_templates,
)

__all__ = [
    "RETIRED_WEB_TEMPLATE_FILES",
    "WEB_TEMPLATE_FILES",
    "clean_generated_output",
    "ensure_inside",
    "gather_string_list",
    "natural_key",
    "read_json",
    "read_web_library_template",
    "render_web_template",
    "safe_slug",
    "short_hash",
    "unique_names",
    "utc_now_iso",
    "web_asset_version",
    "web_library_template_dir",
    "write_json",
    "write_web_library_templates",
]
