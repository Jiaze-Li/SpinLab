#!/usr/bin/env bash
# Isolated real-Git regression tests; never change the developer's installed hook.
set -euo pipefail
# Private temporary folder, deleted when this script ends (scripts/test_files.py).
[[ -n "${SPINLAB_TEST_FILES:-}" ]] || exec python3 "$(dirname "$0")/test_files.py" -- bash "$0" "$@"
SOURCE_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/spinlab.XXXXXXXX")"
trap 'rm -rf "$ROOT"' EXIT
REPO="$ROOT/repo"
WORKTREE="$ROOT/linked"
mkdir -p "$REPO" "$ROOT/runtime-tmp"
export TMPDIR="$ROOT/runtime-tmp"
# Isolate fixture Git settings from the developer or runner.
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "$REPO"
git init -q -b main
git config user.name "SpinLab hook test"
git config user.email "hook-test@example.invalid"
git config commit.gpgsign false
mkdir -p scripts Sources/SpinLabApp/Workbench/Shell Sources/SpinLabApp/Workbench/Workflows
cp "$SOURCE_ROOT/scripts/install_git_hooks.sh" scripts/
src=Sources/SpinLabApp/Workbench/Shell
printf 'let existing = 1\n' > "$src/Existing.swift"
wf=Sources/SpinLabApp/Workbench/Workflows/Existing
mkdir -p "$wf"
printf 'let workflow = 1\n' > "$wf/ExistingWorkflow.swift"
git add .
git commit -qm fixture
hook="$(git rev-parse --git-path hooks/pre-commit)"
installer="$REPO/scripts/install_git_hooks.sh"
expect_failure() {
    if "$@"; then
        echo "Expected failure: $*" >&2
        exit 1
    fi
}

# Fresh install, read-only --check, idempotent reinstall.
expect_failure bash "$installer" --check
test ! -e "$hook"
bash "$installer"
bash "$installer" --check
cp "$hook" "$ROOT/current-hook"
bash "$installer"
cmp "$ROOT/current-hook" "$hook"

# The older managed block must be replaced, while other hook code is untouched.
cat > "$hook" <<'OLD'
#!/bin/sh
# foreign hook prefix
printf 'foreign hook ran\n'
# spinlab-architecture-coverage:start
mkdir -p tmp
echo old >> tmp/architecture-coverage-hook.log
# spinlab-architecture-coverage:end
# foreign hook suffix
:
OLD
chmod 750 "$hook"
cp "$hook" "$ROOT/old-hook"
expect_failure bash "$installer" --check
cmp "$ROOT/old-hook" "$hook"
bash "$installer"
bash "$installer" --check
test "$(grep -c '^# spinlab-architecture-coverage:start$' "$hook")" -eq 1
test "$(grep -c '^# spinlab-architecture-coverage:end$' "$hook")" -eq 1
grep -Fxq '# foreign hook prefix' "$hook"
grep -Fxq '# foreign hook suffix' "$hook"
grep -Fxq "printf 'foreign hook ran\\n'" "$hook"
if grep -Fq 'architecture-coverage-hook.log' "$hook"; then exit 1; fi
python3 - "$hook" <<'PY'
import os, stat, sys
assert stat.S_IMODE(os.stat(sys.argv[1]).st_mode) == 0o750
PY
cp "$hook" "$ROOT/upgraded-hook"
bash "$installer"
cmp "$ROOT/upgraded-hook" "$hook"

# A linked worktree uses the same installed hook. Without an architecture check in the
# checkout, structural and ordinary Swift changes pass and leave nothing behind.
git worktree add -qb feature "$WORKTREE"
cd "$WORKTREE"
bash scripts/install_git_hooks.sh --check
printf 'let added = 2\n' > "$src/Added.swift"
git add "$src/Added.swift"
git commit -qm 'new Swift file'
git mv "$src/Added.swift" "$src/Renamed.swift"
git commit -qm 'renamed Swift file'
printf 'let added = 3\n' > "$src/Renamed.swift"
git add "$src/Renamed.swift"
git commit -qm 'ordinary source modification'
test ! -e tmp
test -z "$(find "$TMPDIR" -mindepth 1 -print -quit)"

# The architecture check runs on the staged snapshot, also for a plain modification
# that adds a dependency pointing upwards.
cp "$SOURCE_ROOT/scripts/check_architecture.py" scripts/
cat > scripts/architecture_rules.json <<'JSON'
{"governance_deadline": "2099-12-31", "governance_complete": false, "source_root": "Sources",
 "layers": [
  {"name": "Shell", "rank": 0, "roots": ["Sources/SpinLabApp/Workbench/Shell"], "subdirs": [""]},
  {"name": "Flows", "rank": 1, "roots": ["Sources/SpinLabApp/Workbench/Workflows"], "subdirs": ["Existing"]}],
 "workflows": [], "workflow_named_layers": [], "workflow_name_exempt_dirs": [], "forbidden_dir_names": [],
 "modules": [], "required_check": "Architecture", "exceptions": []}
JSON
printf '{"reverse_dependencies": []}\n' > scripts/architecture_baseline.json
printf 'struct Existing {}\n' > "$src/Existing.swift"
printf 'struct ExistingWorkflow { let base: Existing }\n' > "$wf/ExistingWorkflow.swift"
git add scripts "$src/Existing.swift" "$wf/ExistingWorkflow.swift"
git commit -qm 'architecture rules'
printf 'struct Existing { let flow: ExistingWorkflow? }\n' > "$src/Existing.swift"
git add "$src/Existing.swift"
# An unstaged fix in the working tree cannot make the staged violation pass.
printf 'struct Existing {}\n' > "$src/Existing.swift"
expect_failure git commit -qm 'upward dependency'
test -z "$(find "$TMPDIR" -mindepth 1 -print -quit)"
git restore --staged --worktree "$src/Existing.swift"

# Malformed markers or foreign non-shell hooks are never overwritten.
cd "$REPO"
printf '%s\n' '# spinlab-architecture-coverage:start' >> "$hook"
cp "$hook" "$ROOT/malformed"
expect_failure bash "$installer"
cmp "$ROOT/malformed" "$hook"
printf '#!/usr/bin/env python3\nprint("foreign")\n' > "$hook"
cp "$hook" "$ROOT/foreign"
expect_failure bash "$installer"
cmp "$ROOT/foreign" "$hook"
rm "$hook"
ln -s "$ROOT/foreign" "$hook"
expect_failure bash "$installer"
test -L "$hook"
printf '#!/usr/bin/env python3\nprint("foreign")\n' | cmp - "$ROOT/foreign"

echo "PASS: install, stale upgrade, foreign hook preservation, linked-worktree staged validation, architecture check on staged snapshot, no residue, refusal cases"
