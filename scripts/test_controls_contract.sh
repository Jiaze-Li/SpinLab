#!/usr/bin/env bash
# Controls Contract guard self-test: the guard must ACCEPT compliant samples and REJECT every
# deliberate violation (specs/06_WORKBENCH_CONTROLS_UI.md I4/I7). Real parse-tree scans + real
# compiler typechecks of the Specific API; no text grep decides a verdict.
set -uo pipefail
# Private temporary folder, deleted when this script ends (scripts/test_files.py).
[[ -n "${SPINLAB_TEST_FILES:-}" ]] || exec python3 "$(dirname "$0")/test_files.py" -- bash "$0" "$@"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
FIX="$ROOT_DIR/scripts/tests/controls_contract_fixtures"
fail=0

expect() { # <ok|reject> <fixture-name> <expected-rule-or-empty>
  local want="$1" name="$2" rule="${3:-}" out rc
  out="$(python3 -I "$ROOT_DIR/scripts/controls_contract_ast.py" --root "$FIX/ast/$name" 2>&1)"; rc=$?
  if [[ "$want" == ok ]]; then
    [[ $rc -eq 0 ]] && echo "[ok]     accepted  $name" || { echo "[FAIL]   should accept $name"; echo "$out"; fail=1; }
  elif [[ "$want" == tool_error ]]; then
    [[ $rc -eq 2 && "$out" == *"controls-contract: tool error:"* ]] && echo "[ok]     tool error $name" || { echo "[FAIL]   should report tool error for $name (rc=$rc)"; echo "$out"; fail=1; }
  else
    if [[ $rc -eq 1 && ( -z "$rule" || "$out" == *"VIOLATION $rule "* ) ]]; then
      echo "[ok]     rejected  $name ($rule)"
    else
      echo "[FAIL]   should reject $name with $rule (rc=$rc)"; echo "$out"; fail=1
    fi
  fi
}

expect ok     ok_new_workflow
expect ok     ok_leaf_internal_stack
expect ok     ok_comments_and_strings_ignored
expect reject bypass_legacy_initializer   uses-legacy-path
expect reject missing_surface             bypasses-surface
expect reject rebuilds_plot_controls      rebuilds-common-or-plot
expect reject shared_depends_on_workflow  shared-depends-on-workflow
expect reject specific_sets_layout_policy specific-sets-layout-policy
expect reject shared_field_primitive_depends_on_workflow shared-depends-on-workflow
expect reject duplicate_common            duplicate-common
expect reject own_left_column             bypasses-surface
expect reject legacy_dir_escape           uses-legacy-component
expect reject shared_literal_text_style   controls-literal-text-style
expect tool_error parse_error

# A compiler that reports success without producing an AST must also fail closed.
FAKE_SWIFTC_DIR="$(mktemp -d "${TMPDIR:-/tmp}/spinlab.XXXXXXXX")"
trap 'rm -rf "$FAKE_SWIFTC_DIR"' EXIT
printf '#!/bin/sh\nexit 0\n' > "$FAKE_SWIFTC_DIR/swiftc"
chmod +x "$FAKE_SWIFTC_DIR/swiftc"
out="$(PATH="$FAKE_SWIFTC_DIR:$PATH" python3 -I "$ROOT_DIR/scripts/controls_contract_ast.py" --root "$FIX/ast/ok_new_workflow" 2>&1)"; rc=$?
if [[ $rc -eq 2 && "$out" == *"controls-contract: tool error:"* ]]; then
  echo "[ok]     tool error empty-swiftc-output"
else
  echo "[FAIL]   empty swiftc output must report tool error (rc=$rc)"; echo "$out"; fail=1
fi

# Exercise every forbidden identifier, including the shared layout helpers.
for identifier in GeometryReader ViewThatFits onGeometryChange containerRelativeFrame Layout AnyLayout \
    WeightedRowLayout FlowLayout WorkbenchControlFlow WorkbenchControlRow WorkbenchControlGroup; do
  printf 'struct Input: WorkbenchLeafInput { var body: some View { %s() } }\n' "$identifier" > "$FAKE_SWIFTC_DIR/Input.swift"
  out="$(python3 -I "$ROOT_DIR/scripts/controls_contract_ast.py" --root "$FAKE_SWIFTC_DIR" 2>&1)"; rc=$?
  if [[ $rc -ne 1 || "$out" != *"VIOLATION specific-sets-layout-policy Input.swift: $identifier"* ]]; then
    echo "[FAIL]   must reject $identifier (rc=$rc)"; echo "$out"; fail=1
  fi
done

# I4a: typing of the Specific API, checked by the real Swift compiler on the self-contained
# API files (Specific content + shared layout + style tokens).
API="$ROOT_DIR/Sources/SpinLabApp"
API_FILES=(
  "$API/Workbench/Plot/ControlsSurface/WorkbenchSpecificContent.swift"
  "$API/Workbench/Plot/ControlsSurface/WorkbenchControlLayout.swift"
  "$API/Workbench/Plot/ControlsSurface/WorkbenchContentFitMenu.swift"
  "$API/Shared/UI/AppSpacing.swift" "$API/Shared/UI/AppFontScale.swift" "$API/Shared/UI/WorkbenchUIStyle.swift"
)
# A moved or missing API file must fail loudly: otherwise every "must be rejected" case below would
# pass on the missing-file error instead of the type error it is meant to prove.
for f in "${API_FILES[@]}"; do
  [[ -f "$f" ]] || { echo "[FAIL]   typecheck API file missing: $f"; exit 1; }
done
tc() { swiftc -typecheck -module-name ControlsContractProbe "${API_FILES[@]}" "$1" 2>&1; }
if out="$(tc "$FIX/typecheck/ok_typed_specific.swift")"; then echo "[ok]     compiles  ok_typed_specific"
else echo "[FAIL]   ok_typed_specific should compile"; echo "$out"; fail=1; fi
for bad in bad_arbitrary_view_as_input bad_view_as_group bad_stack_as_row bad_anyview_input; do
  if out="$(tc "$FIX/typecheck/$bad.swift")"; then echo "[FAIL]   $bad compiled but must be rejected"; fail=1
  elif [[ "$out" == *"error opening input file"* ]]; then echo "[FAIL]   $bad failed on a missing input file, not a type error"; echo "$out"; fail=1
  elif [[ "$out" == *"error:"* ]]; then echo "[ok]     rejected  $bad (compiler error)"
  else echo "[FAIL]   $bad failed without a compiler diagnostic"; echo "$out"; fail=1; fi
done

# The real tree is checked by check_controls_contract.sh itself; this script only tests the guard.

[[ $fail -eq 0 ]] && echo "[controls-contract] self-test OK" || { echo "[controls-contract] self-test FAILED"; exit 1; }
