#!/usr/bin/env bash
# Tests for scripts/check_version_bump.sh using a throwaway git repository.
set -uo pipefail
# Private temporary folder, deleted when this script ends (scripts/test_files.py).
[[ -n "${SPINLAB_TEST_FILES:-}" ]] || exec python3 "$(dirname "$0")/test_files.py" -- bash "$0" "$@"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/check_version_bump.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/spinlab.XXXXXXXX")"
trap 'rm -rf "$TMP"' EXIT
FILE="Sources/SpinLabCore/AppVersion.swift"
# Where the version file lived before it moved into SpinLabCore; the guard must read either on the base.
OLD_FILE="Sources/SpinLabApp/App/AppVersion.swift"

cd "$TMP"
git init -q -b main .
git config user.email t@example.com
git config user.name t
mkdir -p "$(dirname "$OLD_FILE")"
setv() { mkdir -p "$(dirname "$FILE")"; printf 'package enum AppVersion {\n    package static let library = "v%s"\n}\n' "$1" > "$FILE"; }
# Base "main": the version file still at its old path, without access modifiers.
printf 'enum AppVersion {\n    static let library = "v5.19.1"\n}\n' > "$OLD_FILE"
git add -A && git commit -q -m base
# Base "moved": the version file at its current path.
git checkout -q -b moved
git rm -q "$OLD_FILE"
setv 5.19.1
git add -A && git commit -q -m moved
git checkout -q main
BASE=main

fail=0
# expect <name> <0|1> <version> <labels> <body>
expect() {
  local name="$1" want="$2" ver="$3" labels="$4" body="$5" got
  setv "$ver"
  PR_LABELS="$labels" PR_BODY="$body" bash "$SCRIPT" "$BASE" >/dev/null 2>&1
  got=$?
  if [[ "$got" == "$want" ]]; then echo "ok   - $name"; else echo "FAIL - $name (want exit $want, got $got)"; fail=1; fi
}

# PR mode: the version file stays as on the base; the description names the kind of bump.
expect "patch line ok"                        0 5.19.1 "" "Version: patch - fixes a crash"
expect "minor line ok"                        0 5.19.1 "" "Version: minor - new capability"
expect "major line with label ok"             0 5.19.1 "major-approved" "Version: major - publish done"
expect "major line without label rejected"    1 5.19.1 "" "Version: major - publish done"
expect "missing Version line rejected"        1 5.19.1 "" "Fixes a crash"
expect "Version line without reason rejected" 1 5.19.1 "" "Version: patch"
expect "unknown kind rejected"                1 5.19.1 "" "Version: bugfix - fixes a crash"
expect "old vX.Y.Z line rejected"             1 5.19.1 "" "Version: v5.19.2 - fixes a crash"
expect "edited version file rejected"         1 5.19.2 "" "Version: patch - fixes a crash"
expect "edited version file with old line rejected" 1 5.19.2 "" "Version: v5.19.2 - fixes a crash"
expect "no-release ok"                        0 5.19.1 "no-release" "docs only"
expect "no-release with Version line rejected" 1 5.19.1 "no-release" "Version: patch - docs"
expect "no-release with edited version rejected" 1 5.19.2 "no-release" "docs only"
expect "downgrade rejected"                   1 5.18.0 "no-release" "docs only"

BASE=moved
expect "base at current path: patch line ok"  0 5.19.1 "" "Version: patch - fixes a crash"
expect "base at current path: edit rejected"  1 5.19.2 "" "Version: patch - fixes a crash"
BASE=main

# --next mode: the version main moves to after the merge.
# next <name> <want-exit> <want-output> <current> <labels> <body>
next() {
  local name="$1" want="$2" wantout="$3" cur="$4" labels="$5" body="$6" got out
  out="$(PR_LABELS="$labels" PR_BODY="$body" bash "$SCRIPT" --next "$cur" 2>/dev/null)"
  got=$?
  if [[ "$got" == "$want" && "$out" == "$wantout" ]]; then echo "ok   - $name"; else echo "FAIL - $name (want exit $want '$wantout', got $got '$out')"; fail=1; fi
}
next "next patch"                 0 v7.0.17 v7.0.16 "" "Version: patch - fixes a crash"
next "next patch without v"       0 v7.0.17 7.0.16  "" "Version: patch - fixes a crash"
next "next minor resets patch"    0 v7.1.0  v7.0.16 "" "Version: minor - new capability"
next "next major resets both"     0 v8.0.0  v7.3.4  "major-approved" "Version: major - new Library format"
next "next major without label"   1 ""      v7.3.4  "" "Version: major - new Library format"
next "next no-release prints nothing" 0 ""  v7.0.16 "no-release" "docs only"
next "next without line fails"    1 ""      v7.0.16 "" "Fixes a crash"
next "next uses the first Version line" 0 v7.1.0 v7.0.16 "" "$(printf 'Intro\nVersion: minor - new export\nVersion: patch - later line')"
next "next bad current version"   2 ""      v7.0   "" "Version: patch - fixes a crash"

# A base with two version files is ambiguous and must fail rather than guess.
rm -f "$FILE"
git checkout -q -b ambiguous moved
mkdir -p "$(dirname "$OLD_FILE")"
printf 'enum AppVersion {\n    static let library = "v9.0.0"\n}\n' > "$OLD_FILE"
git add -A && git commit -q -m ambiguous
rm -f "$FILE" "$OLD_FILE"
git checkout -q main
BASE=ambiguous
expect "base with two version files rejected" 2 5.19.1 "" "Version: patch - fixes a crash"

# A PR job checks a synthetic merge. The fetched main can move between the
# merge and checkout (e.g. another PR just shipped). Compare the same snapshot.
(
  set -e
  rm -f "$FILE"  # untracked file from the preceding legacy-path fixture
  git checkout -q -b topic moved
  git commit -q --allow-empty -m topic
  git checkout -q -b snapshot moved
  git merge -q --no-ff -m "test merge" topic
  merged="$(git rev-parse HEAD)"
  git checkout -q -b newer moved
  setv 5.19.2
  git commit -qam release
  git update-ref refs/remotes/origin/main HEAD
  git checkout -q --detach "$merged"
  export PR_LABELS="" PR_BODY="Version: patch - fix"
  bash "$SCRIPT" 'HEAD^1'
  setv 5.19.2
  git commit -q --amend -a --no-edit
  if bash "$SCRIPT" 'HEAD^1' >/dev/null 2>&1; then exit 1; else [[ $? == 1 ]]; fi
)
if [[ $? == 0 ]]; then echo "ok   - moving main cannot cause or hide a PR version edit"
else echo "FAIL - moving main"; fail=1; fi

exit "$fail"
