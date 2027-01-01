#!/usr/bin/env bash
set -euo pipefail

# Runs from inside the signed app bundle: a __pycache__ written there would break its signature, and macOS would then
# forget the permissions Jack gave SpinLab. This covers every Python step below, whatever it imports.
export PYTHONDONTWRITEBYTECODE=1

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
publish_root="${SPINLAB_PUBLISH_ROOT:-$(cd "$script_dir/.." && pwd)}"

# Both the Library to publish and the target Web Library repository are owned by SpinLab settings
# and must be passed explicitly; this script never probes sibling directories on its own.
library_root="${SPINLAB_LIBRARY_ROOT:-}"
web_repo="${SPINLAB_WEB_LIBRARY_DIR:-}"
template_dir="${SPINLAB_WEB_TEMPLATE_DIR:-}"
schema_path="${SPINLAB_NEW_SAMPLE_SCHEMA_PATH:-}"
harness_path="${SPINLAB_PAGE_CHECK_HARNESS_PATH:-}"
rules_book_dir="${SPINLAB_RULES_BOOK_DIR:-}"
# Fingerprint of a held set of removals that a person agreed to publish (printed in the HELD line).
allow_removals=""
skip_data_export=0
spinlab_bin="${SPINLAB_APP_BIN:-}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --library-root)
            library_root="${2:-}"
            shift 2
            ;;
        --web-repo)
            web_repo="${2:-}"
            shift 2
            ;;
        --template-dir)
            template_dir="${2:-}"
            shift 2
            ;;
        --schema-path)
            schema_path="${2:-}"
            shift 2
            ;;
        --harness-path)
            harness_path="${2:-}"
            shift 2
            ;;
        --rules-book-dir)
            rules_book_dir="${2:-}"
            shift 2
            ;;
        --allow-removals)
            allow_removals="${2:-}"
            shift 2
            ;;
        --skip-data-export)
            skip_data_export=1
            shift
            ;;
        --spinlab-bin)
            spinlab_bin="${2:-}"
            shift 2
            ;;
        *)
            printf '[publish-web] Unknown argument: %s\n' "$1" >&2
            exit 1
            ;;
    esac
done

if [[ -z "$template_dir" ]]; then
    if [[ -d "$publish_root/WebLibraryTemplate" ]]; then
        template_dir="$publish_root/WebLibraryTemplate"
    else
        template_dir="$publish_root/Resources/WebLibraryTemplate"
    fi
fi

if [[ -z "$schema_path" ]]; then
    if [[ -f "$publish_root/config/new_sample_form_schema.json" ]]; then
        schema_path="$publish_root/config/new_sample_form_schema.json"
    else
        schema_path="$publish_root/Sources/SpinLabApp/config/new_sample_form_schema.json"
    fi
fi

if [[ -z "$harness_path" ]]; then
    harness_path="$publish_root/scripts/tests/web_library_compare_harness.js"
fi

log() {
    printf '[publish-web] %s\n' "$1"
}

if [[ -z "$library_root" ]]; then
    log "No Library given: set SPINLAB_LIBRARY_ROOT or pass --library-root (SpinLab passes its selected Library when it publishes)."
    exit 1
fi

if [[ ! -d "$library_root" ]]; then
    log "Library folder does not exist: $library_root"
    exit 1
fi

if [[ -z "$web_repo" ]]; then
    log "No web library repository given: set SPINLAB_WEB_LIBRARY_DIR or pass --web-repo (choose the Web Repository in SpinLab Publish)."
    exit 1
fi

if [[ ! -d "$web_repo" ]]; then
    log "Missing web library repo: $web_repo"
    exit 1
fi

if [[ ! -d "$web_repo/.git" ]]; then
    log "Web library repo is not a git repository: $web_repo"
    exit 1
fi

if git -C "$web_repo" rev-parse --quiet --verify MERGE_HEAD >/dev/null; then
    log "Conflict: an unfinished merge is waiting in $web_repo; resolve it there and publish again."
    exit 1
fi

export_output_dir="$web_repo/public"

if [[ $skip_data_export -eq 0 ]]; then
    if [[ -z "$spinlab_bin" ]]; then
        if [[ -x "$publish_root/../../MacOS/SpinLab" ]]; then
            spinlab_bin="$publish_root/../../MacOS/SpinLab"
        elif [[ -x "$publish_root/.build/debug/SpinLabApp" ]]; then
            spinlab_bin="$publish_root/.build/debug/SpinLabApp"
        elif [[ -x "$publish_root/.build/release/SpinLabApp" ]]; then
            spinlab_bin="$publish_root/.build/release/SpinLabApp"
        fi
    fi
    if [[ -z "$spinlab_bin" || ! -x "$spinlab_bin" ]]; then
        log "Cannot find SpinLab executable for data export; pass --spinlab-bin or set SPINLAB_APP_BIN."
        exit 1
    fi
    swift_export_args=(
        --export-web-library
        --library-root "$library_root"
        --output-dir "$export_output_dir"
        --schema-path "$schema_path"
    )
    if [[ -n "$rules_book_dir" ]]; then
        swift_export_args+=(--rules-book-dir "$rules_book_dir")
    fi
    log "Exporting static library data with SpinLab..."
    "$spinlab_bin" "${swift_export_args[@]}"
fi

log "Copying Web Library templates..."
python3 "$publish_root/scripts/export_static_library.py" \
    --output-dir "$export_output_dir" \
    --template-dir "$template_dir"

log "Validating web library snapshot..."
python3 "$publish_root/scripts/validate_web_library.py" \
    --output-dir "$export_output_dir" \
    --template-dir "$template_dir" \
    --library-root "$library_root"

log "Checking the exported page in a headless browser..."
page_check_status=0
python3 "$publish_root/scripts/check_web_library_page.py" \
    --output-dir "$export_output_dir" \
    --harness-path "$harness_path" || page_check_status=$?
if [[ $page_check_status -eq 3 ]]; then
    # No headless browser on this machine: reported as NOT RUN (never as a pass), publishing continues.
    log "Page check NOT RUN: no headless browser found."
elif [[ $page_check_status -eq 4 ]]; then
    # Chrome ran out of time: not a broken page, but not a checked one either, so nothing goes out.
    log "Page check not completed; nothing was committed or pushed."
    exit "$page_check_status"
elif [[ $page_check_status -ne 0 ]]; then
    log "Page check failed; nothing was committed or pushed."
    exit "$page_check_status"
fi

log "Checking web snapshot changes..."
change_check_status=0
python3 "$publish_root/scripts/check_web_library_changes.py" \
    --repo-dir "$web_repo" --allow-removals "$allow_removals" || change_check_status=$?
case $change_check_status in
    0) exit 0 ;;
    10) ;;
    5)
        log "Held: content that is on the web page would disappear; nothing was committed or pushed."
        exit 5
        ;;
    *) exit "$change_check_status" ;;
esac

cd "$web_repo"

if ! git diff --cached --quiet -- . ':(exclude)public'; then
    log "Conflict: unrelated staged changes exist in $web_repo; nothing was published."
    exit 1
fi

if ! git diff --cached --quiet -- public/research; then
    log "Conflict: files under public/research are staged in $web_repo; research topics are published on their own."
    exit 1
fi

log "Publishing changes from public/ (research topics are published separately and stay out of this commit)..."
git add -- public ':(exclude)public/research'
# Nothing is staged when an earlier publish committed this snapshot and could not push it.
if ! git diff --cached --quiet; then
    git commit -m "Update SpinLab web snapshot"
fi

# Research topics are pushed by their own scoped publish, which works in a private clone, so the remote may have moved
# since this checkout last fetched. Take its new commits in (never a forced push) and push again, a few times at most.
# Giving up here is not silent: SpinLab reads a failure after "Publishing changes" as an update that was not sent, shows
# it on the Publish page, tries again and notifies when it lasts a day (WebPublishHold, kind publish).
attempt=1
until git push; do
    if [[ $attempt -ge 3 ]]; then
        log "Push was rejected $attempt times; the snapshot is committed here and will be pushed by the next publish."
        exit 1
    fi
    attempt=$((attempt + 1))
    log "The remote has new commits (for example a research topic); merging them in and pushing again..."
    if ! git fetch; then
        log "The remote cannot be reached; the snapshot is committed here and will be pushed by the next publish."
        exit 1
    fi
    if ! git merge --no-edit '@{upstream}'; then
        log "Conflict: could not merge the remote's new commits; nothing was forced. Resolve it in $web_repo and publish again."
        exit 1
    fi
done

log "Cloudflare Pages will redeploy automatically."
log "Site: https://spinlab-web-library.pages.dev"
