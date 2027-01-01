from __future__ import annotations

import hashlib
import re
import shutil
from pathlib import Path

# Monotonic version of the research-topic web page template (topics.html and its assets).
# Kept equal to <meta name="spinlab-research-page-version" content="N"> in Resources/WebLibraryTemplate/topics.html.
# Raise both and update RESEARCH_PAGE_TEMPLATE_DIGEST whenever a file in RESEARCH_PAGE_FILES changes
# incompatibly (or update only RESEARCH_PAGE_TEMPLATE_DIGEST after confirming a non-breaking change).
# An older SpinLab refuses to overwrite a site with a higher version (no downgrade).
RESEARCH_PAGE_VERSION = 9
RESEARCH_PAGE_TEMPLATE_DIGEST = "42710db74f0a055bc0c04a2179adae9331afd16729055f2db9930b598ac9a6b4"
RESEARCH_PAGE_VERSION_META_RE = re.compile(
    r"""<meta[^>]+name=["']spinlab-research-page-version["'][^>]+content=["'](\d+)["']""",
    re.IGNORECASE,
)

# Subset of WEB_TEMPLATE_FILES needed for standalone research-page upgrade (without touching
# index.html, new-sample.html, growth.html, data/, assets/, or phone write-back data).
RESEARCH_PAGE_FILES = [
    "topics.html",
    "topics.css",
    "topics-core.js",
    "topics-claims.js",
    "topics-screening.js",
    "topics-figures.js",
    "topics-harmonics.js",
    "topics-harmonics.css",
    "topics-news.js",
    "research-plan.js",
    "topics.js",
    "site-nav.js",
    "research-link.js",
    "op-crypto.js",
    "mobile-store.js",
    "styles.css",
    "sw.js",
    "_headers",
]

# Files shared with older pages that must not be overwritten during a topic publish when they
# already exist on the site (replacing sw.js evicts the cache of ?v=<old> scripts used offline by
# untouched index.html, new-sample.html and growth.html).
RESEARCH_PAGE_PRESERVE_IF_EXISTS = frozenset({"sw.js", "_headers"})

# Every file in Resources/WebLibraryTemplate that ends up in the published public/ folder.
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

# Template files that no longer exist. Removed from the output so an old published copy cannot linger.
RETIRED_WEB_TEMPLATE_FILES = ["compare-overview.js", "compare-scope.js"]


def clean_generated_output(output_dir: Path) -> None:
    for name in [*WEB_TEMPLATE_FILES, *RETIRED_WEB_TEMPLATE_FILES]:
        path = output_dir / name
        if path.exists():
            path.unlink()
    for name in ["data", "assets"]:
        path = output_dir / name
        if path.exists():
            shutil.rmtree(path)


def web_library_template_dir(override: Path | str | None = None) -> Path:
    if override is not None:
        return Path(override).expanduser().resolve()
    root = Path(__file__).resolve().parents[2]
    bundled = root / "WebLibraryTemplate"
    if bundled.exists():
        return bundled
    return root / "Resources" / "WebLibraryTemplate"


def read_web_library_template(name: str, template_dir: Path | None = None) -> str:
    template_path = (template_dir or web_library_template_dir()) / name
    if not template_path.exists():
        raise RuntimeError(f"Missing Web Library template: {template_path}")
    return template_path.read_text(encoding="utf-8")


def web_asset_version(template_dir: Path) -> str:
    """Short hash of every script and stylesheet, so a changed file gets a new address and phones never reuse a stale copy."""
    digest = hashlib.sha1()
    for name in sorted(WEB_TEMPLATE_FILES):
        if name.endswith((".js", ".css")):
            digest.update((template_dir / name).read_bytes())
    return digest.hexdigest()[:10]


def render_web_template(name: str, template_dir: Path | None = None) -> str:
    template_dir = template_dir or web_library_template_dir()
    text = (template_dir / name).read_text(encoding="utf-8")
    return text.replace("__ASSET_VERSION__", web_asset_version(template_dir))


def write_web_library_templates(output_dir: Path, template_dir: Path | None = None) -> None:
    # Web Library UI source of truth is Resources/WebLibraryTemplate/ (or bundled WebLibraryTemplate/).
    # <web_repo>/public/ is generated output and may be replaced on every publish.
    # Do not edit generated public files directly.
    resolved_dir = template_dir or web_library_template_dir()
    for name in WEB_TEMPLATE_FILES:
        (output_dir / name).write_text(render_web_template(name, resolved_dir), encoding="utf-8")


def parse_research_page_version(html_text: str) -> int | None:
    """Return the monotonic research page version declared in topics.html, or None if absent/legacy."""
    match = RESEARCH_PAGE_VERSION_META_RE.search(html_text or "")
    if match:
        return int(match.group(1))
    reverse = re.search(
        r"""<meta[^>]+content=["'](\d+)["'][^>]+name=["']spinlab-research-page-version["']""",
        html_text or "",
        re.IGNORECASE,
    )
    return int(reverse.group(1)) if reverse else None


def render_research_page_files(template_dir: Path | None = None) -> dict[str, bytes]:
    """Render every file in RESEARCH_PAGE_FILES from the single template source of truth."""
    resolved_dir = template_dir or web_library_template_dir()
    return {name: render_web_template(name, resolved_dir).encode("utf-8") for name in RESEARCH_PAGE_FILES}
