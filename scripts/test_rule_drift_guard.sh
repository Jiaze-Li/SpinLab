#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

DEFAULT_SUITES=(
  "V210ImportAndParseTests"
  "V213InboxClosedLoopTests"
  "V221RoutingExplanationTests"
  "V515RulesBookStateTests"
  "V515RulesBootstrapperMigrationTests"
  "V5115RulesBootstrapperCharacterizationTests"
  "V515RulesPanelStoreTests"
  "V515SharedSubstrateTests"
  "V515FileRoutingSemanticRulesV4Tests"
  "RuleBookSSOTRepairTests"
  "RuleLoaderCacheGenerationTests"
)

resolve_base_ref() {
  if [[ "${RULE_GUARD_BASE_REF+set}" == "set" ]]; then
    echo "$RULE_GUARD_BASE_REF"
    return 0
  fi

  if git rev-parse --verify --quiet "origin/main^{commit}" >/dev/null 2>&1; then
    echo "origin/main"
    return 0
  fi

  if git rev-parse --verify --quiet "HEAD~1^{commit}" >/dev/null 2>&1; then
    echo "HEAD~1"
    return 0
  fi

  echo ""
}

runtime_rule_hash_report() {
  local runtime_dir="${RULE_GUARD_RUNTIME_RULES_DIR:-}"
  if [[ -z "$runtime_dir" ]]; then
    return 0
  fi
  if [[ ! -d "$runtime_dir" ]]; then
    echo "[rule-guard][warn] Runtime rules dir not found"
    return 0
  fi

  echo "[rule-guard] Runtime rules hash report (canonical Rule Book files)"
  local files=(
    "import_filters.json"
    "filename_tokenization.json"
    "sample_identification.json"
    "workflow.json"
    "measuring_condition.json"
    "library_import_rules.json"
  )

  for name in "${files[@]}"; do
    local runtime_file="$runtime_dir/$name"
    if [[ ! -f "$runtime_file" ]]; then
      echo "[rule-guard][warn] Runtime override missing: $name"
      continue
    fi

    local runtime_hash
    runtime_hash="$(shasum -a 256 "$runtime_file" | awk '{print $1}')"
    local repo_file="Sources/SpinLabApp/config/$name"
    if [[ -f "$repo_file" ]]; then
      local repo_hash
      repo_hash="$(shasum -a 256 "$repo_file" | awk '{print $1}')"
      if [[ "$runtime_hash" == "$repo_hash" ]]; then
        echo "[rule-guard] $name runtime=$runtime_hash repo=$repo_hash (match)"
      else
        echo "[rule-guard][warn] $name runtime=$runtime_hash repo=$repo_hash (diff)"
      fi
    else
      echo "[rule-guard][warn] $name runtime=$runtime_hash repo=<missing default>"
    fi
  done
}

is_guard_target() {
  case "$1" in
    Sources/SpinLabApp/config/*|\
    Sources/SpinLabApp/Inbox/Logic/*|\
    Sources/SpinLabDomain/Routing/FilenameRuleSetSchema.swift|\
    Sources/SpinLabDomain/Sidecar/RuleRef.swift|\
    Sources/SpinLabDomain/BuiltInConditionID.swift|\
    Sources/SpinLabApp/Rules/*|\
    Sources/SpinLabApp/Library/Registry/RegistryLookupRuleBook.swift|\
    Sources/SpinLabApp/Rules/Storage/RulesBookSettings.swift|\
    scripts/test_rule_drift_guard.sh|\
    scripts/test_rule_drift_guard_script.sh|\
    .github/workflows/rule-drift-guard.yml|\
    Tests/SpinLabAppTests/Support/RulesTestHarness.swift|\
    Tests/SpinLabAppTests/Support/RulesGlobalStateTrait.swift|\
    Tests/SpinLabAppTests/V210ImportAndParseTests.swift|\
    Tests/SpinLabAppTests/V213InboxClosedLoopTests.swift|\
    Tests/SpinLabAppTests/V221RoutingExplanationTests.swift|\
    Tests/SpinLabAppTests/V515RulesBookStateTests.swift|\
    Tests/SpinLabAppTests/V515RulesBootstrapperMigrationTests.swift|\
    Tests/SpinLabAppTests/V5115RulesBootstrapperCharacterizationTests.swift|\
    Tests/SpinLabAppTests/V515RulesPanelStoreTests.swift|\
    Tests/SpinLabAppTests/V515SharedSubstrateTests.swift|\
    Tests/SpinLabAppTests/V515FileRoutingSemanticRulesV4Tests.swift|\
    Tests/SpinLabAppTests/RuleBookSSOTRepairTests.swift|\
    Tests/SpinLabAppTests/RuleLoaderCacheGenerationTests.swift)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

load_selected_suites() {
  if [[ "${RULE_GUARD_SUITES+set}" == "set" ]]; then
    read -r -a SELECTED_SUITES <<< "${RULE_GUARD_SUITES//,/ }"
  else
    SELECTED_SUITES=("${DEFAULT_SUITES[@]}")
  fi

  if [[ "${#SELECTED_SUITES[@]}" -eq 0 ]]; then
    echo "[rule-guard][error] No test suites selected." >&2
    exit 1
  fi
}

validate_selected_suites() {
  local discovered_tests
  if [[ -n "${RULE_GUARD_LIST_CMD:-}" ]]; then
    discovered_tests="$($RULE_GUARD_LIST_CMD)"
  else
    discovered_tests="$(swift test list)"
  fi

  local missing=0
  for suite in "${SELECTED_SUITES[@]}"; do
    if ! grep -Eq "(^|\.)${suite}/" <<< "$discovered_tests"; then
      echo "[rule-guard][error] Selected suite missing or has zero discoverable tests: $suite" >&2
      missing=1
    fi
  done

  if [[ "$missing" -ne 0 ]]; then
    exit 1
  fi
}

BASE_REF="$(resolve_base_ref)"
runtime_rule_hash_report

SHOULD_RUN=0
if [[ -z "$BASE_REF" ]]; then
  echo "[rule-guard] Base ref not found. Running guard suites in safe mode."
  SHOULD_RUN=1
elif [[ "$BASE_REF" =~ ^0+$ ]]; then
  echo "[rule-guard] Base ref is zero/unavailable ($BASE_REF). Running guard suites in safe mode."
  SHOULD_RUN=1
else
  if ! git rev-parse --verify --quiet "${BASE_REF}^{commit}" >/dev/null 2>&1; then
    echo "[rule-guard][error] Invalid or unreachable base ref: $BASE_REF" >&2
    exit 1
  fi

  EVENT_NAME="${RULE_GUARD_EVENT:-pull_request}"
  echo "[rule-guard] Comparing changes against: $BASE_REF (event=$EVENT_NAME)"

  if [[ "$EVENT_NAME" == "push" ]]; then
    CHANGED_FILES="$(git diff --no-renames --name-only "$BASE_REF" HEAD)"
  else
    if ! git merge-base "$BASE_REF" HEAD >/dev/null 2>&1; then
      echo "[rule-guard][error] No merge base between $BASE_REF and HEAD." >&2
      exit 1
    fi
    CHANGED_FILES="$(git diff --no-renames --name-only "$BASE_REF...HEAD")"
  fi

  while IFS= read -r path; do
    [[ -z "$path" ]] && continue
    if is_guard_target "$path"; then
      SHOULD_RUN=1
      break
    fi
  done <<< "$CHANGED_FILES"

  if [[ "$SHOULD_RUN" -eq 0 ]]; then
    echo "[rule-guard] No rule-critical files changed against $BASE_REF. Skipping guard suites."
    exit 0
  fi
fi

load_selected_suites
echo "[rule-guard] Rule-critical changes detected. Validating ${#SELECTED_SUITES[@]} selected suite(s)..."
validate_selected_suites

FILTER_ARGS=()
for suite in "${SELECTED_SUITES[@]}"; do
  FILTER_ARGS+=(--filter "$suite")
done

echo "[rule-guard] Running rule drift guard suites..."
if [[ -n "${RULE_GUARD_TEST_CMD:-}" ]]; then
  $RULE_GUARD_TEST_CMD "${FILTER_ARGS[@]}"
else
  swift test --skip-build "${FILTER_ARGS[@]}"
fi

echo "[rule-guard] PASS"
