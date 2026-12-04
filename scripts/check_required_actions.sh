#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
pointer_file="/Users/jack/Library/Application Support/SpinLab/config/.repo_pointer.json"
expected_repo_root="/Users/jack/Downloads/scripts/Codex SpinLab/SpinLab"
expected_repository_config_dir="/Users/jack/Downloads/scripts/Codex SpinLab/SpinLab/Sources/SpinLabApp/config"

cd "$repo_root"
app_path="${SPINLAB_APP_BUNDLE_PATH:-/Applications/SpinLab.app}"

# Guard against accidental deletion of the tracked desktop app icon source.
if [[ ! -f "Resources/AppIcon.icns" ]]; then
  echo "Error: Resources/AppIcon.icns is missing"
  exit 1
fi

requires_build=false
requires_publish=false
recommends_publish=false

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

# Rebuild is decided from the build inputs, not from timestamps or commit dates.
build_state="$(./scripts/app_build_state.sh needs-build "$app_path")"
echo "App rebuild: $build_state"
if [[ "$build_state" == yes:* ]]; then
  requires_build=true
fi

if [[ "$requires_build" == false && "$requires_publish" == false && "$recommends_publish" == false ]]; then
  echo "No rebuild or publish required"
fi

if [[ "$requires_build" == true ]]; then
  echo "Required: ./scripts/build_desktop_app.sh debug"
fi

if [[ "$requires_publish" == true ]]; then
  echo "Required: ./scripts/publish_web_library.sh"
fi

if [[ "$recommends_publish" == true && "$requires_publish" == false ]]; then
  echo "Recommended: ./scripts/publish_web_library.sh"
fi

if [[ -f "$pointer_file" ]]; then
  if ! grep -Fq "\"repo_root\": \"$expected_repo_root\"" "$pointer_file" || \
     ! grep -Fq "\"repository_config_dir\": \"$expected_repository_config_dir\"" "$pointer_file"; then
    echo "Restart SpinLab.app"
  fi
fi

if [[ ! -d "$app_path" && "$requires_build" == false ]]; then
  echo "Error: $app_path does not exist"
  exit 1
fi

if [[ -e "$HOME/Desktop/SpinLab.app" ]]; then
  echo "Error: remove $HOME/Desktop/SpinLab.app; only /Applications/SpinLab.app should exist"
  exit 1
fi

echo "Real app: $app_path"
echo "Desktop app: none"
