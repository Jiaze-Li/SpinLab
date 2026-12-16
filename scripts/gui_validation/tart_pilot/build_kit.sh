#!/bin/zsh
# Pilot only (PR 536), not part of the formal acceptance flow.
# Host side: build the test bundle from the current checkout (build_test_bundle.sh), export the synthetic
# fixtures, and write the read-only share the Tart guest mounts:
#   <workdir>/share/{kit.tgz, CuaDriver.tgz, guest_run.sh, guest_tcc.sh, pdf_export_flow.js}
# Usage: build_kit.sh <workdir>
set -euo pipefail
[[ $# -eq 1 ]] || { echo "usage: $0 <workdir>" >&2; exit 2; }
HERE="${0:A:h}"; ROOT="${HERE:h:h:h}"; W="${1:A}"
K="$W/kit"; S="$W/share"
rm -rf "$K" "$W/exp_gallery" "$W/exp_3w"; mkdir -p "$K/app" "$S" "$W/out"
"$ROOT/scripts/gui_validation/build_test_bundle.sh" "$K/app" >/dev/null
(cd "$ROOT" && SPINLAB_GALLERY_GUI_EXPORT_DIR="$W/exp_gallery" SPINLAB_3W_BATCH_GUI_EXPORT_DIR="$W/exp_3w" \
  swift test --filter 'SampleGalleryTests|ThreeOmegaBatchOverviewTests' >"$W/export.log" 2>&1) \
  || { echo "fixture export failed: $W/export.log" >&2; exit 1; }
mkdir -p "$K/repo/scripts" "$K/repo/Sources/SpinLabApp" "$K/repo/docs/architecture/spinlab"
cp -R "$ROOT/scripts/gui_validation" "$K/repo/scripts/"
cp -R "$ROOT/Sources/SpinLabApp/config" "$K/repo/Sources/SpinLabApp/"
cp -R "$ROOT/docs/architecture/spinlab/rules" "$K/repo/docs/architecture/spinlab/"
cp -R "$W/exp_gallery" "$W/exp_3w" "$K/"
print -r -- "$W/exp_3w" > "$K/exp_3w/export_root.txt"   # guest_assemble.sh rewrites pending-import paths from this
cp "$HERE/guest_assemble.sh" "$K/"
COPYFILE_DISABLE=1 tar czf "$S/kit.tgz" -C "$W" kit
cp "$HERE/guest_run.sh" "$HERE/guest_tcc.sh" "$HERE/pdf_export_flow.js" "$S/"
# Same Cua Driver build as the host, so guest and host results are comparable.
[[ -f "$S/CuaDriver.tgz" ]] || COPYFILE_DISABLE=1 tar czf "$S/CuaDriver.tgz" -C /Applications CuaDriver.app
echo "$S"
