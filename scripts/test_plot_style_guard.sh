#!/usr/bin/env bash
# Proves the Plot Style Guard passes the real tree and rejects deliberate violations (Swift and Web).
set -euo pipefail
# Private temporary folder, deleted when this script ends (scripts/test_files.py).
[[ -n "${SPINLAB_TEST_FILES:-}" ]] || exec python3 "$(dirname "$0")/test_files.py" -- bash "$0" "$@"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
GUARD="$ROOT_DIR/scripts/check_plot_style.sh"
FIX="$ROOT_DIR/scripts/tests/plot_style_guard_fixtures"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/spinlab.XXXXXXXX")"; trap 'rm -rf "$TMP"' EXIT

echo "== real tree must pass (Swift + Web) =="
"$GUARD"

echo "== clean Swift fixture must pass (curve/grid colors allowed) =="
mkdir -p "$TMP/clean"; cp "$FIX/clean.swift.txt" "$TMP/clean/Clean.swift"
"$GUARD" "$TMP/clean"

status=0
for v in "$FIX"/violation_*.swift.txt; do
  name="$(basename "$v" .swift.txt)"
  mkdir -p "$TMP/$name"; cp "$v" "$TMP/$name/Renderer.swift"
  if "$GUARD" "$TMP/$name" >"$TMP/$name.out" 2>&1; then
    echo "FAIL: guard did not reject $name"; status=1
  else
    echo "ok: guard rejected $name -> $(grep -m1 'violation' "$TMP/$name.out" | sed 's/.*\[violation\] //' | cut -c1-90)"
  fi
done

echo "== clean Web fixture must pass =="
mkdir -p "$TMP/web_clean"; cp "$FIX/web_clean_combined-figures.js.txt" "$TMP/web_clean/combined-figures.js"
"$GUARD" --web "$TMP/web_clean"

for v in "$FIX"/web_violation_*.js.txt; do
  name="$(basename "$v" .js.txt)"
  mkdir -p "$TMP/$name"
  case "$name" in
    web_violation_text_color|web_violation_non_arial)
      cp "$v" "$TMP/$name/combined-figures.js" ;;
    *)
      cp "$v" "$TMP/$name/custom-plot.js" ;;
  esac
  if "$GUARD" --web "$TMP/$name" >"$TMP/$name.out" 2>&1; then
    echo "FAIL: guard did not reject $name"; status=1
  else
    echo "ok: guard rejected $name -> $(grep -m1 'violation' "$TMP/$name.out" | sed 's/.*\[violation\] //' | cut -c1-90)"
  fi
done

exit $status
