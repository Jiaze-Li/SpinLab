#!/usr/bin/env bash
# Plot Style Guard — enforces specs/05_PLOT_RULES.md on desktop Swift plot *text* code paths
# and on Web plot rendering paths (single renderer combined-figures.js + text style rules).
# Usage:
#   scripts/check_plot_style.sh                  (checks default Swift tree and default Web tree)
#   scripts/check_plot_style.sh <swift_dir>      (checks only the given Swift directory)
#   scripts/check_plot_style.sh --web <web_dir>  (checks only the given Web JS directory)
# Scientific curves, markers, gradients and grid lines are deliberately not inspected.
# There is NO inline exemption: comments such as "plot-style:allow" do not bypass any rule.
# The only exemptions are the two registered Swift owner files below (ALLOW_*), fixed in this script,
# and the shrinking legacy_web_plot_drawers baseline in scripts/web_plot_style_baseline.json.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MODE="both"
SCAN_DIR="$ROOT_DIR/Sources/SpinLabApp/Workbench"
WEB_DIR="$ROOT_DIR/Resources/WebLibraryTemplate"
WEB_CUSTOM=0

if [[ $# -eq 1 ]]; then
  MODE="swift"
  SCAN_DIR="$1"
elif [[ $# -eq 2 && "$1" == "--web" ]]; then
  MODE="web"
  WEB_DIR="$2"
  WEB_CUSTOM=1
elif [[ $# -gt 0 ]]; then
  echo "Usage: $0 [<swift_dir> | --web <web_dir>]" >&2
  exit 2
fi

fail=0
report() { echo "[plot-style][violation] $1"; fail=1; }

if [[ "$MODE" == "both" || "$MODE" == "swift" ]]; then
  # Files that own the shared entry points may use the low-level APIs.
  ALLOW_FONT_API='/PlotTextPolicy\.swift$'
  ALLOW_ATTR_API='/(PlotTextPolicy|MathMarkupRenderer)\.swift$'

  files=()
  while IFS= read -r f; do files+=("$f"); done < <(
    find "$SCAN_DIR" -name '*.swift' -not -path '*/Controls/*' -not -name 'PlotTextPolicy.swift' | sort
  )
  [[ ${#files[@]} -gt 0 ]] || { echo "[plot-style] no source files under $SCAN_DIR"; exit 2; }

  scan() { # <rule message> <ERE> [allow-path-regex]
    local msg="$1" re="$2" allow="${3:-}" matches hit
    for f in "${files[@]}"; do
      if [[ -n "$allow" && "$f" =~ $allow ]]; then continue; fi
      matches="$(grep -nE "$re" "$f" | grep -vE '^[0-9]+:[[:space:]]*//' || true)"
      [[ -z "$matches" ]] && continue
      while IFS= read -r hit; do
        [[ -n "$hit" ]] && report "$msg: ${f#$ROOT_DIR/}:$hit"
      done <<< "$matches"
    done
  }

  scan "direct font creation (use PlotTextPolicy.font / WorkbenchChartStyle.makeTextLine)" \
    'CTFontCreate[A-Za-z]*\(|NSFont[ (.]|UIFont[ (.]|Font\.custom\(|\.systemFont\(' "$ALLOW_FONT_API"
  scan "non-Arial font name literal" \
    '"[^"]*(TimesNewRoman|Times New Roman|Helvetica|Menlo|Courier|SFMono|SF Mono|Georgia|Palatino|Verdana|Calibri)[^"]*"' "$ALLOW_FONT_API"
  scan "text stroke / shadow" \
    'kCTStrokeColorAttributeName|kCTStrokeWidthAttributeName|setShadow\(|NSShadow|\.strokeColor|setTextDrawingMode' ""
  scan "text attributes built outside the shared factory" \
    'kCTFontAttributeName|kCTForegroundColorAttributeName|CTLineCreateWithAttributedString' "$ALLOW_ATTR_API"
  scan "text color variable not PlotTextPolicy.black/white" \
    '\b(label|text|title|axisTitle|legendText)Color[[:space:]]*(:[^=]+)?=[[:space:]]*[^P[:space:]]' ""
  scan "inline CGColor passed as text color" \
    '(draw(Centered|LeftAligned|RightAligned|Rotated[0-9]*|Markup)[A-Za-z0-9]*|makeTextLine|makeLine)\([^)]*[cC]olor:[[:space:]]*CGColor\(|^[[:space:]]*color:[[:space:]]*CGColor\(' ""

  if [[ $fail -eq 0 ]]; then
    echo "[plot-style] OK (${#files[@]} files scanned under ${SCAN_DIR#$ROOT_DIR/})"
  fi
fi

if [[ "$MODE" == "both" || "$MODE" == "web" ]]; then
  if ! python3 - "$ROOT_DIR" "$WEB_DIR" "$WEB_CUSTOM" <<'PY'
import json
import re
import sys
from pathlib import Path

root = Path(sys.argv[1]).resolve()
web_dir = Path(sys.argv[2]).resolve()
web_custom = sys.argv[3] == "1"

js_files = sorted(web_dir.glob("*.js"))
if not js_files:
    print(f"[plot-style] no JS files under {web_dir}")
    sys.exit(2)

legacy = set()
if not web_custom:
    baseline_path = root / "scripts/web_plot_style_baseline.json"
    data = json.loads(baseline_path.read_text(encoding="utf-8"))
    for rel in data.get("legacy_web_plot_drawers", []):
        legacy.add(rel)
        if not (root / rel).is_file():
            print(f"[plot-style][violation] legacy baseline entry no longer exists (remove from baseline): {rel}")
            sys.exit(1)

non_arial = re.compile(
    r'"[^"]*(TimesNewRoman|Times New Roman|Helvetica|Menlo|Courier|SFMono|SF Mono|Georgia|Palatino|Verdana|Calibri)[^"]*"'
    r"|'[^']*(TimesNewRoman|Times New Roman|Helvetica|Menlo|Courier|SFMono|SF Mono|Georgia|Palatino|Verdana|Calibri)[^']*'"
)
text_tag = re.compile(r"<text\b[^>]*>")
fill_attr = re.compile(r'\bfill\s*=\s*["\']([^"\']+)["\']', re.I)
stroke_attr = re.compile(r"\bstroke\s*=", re.I)
text_shadow = re.compile(r"text-shadow", re.I)
custom_svg = re.compile(r'<svg[^>]*role\s*=\s*["\']img["\']|<polyline\b', re.I)
custom_palette = re.compile(r"\b(?:const|let|var)\s+(?:plot)?palette\s*=\s*\[[^\]]*#[0-9a-fA-F]{3,6}", re.I)

violations = []

def rel_label(path: Path) -> str:
    try:
        return str(path.relative_to(root))
    except ValueError:
        return str(path)

for path in js_files:
    rel = rel_label(path)
    text = path.read_text(encoding="utf-8")
    lines = text.splitlines()
    if path.name == "combined-figures.js":
        for idx, line in enumerate(lines, 1):
            stripped = line.lstrip()
            if stripped.startswith("//"):
                continue
            if non_arial.search(line):
                violations.append(f"non-Arial font name literal: {rel}:{idx}:{line.strip()}")
            if text_shadow.search(line):
                violations.append(f"text stroke / shadow: {rel}:{idx}:{line.strip()}")
            for m in text_tag.finditer(line):
                tag = m.group(0)
                if stroke_attr.search(tag):
                    violations.append(f"text stroke / shadow: {rel}:{idx}:{tag}")
                fm = fill_attr.search(tag)
                if fm and fm.group(1).upper() not in ("#000000", "#FFFFFF"):
                    violations.append(f"text color must be #000000 or #FFFFFF: {rel}:{idx}:{tag}")
    else:
        if rel in legacy:
            continue
        for idx, line in enumerate(lines, 1):
            stripped = line.lstrip()
            if stripped.startswith("//"):
                continue
            if custom_svg.search(line):
                violations.append(
                    f"custom scientific plot SVG outside combined-figures.js: {rel}:{idx}:{line.strip()}"
                )
            if custom_palette.search(line):
                violations.append(
                    f"custom plot palette outside combined-figures.js: {rel}:{idx}:{line.strip()}"
                )

if violations:
    for v in violations:
        print(f"[plot-style][violation] {v}")
    sys.exit(1)

print(f"[plot-style] Web OK ({len(js_files)} files scanned under {rel_label(web_dir)})")
PY
  then
    fail=1
  fi
fi

if [[ $fail -ne 0 ]]; then
  echo "[plot-style] FAILED — see specs/05_PLOT_RULES.md"
  exit 1
fi
