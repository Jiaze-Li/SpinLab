#!/usr/bin/env bash
# Focused reproducible tests for scripts/test_rule_drift_guard.sh using an isolated git repo.
set -uo pipefail
# Private temporary folder, deleted when this script ends (scripts/test_files.py).
[[ -n "${SPINLAB_TEST_FILES:-}" ]] || exec python3 "$(dirname "$0")/test_files.py" -- bash "$0" "$@"

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC_SCRIPT="$ROOT_DIR/scripts/test_rule_drift_guard.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/spinlab.XXXXXXXX")"
trap 'rm -rf "$TMP"' EXIT

REPO="$TMP/repo"
RUNTIME_DIR="$TMP/private-user-rules-dir"
mkdir -p "$REPO/scripts" "$REPO/Sources/SpinLabApp/config" "$REPO/Sources/SpinLabApp/Rules/Logic" "$REPO/Sources/SpinLabApp/Rules/UI" "$REPO/Sources/SpinLabDomain/Routing" "$REPO/Tests/SpinLabAppTests" "$REPO/docs" "$RUNTIME_DIR"

cp "$SRC_SCRIPT" "$REPO/scripts/test_rule_drift_guard.sh"
chmod +x "$REPO/scripts/test_rule_drift_guard.sh"

# Helper commands for isolated script tests (never used in production).
cat > "$TMP/mock_list_ok.sh" <<'EOF'
#!/usr/bin/env bash
cat <<'LIST'
SpinLabAppTests.V210ImportAndParseTests/sampleTest()
SpinLabAppTests.V213InboxClosedLoopTests/sampleTest()
SpinLabAppTests.V221RoutingExplanationTests/sampleTest()
SpinLabAppTests.V515RulesBookStateTests/sampleTest()
SpinLabAppTests.V515RulesBootstrapperMigrationTests/sampleTest()
SpinLabAppTests.V5115RulesBootstrapperCharacterizationTests/sampleTest()
SpinLabAppTests.V515RulesPanelStoreTests/sampleTest()
SpinLabAppTests.V515SharedSubstrateTests/sampleTest()
SpinLabAppTests.V515FileRoutingSemanticRulesV4Tests/sampleTest()
SpinLabAppTests.RuleBookSSOTRepairTests/sampleTest()
SpinLabAppTests.RuleLoaderCacheGenerationTests/sampleTest()
LIST
EOF
chmod +x "$TMP/mock_list_ok.sh"

cat > "$TMP/mock_test_ok.sh" <<'EOF'
#!/usr/bin/env bash
echo "MOCK_TEST_RAN: $*"
exit 0
EOF
chmod +x "$TMP/mock_test_ok.sh"

cat > "$TMP/mock_test_fail.sh" <<'EOF'
#!/usr/bin/env bash
echo "MOCK_TEST_FAILED: $*" >&2
exit 1
EOF
chmod +x "$TMP/mock_test_fail.sh"

cd "$REPO"
git init -q -b main .
git config user.email test@example.com
git config user.name test

for f in import_filters.json filename_tokenization.json sample_identification.json workflow.json library_import_rules.json; do
  echo "{\"file\":\"$f\"}" > "Sources/SpinLabApp/config/$f"
done
echo "// bootstrap" > Sources/SpinLabApp/Rules/Logic/RulesBootstrapper.swift
echo "// test" > Tests/SpinLabAppTests/V515RulesBookStateTests.swift
echo "readme" > docs/note.md
git add -A
git commit -q -m "initial commit"
BASE_SHA="$(git rev-parse HEAD)"

fail=0

assert_case() {
  local name="$1" want_exit="$2" want_pattern="$3" forbid_pattern="$4"
  shift 4
  local out got
  out="$("$@" 2>&1)"
  got=$?
  if [[ "$got" != "$want_exit" ]]; then
    echo "FAIL - $name (want exit $want_exit, got $got)"
    echo "$out"
    fail=1
    return
  fi
  if [[ -n "$want_pattern" ]] && ! printf '%s\n' "$out" | tr '\n' ' ' | grep -qE "$want_pattern"; then
    echo "FAIL - $name (missing pattern: $want_pattern)"
    echo "$out"
    fail=1
    return
  fi
  if [[ -n "$forbid_pattern" ]] && printf '%s\n' "$out" | tr '\n' ' ' | grep -qE "$forbid_pattern"; then
    echo "FAIL - $name (forbidden pattern matched: $forbid_pattern)"
    echo "$out"
    fail=1
    return
  fi
  echo "ok   - $name"
}

run_guard() {
  RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" \
  RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" \
  bash "$REPO/scripts/test_rule_drift_guard.sh"
}

# 1. Missing/unset base ref in single-commit repo -> conservative run
assert_case "single-commit repo without base runs conservatively" 0 "Running guard suites in safe mode.*MOCK_TEST_RAN" "Skipping guard suites" \
  env -u RULE_GUARD_BASE_REF RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 2. Genuine no-change -> skips with explicit reason
assert_case "genuine no-change skips explicitly" 0 "No rule-critical files changed.*Skipping guard suites" "MOCK_TEST_RAN" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="pull_request" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 3. Unrelated change -> skips with explicit reason
git checkout -q -b feat/unrelated "$BASE_SHA"
echo "updated" >> docs/note.md
git add docs/note.md && git commit -q -m "docs only"
assert_case "unrelated change skips explicitly" 0 "No rule-critical files changed.*Skipping guard suites" "MOCK_TEST_RAN" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="pull_request" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 4. Current rule JSON change -> triggers
git checkout -q -b feat/rule-json "$BASE_SHA"
echo '{"updated":true}' > Sources/SpinLabApp/config/workflow.json
git add Sources/SpinLabApp/config/workflow.json && git commit -q -m "update workflow.json"
assert_case "rule json change triggers guard" 0 "MOCK_TEST_RAN.*\[rule-guard\] PASS" "Skipping guard suites" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="pull_request" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 5. RulesBootstrapper change -> triggers
git checkout -q -b feat/bootstrap "$BASE_SHA"
echo "// updated" >> Sources/SpinLabApp/Rules/Logic/RulesBootstrapper.swift
git add Sources/SpinLabApp/Rules/Logic/RulesBootstrapper.swift && git commit -q -m "update bootstrapper"
assert_case "bootstrapper change triggers guard" 0 "MOCK_TEST_RAN.*\[rule-guard\] PASS" "Skipping guard suites" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="pull_request" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 6. Guard/test change -> triggers
git checkout -q -b feat/test-change "$BASE_SHA"
echo "// test updated" >> Tests/SpinLabAppTests/V515RulesBookStateTests.swift
git add Tests/SpinLabAppTests/V515RulesBookStateTests.swift && git commit -q -m "update test"
assert_case "selected test change triggers guard" 0 "MOCK_TEST_RAN.*\[rule-guard\] PASS" "Skipping guard suites" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="pull_request" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 6b. Rule schema decoder / RulesPanel store change -> triggers
git checkout -q -b feat/schema-panel-change "$BASE_SHA"
echo "// schema" > Sources/SpinLabDomain/Routing/FilenameRuleSetSchema.swift
echo "// store" > Sources/SpinLabApp/Rules/UI/RulesManagementStore.swift
git add Sources/SpinLabDomain/Routing/FilenameRuleSetSchema.swift Sources/SpinLabApp/Rules/UI/RulesManagementStore.swift
git commit -q -m "update schema and panel store"
assert_case "rule schema and panel store change triggers guard" 0 "MOCK_TEST_RAN.*\[rule-guard\] PASS" "Skipping guard suites" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="pull_request" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 6c. Rule-critical file outside Rules/ (moved by the domain reorganisation) -> triggers
git checkout -q -b feat/rule-ref-change "$BASE_SHA"
mkdir -p Sources/SpinLabDomain/Sidecar
echo "// rule ref grammar" > Sources/SpinLabDomain/Sidecar/RuleRef.swift
git add Sources/SpinLabDomain/Sidecar/RuleRef.swift && git commit -q -m "update rule ref grammar"
assert_case "rule-critical file outside Rules/ triggers guard" 0 "MOCK_TEST_RAN.*\[rule-guard\] PASS" "Skipping guard suites" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="pull_request" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 6d. Inbox routing logic (former Import/, moved to Inbox/Logic/ in B2) -> triggers
git checkout -q -b feat/inbox-logic-change "$BASE_SHA"
mkdir -p Sources/SpinLabApp/Inbox/Logic/Parse
echo "// normalizer" > Sources/SpinLabApp/Inbox/Logic/Parse/SampleKeyNormalizer.swift
git add Sources/SpinLabApp/Inbox/Logic/Parse/SampleKeyNormalizer.swift && git commit -q -m "update sample key normalizer"
assert_case "inbox routing logic change triggers guard" 0 "MOCK_TEST_RAN.*\[rule-guard\] PASS" "Skipping guard suites" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="pull_request" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 6e. Registry lookup rule book (moved to Library/Registry/ in B3) -> triggers
git checkout -q -b feat/registry-lookup-change "$BASE_SHA"
mkdir -p Sources/SpinLabApp/Library/Registry
echo "// lookup" > Sources/SpinLabApp/Library/Registry/RegistryLookupRuleBook.swift
git add Sources/SpinLabApp/Library/Registry/RegistryLookupRuleBook.swift && git commit -q -m "update registry lookup rules"
assert_case "registry lookup rule book change triggers guard" 0 "MOCK_TEST_RAN.*\[rule-guard\] PASS" "Skipping guard suites" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="pull_request" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 7. Rule file deletion -> triggers
git checkout -q -b feat/rule-delete "$BASE_SHA"
git rm -q Sources/SpinLabApp/config/workflow.json
git commit -q -m "delete workflow.json"
assert_case "rule file deletion triggers guard" 0 "MOCK_TEST_RAN.*\[rule-guard\] PASS" "Skipping guard suites" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="pull_request" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 8. Rule file rename out of config/ -> triggers
git checkout -q -b feat/rule-rename "$BASE_SHA"
git mv Sources/SpinLabApp/config/workflow.json docs/workflow.json
git commit -q -m "rename workflow.json out of config"
assert_case "rule file rename out of config triggers guard" 0 "MOCK_TEST_RAN.*\[rule-guard\] PASS" "Skipping guard suites" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="pull_request" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 9. Main push (multi-commit, where origin/main == HEAD) -> triggers using previous push SHA
git checkout -q main
echo '{"v":2}' > Sources/SpinLabApp/config/sample_identification.json
git add Sources/SpinLabApp/config/sample_identification.json && git commit -q -m "push commit 1: rule"
echo "more docs" >> docs/note.md
git add docs/note.md && git commit -q -m "push commit 2: docs"
git update-ref refs/remotes/origin/main HEAD
assert_case "main multi-commit push triggers guard even when origin/main == HEAD" 0 "event=push.*MOCK_TEST_RAN.*\[rule-guard\] PASS" "Skipping guard suites" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="push" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 10. Invalid explicit base ref -> fails explicitly (no false green)
assert_case "invalid base ref fails explicitly" 1 "Invalid or unreachable base ref" "Skipping guard suites" \
  env RULE_GUARD_BASE_REF="nonexistent-ref-123" RULE_GUARD_EVENT="pull_request" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 11. Zero-SHA base ref -> runs conservatively
assert_case "zero-SHA base ref runs conservatively" 0 "Base ref is zero/unavailable.*MOCK_TEST_RAN" "Skipping guard suites" \
  env RULE_GUARD_BASE_REF="0000000000000000000000000000000000000000" RULE_GUARD_EVENT="push" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 12. Stale/missing suite reference -> fails explicitly
assert_case "stale suite reference fails explicitly" 1 "Selected suite missing or has zero discoverable tests: V225RulesConfigContractTests" "PASS" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="push" RULE_GUARD_SUITES="V210ImportAndParseTests V225RulesConfigContractTests" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 13. Zero selected suites -> fails explicitly
assert_case "empty suite selection fails explicitly" 1 "No test suites selected" "PASS" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="push" RULE_GUARD_SUITES="" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 14. Test command failure -> fails explicitly
assert_case "test command failure fails explicitly" 1 "MOCK_TEST_FAILED" "PASS" \
  env RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="push" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_fail.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

# 15. Runtime hash report against isolated fixtures (canonical names, match/diff/missing, no raw dir path leak)
cp "$REPO/Sources/SpinLabApp/config/workflow.json" "$RUNTIME_DIR/workflow.json"
echo '{"override":true}' > "$RUNTIME_DIR/sample_identification.json"
# leave other 3 files missing to verify missing warnings
assert_case "runtime hash report uses canonical filenames and hides path" 0 "sample_identification\.json.*\(diff\).*workflow\.json.*\(match\).*Runtime override missing: library_import_rules\.json" "private-user-rules-dir" \
  env RULE_GUARD_RUNTIME_RULES_DIR="$RUNTIME_DIR" RULE_GUARD_BASE_REF="$BASE_SHA" RULE_GUARD_EVENT="push" RULE_GUARD_LIST_CMD="$TMP/mock_list_ok.sh" RULE_GUARD_TEST_CMD="$TMP/mock_test_ok.sh" bash "$REPO/scripts/test_rule_drift_guard.sh"

exit "$fail"
