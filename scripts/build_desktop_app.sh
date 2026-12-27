#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME_DEFAULT="SpinLab"
APP_NAME="${SPINLAB_APP_NAME:-${APP_NAME_DEFAULT}}"
PRODUCT_NAME="SpinLabApp"
APP_BUNDLE_NAME="${APP_NAME}.app"
# SPINLAB_APP_BUNDLE_PATH exists for the isolated script tests.
APP_BUNDLE_PATH="${SPINLAB_APP_BUNDLE_PATH:-/Applications/${APP_BUNDLE_NAME}}"
[[ "${APP_BUNDLE_PATH}" == *.app ]] || { echo "App bundle path must end in .app: ${APP_BUNDLE_PATH}"; exit 1; }
BUILD_STATE="${ROOT_DIR}/scripts/app_build_state.sh"
BUILD_CONFIGURATION="${1:-debug}"
APP_VERSION_SOURCE="${ROOT_DIR}/Sources/SpinLabCore/AppVersion.swift"
APP_ICON_SOURCE="${ROOT_DIR}/Resources/AppIcon.icns"

if [[ "${BUILD_CONFIGURATION}" != "debug" && "${BUILD_CONFIGURATION}" != "release" ]]; then
  echo "Usage: $0 [debug|release]"
  exit 1
fi

cd "${ROOT_DIR}"

# Only Jack installs into /Applications, with his own command, which sets SPINLAB_OWNER_INSTALL and builds a clean,
# up-to-date main checkout (#566). Any other branch checkout builds the isolated test bundle instead and never
# touches the installed app. SPINLAB_INSTALL_GATE_PATH exists for the isolated script tests.
INSTALL_GATE_PATH="${SPINLAB_INSTALL_GATE_PATH:-/Applications/${APP_BUNDLE_NAME}}"
if [[ "${APP_BUNDLE_PATH}" == "${INSTALL_GATE_PATH}" && ( "${SPINLAB_OWNER_INSTALL:-}" != "1" || "${SPINLAB_FORCE_INSTALL:-}" != "1" ) ]]; then
  if [[ "${SPINLAB_OWNER_INSTALL:-}" == "1" ]]; then
    INSTALL_STATE="$("${BUILD_STATE}" install-checkout)"
  else
    INSTALL_STATE="no: only Jack installs, with his own install command"
  fi
  if [[ "${INSTALL_STATE}" != yes ]]; then
    # On main (or detached) the caller meant to install: a refusal is a failure, never a quiet success.
    CURRENT_REF="$(git rev-parse --abbrev-ref HEAD)"
    if [[ "${CURRENT_REF}" == main || "${CURRENT_REF}" == HEAD ]]; then
      echo "Install refused: ${INSTALL_STATE#no: }. Nothing was installed into ${APP_BUNDLE_PATH}." >&2
      exit 1
    fi
    ISOLATED_DIR="${SPINLAB_ISOLATED_BUILD_DIR:-${ROOT_DIR}/.build/isolated-app}"
    echo "Not installing into ${APP_BUNDLE_PATH} (${INSTALL_STATE#no: })."
    echo "Building the isolated test bundle instead (see docs/architecture/ISOLATED_LAUNCH.md)..."
    mkdir -p "${ISOLATED_DIR}"
    "${ROOT_DIR}/scripts/gui_validation/build_test_bundle.sh" "${ISOLATED_DIR}"
    echo "Isolated build only; the installed app is unchanged. Jack installs from main after the merge."
    exit 0
  fi
fi

APP_VERSION_RAW=""
if [[ -f "${APP_VERSION_SOURCE}" ]]; then
  APP_VERSION_RAW="$(sed -n 's/^[[:space:]]*\(package[[:space:]]\{1,\}\)\{0,1\}static let library = "\([^"]*\)".*/\2/p' "${APP_VERSION_SOURCE}" | head -n 1)"
fi
APP_VERSION="${SPINLAB_APP_VERSION:-${APP_VERSION_RAW:-0.1.0}}"
APP_BUILD_VERSION="${SPINLAB_APP_BUILD_VERSION:-$(date +%Y%m%d%H%M)}"

# Refuse before spending time on a build; checked again right before the app is replaced.
"${BUILD_STATE}" guard-install "${APP_BUNDLE_PATH}" >/dev/null
INPUT_DIGEST="$("${BUILD_STATE}" digest)"
SOURCE_COMMIT="$(git rev-parse HEAD)"
SOURCE_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
SOURCE_CLEAN="$("${BUILD_STATE}" clean)"
xml_text() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g'; }
SOURCE_BRANCH_XML="$(xml_text "${SOURCE_BRANCH}")"
SOURCE_WORKTREE_XML="$(xml_text "$(cd "${ROOT_DIR}" && pwd -P)")"

echo "Building ${PRODUCT_NAME} (${BUILD_CONFIGURATION})..."
swift build -c "${BUILD_CONFIGURATION}"

BIN_DIR="$(swift build -c "${BUILD_CONFIGURATION}" --show-bin-path)"
BIN_PATH="${BIN_DIR}/${PRODUCT_NAME}"

if [[ ! -f "${BIN_PATH}" ]]; then
  echo "Build output not found at ${BIN_PATH}"
  exit 1
fi

# Inputs edited while compiling: record no match, so the next check asks for a rebuild.
if [[ "$("${BUILD_STATE}" digest)" != "${INPUT_DIGEST}" ]]; then
  INPUT_DIGEST="changed-during-build"
  SOURCE_CLEAN="no"
fi
[[ "$("${BUILD_STATE}" clean)" == "yes" && "$(git rev-parse HEAD)" == "${SOURCE_COMMIT}" ]] || SOURCE_CLEAN="no"

echo "Packaging app bundle at ${APP_BUNDLE_PATH}..."
# Assemble and sign beside the installed app, then swap it in whole. launchd starts the background collector from
# APP_BUNDLE_PATH every minute: a half-built app there would be run, and signing it while it runs fails (#832).
mkdir -p "$(dirname "${APP_BUNDLE_PATH}")"
# On the same disk as the app, so that moving it in is a rename.
STAGE_DIR="$(dirname "${APP_BUNDLE_PATH}")/.${APP_NAME}-install.$$"
mkdir "${STAGE_DIR}"
STAGED_APP="${STAGE_DIR}/$(basename "${APP_BUNDLE_PATH}")"
PREVIOUS_APP="${STAGE_DIR}/previous.app"
finish_stage() {
  # Stopped between the two renames: put the previous app back before removing the folder that holds it.
  if [[ -d "${PREVIOUS_APP}" && ! -e "${APP_BUNDLE_PATH}" ]]; then
    mv "${PREVIOUS_APP}" "${APP_BUNDLE_PATH}" || { echo "The previous app is kept at ${PREVIOUS_APP}" >&2; return; }
  fi
  rm -rf "${STAGE_DIR}"
}
trap finish_stage EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
mkdir -p "${STAGED_APP}/Contents/MacOS"

cp "${BIN_PATH}" "${STAGED_APP}/Contents/MacOS/${APP_NAME}"
chmod +x "${STAGED_APP}/Contents/MacOS/${APP_NAME}"

if [[ -f "${APP_ICON_SOURCE}" ]]; then
  mkdir -p "${STAGED_APP}/Contents/Resources"
  cp "${APP_ICON_SOURCE}" "${STAGED_APP}/Contents/Resources/AppIcon.icns"
fi

BIN_DIR="$(dirname "${BIN_PATH}")"
mkdir -p "${STAGED_APP}/Contents/Resources"
for bundle in "${BIN_DIR}"/*.bundle; do
  [[ -d "${bundle}" ]] || continue
  bundle_name="$(basename "${bundle}")"
  # Skip test bundles — they have no place in a production app bundle.
  [[ "${bundle_name}" == *Tests* ]] && continue
  cp -R "${bundle}" "${STAGED_APP}/Contents/Resources/"
done

PUBLISH_BUNDLE_DIR="${STAGED_APP}/Contents/Resources/Publish"
mkdir -p "${PUBLISH_BUNDLE_DIR}/scripts/tests" "${PUBLISH_BUNDLE_DIR}/config"
for script_name in publish_web_library.sh export_static_library.py validate_web_library.py check_web_library_page.py check_web_library_changes.py publish_research_topics.py verify_research_page.mjs start_chrome.mjs; do
  cp "${ROOT_DIR}/scripts/${script_name}" "${PUBLISH_BUNDLE_DIR}/scripts/${script_name}"
  chmod +x "${PUBLISH_BUNDLE_DIR}/scripts/${script_name}"
done
if [[ -d "${ROOT_DIR}/scripts/web_library_export" ]]; then
  cp -R "${ROOT_DIR}/scripts/web_library_export" "${PUBLISH_BUNDLE_DIR}/scripts/"
  find "${PUBLISH_BUNDLE_DIR}/scripts/web_library_export" -name '__pycache__' -type d -exec rm -rf {} +
fi
cp "${ROOT_DIR}/scripts/tests/web_library_compare_harness.js" "${PUBLISH_BUNDLE_DIR}/scripts/tests/web_library_compare_harness.js"
cp -R "${ROOT_DIR}/Resources/WebLibraryTemplate" "${PUBLISH_BUNDLE_DIR}/WebLibraryTemplate"
cp "${ROOT_DIR}/Sources/SpinLabApp/config/new_sample_form_schema.json" "${PUBLISH_BUNDLE_DIR}/config/new_sample_form_schema.json"

cat > "${STAGED_APP}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key>
  <string>com.spinlab.app</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleVersion</key>
  <string>${APP_BUILD_VERSION}</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>SpinLabSourceCommit</key>
  <string>${SOURCE_COMMIT}</string>
  <key>SpinLabSourceBranch</key>
  <string>${SOURCE_BRANCH_XML}</string>
  <key>SpinLabSourceClean</key>
  <string>${SOURCE_CLEAN}</string>
  <key>SpinLabSourceWorktree</key>
  <string>${SOURCE_WORKTREE_XML}</string>
  <key>SpinLabInputDigest</key>
  <string>${INPUT_DIGEST}</string>
  <key>CFBundleExecutable</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
PLIST

# Sign the bundle. This creates _CodeSignature/CodeResources, sealing Info.plist, the executable and the inner
# resource bundles (resource-only, no code). The script says which identity it uses and why.
"${ROOT_DIR}/scripts/sign_app_bundle.sh" "${STAGED_APP}"
codesign --verify --deep --strict "${STAGED_APP}"

"${BUILD_STATE}" guard-install "${APP_BUNDLE_PATH}"
if [[ -e "${APP_BUNDLE_PATH}" ]]; then
  mv "${APP_BUNDLE_PATH}" "${PREVIOUS_APP}"
fi
mv "${STAGED_APP}" "${APP_BUNDLE_PATH}"

echo "Version: ${APP_VERSION} (${APP_BUILD_VERSION})"
echo "Done: ${APP_BUNDLE_PATH}"

if [[ "${BUILD_CONFIGURATION}" == "debug" ]]; then
  "${ROOT_DIR}/scripts/verify_app_bundle.sh"
fi

# The background phone collector is part of the installed app: installing the app installs or updates it
# (docs/PHONE_WRITEBACK_CONTRACT.md). Test bundles and isolated builds never register it.
if [[ "${APP_BUNDLE_PATH}" == "/Applications/${APP_BUNDLE_NAME}" && "${SPINLAB_SKIP_BACKGROUND_INTAKE:-}" != "1" ]]; then
  "${ROOT_DIR}/scripts/background_intake.sh" install "${APP_BUNDLE_PATH}" \
    || echo "Background phone collection was not set up; run ./scripts/background_intake.sh install" >&2
fi
