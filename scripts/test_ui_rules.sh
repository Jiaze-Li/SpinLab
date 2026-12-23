#!/usr/bin/env bash
# Self-test for the UI rules guard: it must reject new violations and accept clean/shrinking code.
set -euo pipefail
# Private temporary folder, deleted when this script ends (scripts/test_files.py).
[[ -n "${SPINLAB_TEST_FILES:-}" ]] || exec python3 "$(dirname "$0")/test_files.py" -- bash "$0" "$@"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CHECK=(python3 -I "$ROOT_DIR/scripts/ui_rules_check.py")
TMP="$(mktemp -d "${TMPDIR:-/tmp}/spinlab.XXXXXXXX")"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/src"
fail() { echo "SELF-TEST FAILED: $1"; exit 1; }

cat > "$TMP/src/Clean.swift" <<'SW'
// .padding(12) in a comment is ignored
struct Clean { var body: some View { VStack(spacing: AppSpacing.md) { Text("x").padding(AppSpacing.lg).padding(.horizontal, AppSpacing.xxl).padding(0) } } }
SW
echo '{}' > "$TMP/baseline.json"
"${CHECK[@]}" --root "$TMP/src" --baseline "$TMP/baseline.json" >/dev/null || fail "clean file rejected"

cat > "$TMP/src/Bad.swift" <<'SW'
struct Bad { var body: some View { VStack(spacing: 10) { Text("x").padding(20).padding(.top, 18).font(.caption) } } }
SW
if "${CHECK[@]}" --root "$TMP/src" --baseline "$TMP/baseline.json" >/dev/null; then fail "new violations accepted"; fi

"${CHECK[@]}" --root "$TMP/src" --baseline "$TMP/baseline.json" --update-baseline >/dev/null
"${CHECK[@]}" --root "$TMP/src" --baseline "$TMP/baseline.json" >/dev/null || fail "baselined violations rejected"

echo 'struct Bad { var body: some View { Text("x").padding(20).font(.caption) } }' > "$TMP/src/Bad.swift"
"${CHECK[@]}" --root "$TMP/src" --baseline "$TMP/baseline.json" >/dev/null || fail "shrinking violations rejected"

echo 'struct Bad { var body: some View { Text("x").padding(20).padding(8).padding(6).padding(4).font(.caption) } }' > "$TMP/src/Bad.swift"
if "${CHECK[@]}" --root "$TMP/src" --baseline "$TMP/baseline.json" >/dev/null; then fail "growing violations accepted"; fi
# "//" inside a string literal must not hide a later violation on the same line
printf '%s\n' 'struct S { var body: some View { Text("https://x.y").padding(20) } }' > "$TMP/src/Bad.swift"
echo '{}' > "$TMP/empty.json"
if "${CHECK[@]}" --root "$TMP/src" --baseline "$TMP/empty.json" >/dev/null; then fail "violation after // in a string missed"; fi

# CJK string literals in UI views must be rejected unless baselined; CJK in comments is ignored
cat > "$TMP/src/Bad.swift" <<'SW'
// 注释里的中文不影响检查
struct S { var body: some View { Text("中文按钮") } }
SW
if "${CHECK[@]}" --root "$TMP/src" --baseline "$TMP/empty.json" >/dev/null; then fail "cjk-ui-literal not rejected"; fi
cat > "$TMP/src/Bad.swift" <<'SW'
// 注释里的中文不影响检查
struct S { var body: some View { Text("English Button") } }
SW
"${CHECK[@]}" --root "$TMP/src" --baseline "$TMP/empty.json" >/dev/null || fail "cjk comment wrongly rejected"

# Non-standard disclosure headers (DisclosureGroup or manual chevron.down/right toggle) must be rejected; CollapsibleSectionHeader and comments are accepted
cat > "$TMP/src/Bad.swift" <<'SW'
// DisclosureGroup("Ignored", isExpanded: $open) {}
struct BadDisclosure { var body: some View { DisclosureGroup("Details", isExpanded: $open) { Text("x") } } }
SW
if "${CHECK[@]}" --root "$TMP/src" --baseline "$TMP/empty.json" >/dev/null; then fail "DisclosureGroup not rejected"; fi

cat > "$TMP/src/Bad.swift" <<'SW'
struct BadChevron { var body: some View { Image(systemName: open ? "chevron.down" : "chevron.right") } }
SW
if "${CHECK[@]}" --root "$TMP/src" --baseline "$TMP/empty.json" >/dev/null; then fail "manual chevron disclosure not rejected"; fi

cat > "$TMP/src/Bad.swift" <<'SW'
// DisclosureGroup("Ignored", isExpanded: $open) {}
struct GoodDisclosure { var body: some View { CollapsibleSectionHeader(title: "Details", isExpanded: $open) } }
SW
"${CHECK[@]}" --root "$TMP/src" --baseline "$TMP/empty.json" >/dev/null || fail "CollapsibleSectionHeader wrongly rejected"

# the baseline may not be raised relative to the target branch
echo '{"A.swift":{"numeric-spacing":2}}' > "$TMP/base.json"
echo '{"B.swift":{"numeric-spacing":2}}' > "$TMP/moved.json"
echo '{"A.swift":{"numeric-spacing":3}}' > "$TMP/raised.json"
mkdir -p "$TMP/none"
"${CHECK[@]}" --root "$TMP/none" --baseline "$TMP/moved.json" --base-baseline "$TMP/base.json" >/dev/null || fail "rename-only baseline rejected"
if "${CHECK[@]}" --root "$TMP/none" --baseline "$TMP/raised.json" --base-baseline "$TMP/base.json" >/dev/null; then fail "raised baseline accepted"; fi
echo "ui-rules self-test: OK"
