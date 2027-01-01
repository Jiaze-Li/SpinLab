#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"

cd "$repo_root"
app_path="${SPINLAB_APP_BUNDLE_PATH:-/Applications/SpinLab.app}"
force_unused_code="${SPINLAB_CHECK_UNUSED_CODE:-0}"
for arg in "$@"; do
  case "$arg" in
    --unused-code) force_unused_code=1 ;;
    *)
      echo "Usage: $0 [--unused-code]" >&2
      exit 2
      ;;
  esac
done

# Guard against accidental deletion of the tracked desktop app icon source.
if [[ ! -f "Resources/AppIcon.icns" ]]; then
  echo "Error: Resources/AppIcon.icns is missing"
  exit 1
fi

requires_build=false
requires_publish=false
recommends_publish=false
requires_unused_code=false

base_ref=""
if git rev-parse --verify origin/main >/dev/null 2>&1; then
  base_ref="origin/main"
elif git rev-parse --verify main >/dev/null 2>&1; then
  base_ref="main"
fi

while IFS= read -r path; do
  [[ -z "$path" ]] && continue
  case "$path" in
    Resources/WebLibraryTemplate/*|scripts/export_static_library.py)
      requires_publish=true
      ;;
    scripts/publish_web_library.sh|scripts/validate_web_library.py)
      recommends_publish=true
      ;;
  esac
done < <(
  {
    git diff --name-only HEAD
    git ls-files --others --exclude-standard
  } | awk '!seen[$0]++'
)

while IFS= read -r path; do
  [[ -z "$path" ]] && continue
  case "$path" in
    Sources/*.swift|Package.swift|scripts/check_unused_code.py|scripts/unused_code_baseline.json|scripts/unused_code_allowlist.json)
      requires_unused_code=true
      ;;
  esac
done < <(
  {
    git diff --name-only HEAD
    git ls-files --others --exclude-standard
    if [[ -n "$base_ref" ]]; then
      mb="$(git merge-base "$base_ref" HEAD 2>/dev/null || true)"
      if [[ -n "$mb" ]]; then
        git diff --name-only "$mb"..HEAD
      fi
    fi
  } | awk '!seen[$0]++'
)

if [[ "$force_unused_code" == "1" ]]; then
  requires_unused_code=true
fi

# Rebuild is decided from the build inputs, not from timestamps or commit dates.
build_state="$(./scripts/app_build_state.sh needs-build "$app_path")"
echo "App rebuild: $build_state"
case "$build_state" in
  yes:*) requires_build=true ;;
  no:*) ;;
  *) echo "Error: unknown app build state" >&2; exit 1 ;;
esac

# Checked here, before the review, because the fix may change the code under review (#865).
signature="$(./scripts/app_build_state.sh signature "$app_path")"
if [[ "$signature" == broken:* ]]; then
  echo "App signature: $signature"
  echo "Signature repair required: report the damaged app to Jack. The updater verifies the installed signature."
  current_branch="$(git rev-parse --abbrev-ref HEAD)"
  if [[ "$build_state" != "no: branch-unaffected" && "$current_branch" != "main" && "$current_branch" != "HEAD" ]]; then
    echo "Error: the installed app was changed after it was signed. Find out what wrote the file named above." >&2
    echo "  If this branch or main still does that, fix it before the review. Then have Jack repair the" >&2
    echo "  installed app and repeat this check." >&2
    exit 1
  fi
fi

if [[ "$requires_build" == false && "$requires_publish" == false && "$recommends_publish" == false ]]; then
  echo "No rebuild or publish required"
fi

if [[ "$requires_build" == true ]]; then
  current_branch="$(git rev-parse --abbrev-ref HEAD)"
  if [[ "$current_branch" == "main" || "$current_branch" == "HEAD" ]]; then
    # A local build difference cannot prove that a release is queued or installed.
    case "$signature" in
      none:*) echo "App missing: owner setup required before automatic updates can run." ;;
      broken:*) ;; # Reported above.
      *) echo "Release installation: owner-managed updater checks verified releases automatically. Agents never install." ;;
    esac
  else
    # Off main this makes the isolated build and installs nothing (#566).
    echo "Required: ./scripts/build_desktop_app.sh debug (isolated build only: this is not a clean main checkout, so nothing is installed)"
  fi
fi

if [[ "$requires_publish" == true ]]; then
  echo "Pending for Jack: publish the web library from the installed app (agents never publish)"
fi

if [[ "$recommends_publish" == true && "$requires_publish" == false ]]; then
  echo "Recommended for Jack: publish the web library after the next installation"
fi

if [[ "$build_state" == "no: branch-unaffected" ]]; then
  echo "Real app: not required (branch changes no app inputs)"
elif [[ ! -d "$app_path" && "$requires_build" == false ]]; then
  echo "Error: $app_path does not exist"
  exit 1
else
  echo "Real app: $app_path"
fi

if [[ -e "$HOME/Desktop/SpinLab.app" ]]; then
  echo "Error: remove $HOME/Desktop/SpinLab.app; only /Applications/SpinLab.app should exist"
  exit 1
fi

echo "Desktop app: none"

if [[ "$requires_unused_code" == true ]]; then
  if [[ -n "${PERIPHERY:-}" ]] && [[ -x "${PERIPHERY}" ]]; then
    periphery_ok=1
  elif command -v periphery >/dev/null 2>&1; then
    periphery_ok=1
  else
    periphery_ok=0
  fi
  if [[ "$periphery_ok" -ne 1 ]]; then
    echo "Unused-code check: 未运行 (periphery not found; install with 'brew install periphery' or set PERIPHERY)" >&2
    exit 2
  fi
  python3 scripts/check_unused_code.py
else
  echo "Unused-code check: skipped (no Sources/ or unused-code inputs changed)"
fi
