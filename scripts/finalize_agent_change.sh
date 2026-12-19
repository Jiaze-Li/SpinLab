#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
app_path="${SPINLAB_APP_BUNDLE_PATH:-/Applications/SpinLab.app}"
desktop_shadow="$HOME/Desktop/SpinLab.app"

cd "$repo_root"

check_output=""
check_status=0
if check_output="$(./scripts/check_required_actions.sh 2>&1)"; then
  check_status=0
else
  check_status=$?
fi

if [[ -n "$check_output" ]]; then
  printf '%s\n' "$check_output"
fi

if [[ $check_status -ne 0 ]]; then
  exit "$check_status"
fi

if grep -Fq "Required: ./scripts/build_desktop_app.sh debug" <<<"$check_output"; then
  ./scripts/build_desktop_app.sh debug
fi

if [[ -e "$desktop_shadow" ]]; then
  echo "Error: remove $desktop_shadow; only $app_path should exist"
  exit 1
fi
echo "Desktop shadow: absent"

# Publication is a separate, authorized operation. Never push from the finalizer.
if grep -Fxq "Required: ./scripts/publish_web_library.sh" <<<"$check_output"; then
  echo "Web publication pending: run ./scripts/publish_web_library.sh separately with authorization and validation."
fi

if grep -Fxq "App rebuild: no: branch-unaffected" <<<"$check_output"; then
  # Only the installed bundle is irrelevant. Today's web inputs also go into
  # the bundle, but a new independent requirement must not disappear here.
  if grep -q '^Required:' <<<"$check_output"; then
    echo "Error: complete the required actions above before closing out this branch." >&2
    exit 1
  fi
else
  if [[ ! -d "$app_path" ]]; then
    echo "Error: $app_path does not exist"
    exit 1
  fi

  version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_path/Contents/Info.plist")"
  build_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app_path/Contents/Info.plist")"

  echo "Version: $version"
  echo "CFBundleVersion: $build_version"
fi
