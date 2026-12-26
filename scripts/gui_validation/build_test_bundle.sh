#!/bin/zsh
# Build an independent GUI-test copy of SpinLab from the CURRENT checkout.
# Bundle id com.spinlab.guitest, never touches /Applications/SpinLab.app.
# Usage: build_test_bundle.sh <out-dir>   -> prints <out-dir>/SpinLabGUITest.app
set -euo pipefail
[[ $# -eq 1 ]] || { echo "usage: $0 <out-dir>" >&2; exit 2; }
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
OUT="$1/SpinLabGUITest.app"
cd "$ROOT"
REV="$(git rev-parse --short=12 HEAD)"
if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then REV="${REV}-dirty"; echo "warn: tracked changes present; bundle labelled ${REV}" >&2; fi
swift build -c debug 2>&1 | tail -2
BIN_DIR=$(swift build -c debug --show-bin-path)
rm -rf "$OUT"; mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN_DIR/SpinLabApp" "$OUT/Contents/MacOS/SpinLabGUITest"
for b in "$BIN_DIR"/*.bundle; do [[ -d $b && $b != *Tests* ]] && cp -R "$b" "$OUT/Contents/Resources/"; done
PUBLISH_BUNDLE_DIR="$OUT/Contents/Resources/Publish"
mkdir -p "$PUBLISH_BUNDLE_DIR/scripts/tests" "$PUBLISH_BUNDLE_DIR/config"
for script_name in publish_web_library.sh export_static_library.py validate_web_library.py check_web_library_page.py check_web_library_changes.py publish_research_topics.py verify_research_page.mjs start_chrome.mjs; do
  cp "$ROOT/scripts/$script_name" "$PUBLISH_BUNDLE_DIR/scripts/$script_name"
  chmod +x "$PUBLISH_BUNDLE_DIR/scripts/$script_name"
done
if [[ -d "$ROOT/scripts/web_library_export" ]]; then
  cp -R "$ROOT/scripts/web_library_export" "$PUBLISH_BUNDLE_DIR/scripts/"
  find "$PUBLISH_BUNDLE_DIR/scripts/web_library_export" -name '__pycache__' -type d -exec rm -rf {} +
fi
cp "$ROOT/scripts/tests/web_library_compare_harness.js" "$PUBLISH_BUNDLE_DIR/scripts/tests/web_library_compare_harness.js"
cp -R "$ROOT/Resources/WebLibraryTemplate" "$PUBLISH_BUNDLE_DIR/WebLibraryTemplate"
cp "$ROOT/Sources/SpinLabApp/config/new_sample_form_schema.json" "$PUBLISH_BUNDLE_DIR/config/new_sample_form_schema.json"
cat > "$OUT/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>SpinLabGUITest</string>
<key>CFBundleIdentifier</key><string>com.spinlab.guitest</string>
<key>CFBundleVersion</key><string>${REV}</string>
<key>CFBundleShortVersionString</key><string>${REV}</string>
<key>CFBundleExecutable</key><string>SpinLabGUITest</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
P
"$ROOT/scripts/sign_app_bundle.sh" "$OUT"
echo "$OUT"
