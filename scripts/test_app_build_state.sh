#!/usr/bin/env bash
# Tests for scripts/app_build_state.sh and its use by the build and closeout scripts, in a
# throwaway repository with a stub `swift`. Never touches /Applications or the user Library.
# --closeout runs just the portable, Git-only cases. The default also runs macOS builds.
set -uo pipefail
# Private temporary folder, deleted when this script ends (scripts/test_files.py).
[[ -n "${SPINLAB_TEST_FILES:-}" ]] || exec python3 "$(dirname "$0")/test_files.py" -- bash "$0" "$@"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/spinlab.XXXXXXXX")"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export SPINLAB_APP_BUNDLE_PATH="$TMP/apps/SpinLab.app"
unset SPINLAB_FORCE_INSTALL SPINLAB_APP_NAME SPINLAB_APP_VERSION
mkdir -p "$HOME" "$TMP/apps" "$TMP/bin" "$TMP/products"

cat > "$TMP/bin/swift" <<EOF
#!/bin/sh
case "\$*" in
  --version) echo "stub swift \${STUB_TOOLCHAIN:-1}" ;;
  *--show-bin-path*) echo "$TMP/products" ;;
esac
EOF
chmod +x "$TMP/bin/swift"
cp /usr/bin/true "$TMP/products/SpinLabApp"
mkdir -p "$TMP/products/SpinLab_SpinLabApp.bundle" && echo r > "$TMP/products/SpinLab_SpinLabApp.bundle/r"
export PATH="$TMP/bin:$PATH"

git init -q --bare -b main "$TMP/origin.git"
git clone -q "$TMP/origin.git" "$TMP/repo" 2>/dev/null
cd "$TMP/repo"
git checkout -q -b main 2>/dev/null
mkdir -p Sources/SpinLabCore Sources/SpinLabApp/config Resources/WebLibraryTemplate \
  scripts/tests scripts/web_library_export docs Tests
cp "$ROOT"/scripts/{app_build_state,build_desktop_app,check_required_actions,finalize_agent_change,sign_app_bundle}.sh scripts/
mkdir -p scripts/gui_validation && cp "$ROOT"/scripts/gui_validation/build_test_bundle.sh scripts/gui_validation/
setv() { printf 'package enum AppVersion {\n    package static let library = "v%s"\n}\n' "$1" > Sources/SpinLabCore/AppVersion.swift; }
setv 6.1.0
echo 'package' > Package.swift
echo icon > Resources/AppIcon.icns
for f in publish_web_library.sh export_static_library.py validate_web_library.py check_web_library_page.py \
  check_web_library_changes.py publish_research_topics.py verify_research_page.mjs start_chrome.mjs tests/web_library_compare_harness.js web_library_export/common.py; do echo x > "scripts/$f"; done
echo '{}' > Sources/SpinLabApp/config/new_sample_form_schema.json
echo page > Resources/WebLibraryTemplate/index.html
save() { git add -A && git commit -qm "$1"; }
save base
git push -q origin main

fail=0
ok() { echo "ok   - $1"; }
bad() { echo "FAIL - $1"; echo "$2" | sed 's/^/       /'; fail=1; }
# needs <name> <yes|no>
needs() {
  local out; out="$(scripts/app_build_state.sh needs-build "$SPINLAB_APP_BUNDLE_PATH" 2>&1)"
  [[ "$out" == "$2:"* ]] && ok "$1" || bad "$1 (want $2)" "$out"
}
# guard <name> <allow|refuse> [expected text]
guard() {
  local out got=allow
  out="$(scripts/app_build_state.sh guard-install "$SPINLAB_APP_BUNDLE_PATH" 2>&1)" || got=refuse
  [[ "$got" == "$2" && "$out" == *"${3:-}"* ]] && ok "$1" || bad "$1 (want $2 ${3:-})" "$out"
}
build() { scripts/build_desktop_app.sh release > "$TMP/build.log" 2>&1; }
app_commit() { /usr/libexec/PlistBuddy -c 'Print :SpinLabSourceCommit' "$SPINLAB_APP_BUNDLE_PATH/Contents/Info.plist"; }

# No installed app or macOS tools. Use a separate clone so these branches and the
# intentionally broken index cannot affect the install/rollback fixtures below.
(
  set -e
  git clone -q "$TMP/origin.git" "$TMP/closeout"
  cd "$TMP/closeout"
  unset SPINLAB_CHECK_UNUSED_CODE
  check() { # name, expected status, required output, optional command
    local out status=0
    out="$("${4:-scripts/check_required_actions.sh}" 2>&1)" || status=$?
    if [[ "$status" != "$2" || "$out" != *"$3"* || "$out" == *"Pending for Jack: install the app"* ]]; then
      bad "$1 (wanted status $2 and '$3', got $status)" "$out"
      exit 1
    fi
    ok "$1"
  }
  isolated="Required: ./scripts/build_desktop_app.sh debug (isolated build only"
  check "clean main reports missing installation" 0 "App missing: owner setup required"
  echo note > note.md; save ahead
  check "main ahead of origin cannot waive install" 0 "App missing: owner setup required"
  git checkout -q -b no-inputs
  mkdir -p docs Tests .github/workflows
  echo note > docs/note.md; save docs
  check "docs without an installed app" 0 "Real app: not required"
  echo test > Tests/Test.swift; echo ci > .github/workflows/ci.yml; save tests-and-ci
  finalize=scripts/finalize_agent_change.sh
  check "tests and CI also finalize without an app" 0 "No rebuild or publish required" "$finalize"
  mkdir -p "$HOME/Desktop/SpinLab.app"
  check "Desktop shadow still blocks finalization" 1 "Error: remove" "$finalize"
  rmdir "$HOME/Desktop/SpinLab.app"
  # Exercise a non-bundle input with Periphery deliberately absent on any host.
  mkdir "$TMP/minimal"
  for tool in bash dirname git awk; do ln -s "$(command -v "$tool")" "$TMP/minimal/$tool"; done
  echo '{}' > scripts/unused_code_baseline.json
  PATH="$TMP/minimal" PERIPHERY= check "unused-code gate still applies" 2 "periphery not found"
  PATH="$TMP/minimal" PERIPHERY= check "finalizer propagates the unused-code failure" 2 "periphery not found" "$finalize"
  rm scripts/unused_code_baseline.json
  mv Resources/AppIcon.icns icon
  check "missing icon still blocks" 1 "AppIcon.icns is missing"
  mv icon Resources/AppIcon.icns
  echo new > Resources/WebLibraryTemplate/new.js
  check "untracked bundle input" 0 "$isolated"
  # An installed app that something wrote into. The stub stands for codesign, which only macOS has.
  mkdir -p "$SPINLAB_APP_BUNDLE_PATH"
  printf '%s\n' '#!/bin/sh' 'echo "file added: x/__pycache__/y.pyc" >&2' 'exit 1' > "$TMP/bin/codesign"
  chmod +x "$TMP/bin/codesign"
  check "a broken app signature stops an app branch and names the file" 1 "App signature: broken: file added: x/__pycache__/y.pyc"
  mv Resources/WebLibraryTemplate/new.js new.js
  check "a branch without app changes only reports it" 0 "App signature: broken"
  git stash -q -u && git checkout -q main
  check "main flags signature damage for Jack" 0 "Signature repair required"
  git checkout -q no-inputs && git stash pop -q
  mv new.js Resources/WebLibraryTemplate/new.js
  rm "$TMP/bin/codesign"
  rmdir "$SPINLAB_APP_BUNDLE_PATH"
  check "web publication is left to Jack" 0 "Pending for Jack: publish the web library from the installed app"
  # Exercise the real build directive and its failure without invoking macOS tools.
  printf '%s\n' '#!/bin/sh' 'echo "build $1"' 'exit 42' > scripts/build_desktop_app.sh
  check "web changes still invoke the isolated build" 42 "build debug" "$finalize"
  git checkout -q -- scripts/build_desktop_app.sh

  # Today both web triggers also affect the bundle. Vary just that decision
  # to test the finalizer if the two sets of inputs ever diverge.
  printf '%s\n' '#!/bin/sh' 'echo "no: branch-unaffected"' > scripts/app_build_state.sh
  printf '%s\n' '#!/bin/sh' 'touch "$HOME/publish-attempted"' > scripts/publish_web_library.sh
  chmod +x scripts/publish_web_library.sh
  check "pending publication is reported and attempted by nobody" 0 "Web publication pending" "$finalize"
  rm Resources/WebLibraryTemplate/new.js
  check "recommended publication remains advisory" 0 "Recommended for Jack: publish the web library" "$finalize"
  [[ ! -e "$HOME/publish-attempted" ]] || { echo "FAIL - finalizer attempted publication"; exit 1; }
  git checkout -q -- scripts/app_build_state.sh scripts/publish_web_library.sh
  echo 'echo "Required: another action"' >> scripts/check_required_actions.sh
  check "unknown required action blocks unaffected closeout" 1 "complete the required actions" "$finalize"
  git checkout -q -- scripts/check_required_actions.sh
  echo change >> scripts/background_intake.sh
  git add scripts/background_intake.sh
  check "staged bundle input" 0 "$isolated"
  git commit -qm packaging
  rm scripts/background_intake.sh
  check "local deletion cannot hide committed input" 0 "$isolated"
  git checkout -q -- scripts/background_intake.sh
  check "committed input" 0 "$isolated"
  git checkout -q HEAD~1 --detach
  check "detached docs commit is not a development branch" 0 "App missing: owner setup required"
  git checkout -q -b uncertain
  echo dirty >> scripts/publish_web_library.sh
  check "unstaged bundle input" 0 "$isolated"
  git checkout -q -- scripts/publish_web_library.sh
  git mv scripts/publish_research_topics.py docs/moved.py
  check "rename out of bundle inputs" 0 "$isolated"
  git mv docs/moved.py scripts/publish_research_topics.py
  echo corrupt > "$TMP/bad-index"
  GIT_INDEX_FILE="$TMP/bad-index" check "unreadable index" 0 "$isolated"
  git update-ref refs/remotes/origin/main "$(git commit-tree HEAD^{tree} -m unrelated)"
  check "no common merge base" 0 "$isolated"
  git update-ref -d refs/remotes/origin/main
  git branch -D main >/dev/null
  check "unknown main" 0 "$isolated"
)
status=$?
if [[ "$status" != 0 || "${1:-}" == --closeout ]]; then exit "$status"; fi

git checkout -q -b feature-a
echo 'let a = 1' > Sources/SpinLabApp/A.swift; save a
needs "app change, nothing installed" yes
build && ok "first install" || bad "first install" "$(cat "$TMP/build.log")"
[[ "$(app_commit)" == "$(git rev-parse HEAD)" ]] && ok "build records its source commit" || bad "build records its source commit" "$(app_commit)"
needs "same inputs" no
STUB_TOOLCHAIN=2 needs "toolchain changed" yes
echo 'let a = 2' > Sources/SpinLabApp/A.swift
needs "uncommitted app change" yes
git checkout -q Sources/SpinLabApp/A.swift
echo untracked > Resources/WebLibraryTemplate/new.js
needs "untracked packaged resource" yes
rm Resources/WebLibraryTemplate/new.js
echo y >> scripts/publish_web_library.sh
needs "packaging script change" yes
git checkout -q scripts/publish_web_library.sh
mkdir -p docs Tests; echo d > docs/note.md; echo t > Tests/t.swift; save docs-on-a
needs "docs and tests on top of an installed change" no

git checkout -q -b docs-only main
mkdir -p docs Tests; echo d > docs/other.md; echo t > Tests/u.swift; save docs
needs "docs and tests branch while another branch's app is installed" no
out="$(scripts/check_required_actions.sh 2>&1)"
[[ "$out" == *"No rebuild or publish required"* && "$out" != *"Required: ./scripts/build"* ]] \
  && ok "closeout asks nothing of a docs branch" || bad "closeout asks nothing of a docs branch" "$out"

git checkout -q -b feature-b main
echo 'let b = 1' > Sources/SpinLabApp/B.swift; save b
out="$(scripts/check_required_actions.sh 2>&1)"
[[ "$out" == *"Required: ./scripts/build_desktop_app.sh debug"* ]] \
  && ok "closeout requires a build for an app change" || bad "closeout requires a build for an app change" "$out"
guard "independent branch holding the latest main" allow "branch feature-a"

git checkout -q feature-a
git checkout -q HEAD~2 2>/dev/null
guard "older state of the installed source" refuse "older state"
git checkout -q feature-a

# Squash-merge feature-a into main; feature-b now lacks it.
git checkout -q main
git merge -q --squash feature-a >/dev/null; save "a (squashed)"; git push -q origin main
git update-ref refs/remotes/origin/main HEAD~1   # this clone has not fetched the merge yet
git checkout -q feature-b
guard "branch missing a squash-merged feature" refuse "lacks the latest main"
before="$(app_commit)"
if build; then bad "build refuses to overwrite" "$(cat "$TMP/build.log")"; else
  [[ "$(app_commit)" == "$before" ]] && ok "refused build leaves the app alone" || bad "refused build leaves the app alone" "$(app_commit)"; fi
git merge -q --no-edit main >/dev/null
guard "same branch after updating from main" allow
git checkout -q main
guard "main after a squash merge replaces the merged branch's app" allow
build || bad "install main" "$(cat "$TMP/build.log")"
git fetch -q origin
needs "main whose installed app is its own build" no
echo 'let m = 1' > Sources/SpinLabApp/M.swift; save m; git push -q origin main; git fetch -q origin
needs "main right after merging an app change, older app installed" yes
out="$(scripts/check_required_actions.sh 2>&1)"
[[ "$out" == *"Release installation: owner-managed updater"* && "$out" != *"Required: ./scripts/build"* ]] \
  && ok "closeout on main defers merged changes to the updater" || bad "closeout on main defers merged changes to the updater" "$out"
git reset -q --hard HEAD~1; git push -q -f origin main 2>/dev/null; git fetch -q origin
git checkout -q feature-a
guard "squash-merged branch cannot replace the main build" refuse "lacks the latest main"
SPINLAB_FORCE_INSTALL=1 guard "explicit override" allow "without checks"

git checkout -q main
git remote set-url origin "$TMP/missing.git"
git checkout -q -b offline HEAD~1; mkdir -p docs; echo o > docs/o.md; save offline
guard "main cannot be fetched" refuse "could not be fetched"
git remote set-url origin "$TMP/origin.git"
git checkout -q main

plist="$SPINLAB_APP_BUNDLE_PATH/Contents/Info.plist"
pb() { /usr/libexec/PlistBuddy -c "$1" "$plist"; }
pb 'Set :SpinLabSourceCommit 0000000000000000000000000000000000000000'
guard "unknown source commit" refuse "is unknown here"
echo 'let c = 1' > Sources/SpinLabApp/C.swift
needs "record altered after signing" yes
pb 'Delete :SpinLabSourceCommit'; pb 'Delete :SpinLabInputDigest'
needs "no build record" yes
guard "unrecorded app of the same version" allow
pb 'Set :CFBundleShortVersionString v6.2.0'
guard "unrecorded app with a higher version" refuse "is newer"
pb 'Set :CFBundleShortVersionString v7.0.0'
pb "Add :SpinLabSourceCommit string $(git rev-parse HEAD)"
guard "higher major version" refuse "higher major"
rm Sources/SpinLabApp/C.swift

# Builds made with uncommitted changes: the commit alone does not describe them.
rm -rf "$SPINLAB_APP_BUNDLE_PATH"
git checkout -q -b dirty main
record() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
build || bad "clean build" "$(cat "$TMP/build.log")"
[[ "$(record SpinLabSourceClean)" == yes ]] && ok "committed source is recorded as clean" || bad "committed source is recorded as clean" "$(record SpinLabSourceClean)"
echo 'let w = 1' > Sources/SpinLabApp/W.swift
build || bad "build with uncommitted work" "$(cat "$TMP/build.log")"
[[ "$(record SpinLabSourceClean)" == no ]] && ok "uncommitted source is recorded as not clean" || bad "uncommitted source is recorded as not clean" "$(record SpinLabSourceClean)"
echo 'let w = 2' > Sources/SpinLabApp/W.swift
guard "same branch and worktree rebuilds over its own uncommitted build" allow
git worktree add -q -b elsewhere "$TMP/elsewhere" HEAD
out="$(cd "$TMP/elsewhere" && scripts/app_build_state.sh guard-install "$SPINLAB_APP_BUNDLE_PATH" 2>&1)" \
  && bad "another worktree holding the same commit is refused" "$out" \
  || { [[ "$out" == *"uncommitted changes"* ]] && ok "another worktree holding the same commit is refused" || bad "another worktree holding the same commit is refused" "$out"; }
echo 'let w = 1' > "$TMP/elsewhere/Sources/SpinLabApp/W.swift"
out="$(cd "$TMP/elsewhere" && scripts/app_build_state.sh guard-install "$SPINLAB_APP_BUNDLE_PATH" 2>&1)" \
  && ok "identical inputs may replace an uncommitted build" || bad "identical inputs may replace an uncommitted build" "$out"
echo 'let w = 1' > Sources/SpinLabApp/W.swift
git checkout -q -b switched
guard "same worktree on another branch with identical inputs" allow
echo 'let w = 3' > Sources/SpinLabApp/W.swift
guard "same worktree on another branch is refused" refuse "uncommitted changes"
git checkout -q dirty
echo 'let w = 1' > Sources/SpinLabApp/W.swift; save w
needs "uncommitted build whose inputs are now committed" yes
build || bad "record committed source" "$(cat "$TMP/build.log")"
[[ "$(record SpinLabSourceClean)" == yes ]] && ok "rebuild records the committed source" || bad "rebuild records the committed source" "$(record SpinLabSourceClean)"
needs "committed build is up to date" no
/usr/libexec/PlistBuddy -c 'Delete :SpinLabSourceClean' "$plist"
echo 'let w = 4' > Sources/SpinLabApp/W.swift
git checkout -q -b unmarked
guard "record that does not say it was clean is not trusted" refuse "uncommitted changes"
git checkout -q -- Sources/SpinLabApp/W.swift

# A PR worktree's closeout build, installed, then the PR is merged and the worktree removed (#522, #566).
git checkout -q -f main; git clean -fdq
wt_build() { # <branch> <dirname>: build in a new worktree with an uncommitted change, leave it installed
  rm -rf "$SPINLAB_APP_BUNDLE_PATH"
  git worktree add -q -b "$1" "$TMP/$2" main
  (cd "$TMP/$2" && echo "let $1 = 1" > "Sources/SpinLabApp/${1//-/_}.swift" && git add -A && git commit -qm "$1" \
    && echo 'let dirty = 1' > Sources/SpinLabApp/Dirty.swift && scripts/build_desktop_app.sh release > "$TMP/build.log" 2>&1) \
    || bad "worktree build $1" "$(cat "$TMP/build.log")"
}
wt_gone() { git worktree remove --force "$TMP/$1"; }
main_guard() { git checkout -q main; guard "$@"; }

wt_build prm wt-merge-commit
guard_wt() { out="$(cd "$TMP/$1" && scripts/app_build_state.sh guard-install "$SPINLAB_APP_BUNDLE_PATH" 2>&1)" && got=allow || got=refuse; [[ "$got" == "$2" && "$out" == *"$3"* ]] && ok "$4" || bad "$4 (want $2 $3)" "$out"; }
git merge -q --no-ff -m "merge prm" prm; git push -q origin main; git fetch -q origin
main_guard "merged but worktree still there (dirty) is refused" refuse "uncommitted changes"
wt_gone wt-merge-commit
main_guard "merge-committed PR with its worktree removed may be replaced from main" allow "worktree of the installed app is gone"

wt_build prs wt-squash
git checkout -q main; git merge -q --squash prs >/dev/null; save "prs squashed"; git push -q origin main; git fetch -q origin
wt_gone wt-squash
main_guard "squash-merged PR with its worktree removed may be replaced from main" allow "worktree of the installed app is gone"

wt_build pru wt-unmerged
wt_gone wt-unmerged
main_guard "unmerged PR with its worktree removed is still refused" refuse "uncommitted changes"
echo changed >> Sources/SpinLabApp/prm.swift; save "later change to what prm added"
wt_build prl wt-later
git checkout -q main
pb2() { /usr/libexec/PlistBuddy -c "$1" "$plist"; }
pb2 'Set :SpinLabSourceWorktree /nonexistent/never-there'
git checkout -q -- . 2>/dev/null
guard "recorded worktree gone but commit not in main is refused" refuse "uncommitted changes"
wt_gone wt-later
git checkout -q main
pb2 'Set :SpinLabSourceCommit 0000000000000000000000000000000000000000'
guard "unknown source is still refused" refuse "is unknown here"
rm -rf "$SPINLAB_APP_BUNDLE_PATH"; wt_build prh wt-major; wt_gone wt-major; git checkout -q main; git merge -q --no-ff -m "merge prh" prh; git push -q origin main; git fetch -q origin
pb2 'Set :CFBundleShortVersionString v9.0.0'
guard "higher major is still refused after the worktree is gone" refuse "higher major"
pb2 'Set :CFBundleShortVersionString v6.0.0'
git checkout -q --detach HEAD~1
guard "older installed state is still refused" refuse "older state"

rm "$plist"
guard "remains of a failed build can be replaced" allow

# Only a clean, up-to-date main checkout installs into the real app path (#566). The gate path
# stands for /Applications/SpinLab.app; here it is a temp path, never the real one.
export SPINLAB_INSTALL_GATE_PATH="$SPINLAB_APP_BUNDLE_PATH"
export SPINLAB_ISOLATED_BUILD_DIR="$TMP/isolated"
export SPINLAB_OWNER_INSTALL=1
rm -rf "$SPINLAB_APP_BUNDLE_PATH" "$SPINLAB_ISOLATED_BUILD_DIR"
git checkout -q -f main; git clean -fdq; git fetch -q origin; git reset -q --hard origin/main
iso="$SPINLAB_ISOLATED_BUILD_DIR/SpinLabGUITest.app"
not_installed() { # <name>: the build exited 0, made the isolated bundle and left the install path alone
  if build && [[ -f "$iso/Contents/Info.plist" && ! -e "$SPINLAB_APP_BUNDLE_PATH" ]] && grep -q "isolated" "$TMP/build.log"; then ok "$1"; else bad "$1" "$(cat "$TMP/build.log")"; fi
  rm -rf "$SPINLAB_ISOLATED_BUILD_DIR"
}

refused() { # <name> <reason>: a build meant as an install exits non-zero with the reason and installs nothing
  if ! build && [[ ! -e "$SPINLAB_APP_BUNDLE_PATH" ]] && grep -q "Install refused: .*$2" "$TMP/build.log"; then ok "$1"; else bad "$1" "$(cat "$TMP/build.log")"; fi
}

git checkout -q -b gate-branch
echo 'let g = 1' > Sources/SpinLabApp/G.swift; save g
out="$(scripts/check_required_actions.sh 2>&1)"
[[ "$out" == *"Required: ./scripts/build_desktop_app.sh debug (isolated build only"* ]] \
  && ok "closeout on a branch asks for the isolated build" || bad "closeout on a branch asks for the isolated build" "$out"
not_installed "committed branch builds isolated and installs nothing"
echo 'let g = 2' > Sources/SpinLabApp/G.swift
not_installed "dirty branch builds isolated and installs nothing"
git checkout -q -f main; git clean -fdq
echo 'let g = 3' > Sources/SpinLabApp/G3.swift
out="$(scripts/check_required_actions.sh 2>&1)"
[[ "$out" == *"App missing: owner setup required"* && "$out" != *"Required: ./scripts/build"* ]] \
  && ok "dirty main gives an agent nothing to install" || bad "dirty main gives an agent nothing to install" "$out"
refused "main with uncommitted inputs is refused with a non-zero exit" "the build inputs differ"
rm Sources/SpinLabApp/G3.swift
git reset -q --hard HEAD~1
refused "main behind origin/main is refused with a non-zero exit" "main is not up to date"
git reset -q --hard origin/main
git checkout -q --detach
out="$(scripts/check_required_actions.sh 2>&1)"
[[ "$out" == *"App missing: owner setup required"* && "$out" != *"Required: ./scripts/build"* ]] \
  && ok "detached HEAD gives an agent nothing to install" || bad "detached HEAD gives an agent nothing to install" "$out"
refused "detached HEAD is refused with a non-zero exit" "not on the main branch"
git checkout -q main

# The same branch, with an installed app that must stay untouched.
git checkout -q gate-branch
mkdir -p "$SPINLAB_APP_BUNDLE_PATH/Contents"; echo marker > "$SPINLAB_APP_BUNDLE_PATH/Contents/Info.plist"
build && [[ "$(cat "$SPINLAB_APP_BUNDLE_PATH/Contents/Info.plist")" == marker ]] \
  && ok "a branch build leaves the installed app untouched" || bad "a branch build leaves the installed app untouched" "$(cat "$TMP/build.log")"
rm -rf "$SPINLAB_APP_BUNDLE_PATH" "$SPINLAB_ISOLATED_BUILD_DIR"

# Without the owner installer even a clean, up-to-date main installs nothing, and the override alone opens nothing.
git checkout -q -f main
unset SPINLAB_OWNER_INSTALL
refused "clean main without the owner installer installs nothing" "owner installer required"
export SPINLAB_FORCE_INSTALL=1
refused "SPINLAB_FORCE_INSTALL alone installs nothing" "owner installer required"
unset SPINLAB_FORCE_INSTALL
export SPINLAB_OWNER_INSTALL=1

# With it, clean main installs with no other override, also over an earlier main build.
build && [[ "$(app_commit)" == "$(git rev-parse HEAD)" ]] \
  && ok "clean main installs without SPINLAB_FORCE_INSTALL" || bad "clean main installs without SPINLAB_FORCE_INSTALL" "$(cat "$TMP/build.log")"
echo 'let n = 1' > Sources/SpinLabApp/N.swift; save n; git push -q origin main; git fetch -q origin
out="$(scripts/check_required_actions.sh 2>&1)"
[[ "$out" == *"Release installation: owner-managed updater"* && "$out" != *"Required: ./scripts/build"* ]] \
  && ok "closeout on clean main defers to the updater" || bad "closeout on clean main defers to the updater" "$out"
build && [[ "$(app_commit)" == "$(git rev-parse HEAD)" ]] \
  && ok "clean main installs over an earlier main build" || bad "clean main installs over an earlier main build" "$(cat "$TMP/build.log")"
# Protection 1 still holds on main: an older main must not replace a newer main build.
git checkout -q --detach HEAD~1
out="$(scripts/app_build_state.sh guard-install "$SPINLAB_APP_BUNDLE_PATH" 2>&1)" \
  && bad "older state is still refused" "$out" || ok "older state is still refused"
git checkout -q main
# The explicit override still reaches the install path from a branch.
git checkout -q gate-branch
SPINLAB_FORCE_INSTALL=1 build && ok "SPINLAB_FORCE_INSTALL=1 still installs from a branch" || bad "SPINLAB_FORCE_INSTALL=1 still installs from a branch" "$(cat "$TMP/build.log")"
unset SPINLAB_INSTALL_GATE_PATH SPINLAB_ISOLATED_BUILD_DIR SPINLAB_OWNER_INSTALL

# The install path holds a whole, signed app at every moment, because launchd may start the collector from it at any
# time (#832). Stubs in front of codesign and mv; the signature itself is real.
git checkout -q main
build || bad "an app is installed before the swap cases" "$(cat "$TMP/build.log")"
mkdir -p "$TMP/swap"
whole() { codesign --verify --deep --strict "$SPINLAB_APP_BUNDLE_PATH" 2>&1; }
no_stage() { [[ -z "$(find "$(dirname "$SPINLAB_APP_BUNDLE_PATH")" -mindepth 1 -maxdepth 1 ! -name SpinLab.app)" ]]; }
kept() { # <name>: the build failed, the earlier app is still whole and nothing is left beside it
  if ! PATH="$TMP/swap:$PATH" build && whole > /dev/null && [[ "$(app_commit)" == "$before" ]] && no_stage; then ok "$1"; else bad "$1" "$(cat "$TMP/build.log"; whole)"; fi
}
before="$(app_commit)"
echo 'let swapped = 1' > Sources/SpinLabApp/Swap.swift; save swap; git push -q origin main; git fetch -q origin
printf '%s\n' '#!/bin/sh' 'case "$*" in *--sign*) echo "Write permissions error." >&2; exit 1 ;; esac' 'exec /usr/bin/codesign "$@"' > "$TMP/swap/codesign"
chmod +x "$TMP/swap/codesign"
kept "a failed signature leaves the installed app as it was"
rm "$TMP/swap/codesign"
# The first rename moves the installed app aside, the second moves the new one in: fail the second.
printf '%s\n' '#!/bin/sh' 'case "$1" in *-install.*/SpinLab.app) echo "stub mv: refused" >&2; exit 1 ;; esac' 'exec /bin/mv "$@"' > "$TMP/swap/mv"
chmod +x "$TMP/swap/mv"
kept "an install stopped during the swap puts the earlier app back"
rm "$TMP/swap/mv"
# While the new app is being signed, the collector starts from the install path: it must get the earlier, whole app.
cat > "$TMP/swap/codesign" <<EOF
#!/bin/sh
case "\$*" in *--sign*)
  /usr/bin/codesign --verify --deep --strict "$SPINLAB_APP_BUNDLE_PATH" && "$SPINLAB_APP_BUNDLE_PATH/Contents/MacOS/SpinLab" \\
    && echo ran >> "$TMP/collector" ;;
esac
exec /usr/bin/codesign "\$@"
EOF
chmod +x "$TMP/swap/codesign"
PATH="$TMP/swap:$PATH" build && [[ -f "$TMP/collector" && "$(app_commit)" == "$(git rev-parse HEAD)" ]] && whole > /dev/null && no_stage \
  && ok "a collector started during signing runs a whole app, and the new app is installed" \
  || bad "a collector started during signing runs a whole app, and the new app is installed" "$(cat "$TMP/build.log"; whole)"

# Which identity signs a bundle: the local certificate when it exists (so macOS keeps its privacy answers over
# rebuilds), ad-hoc only without it. Both bundles go through the same script. Stubs; no real keychain or signature.
mkdir -p "$TMP/sign"
printf '%s\n' '#!/bin/sh' 'echo "$STUB_IDENTITIES"' > "$TMP/sign/security"
printf '%s\n' '#!/bin/sh' 'echo "$@"' > "$TMP/sign/codesign"
chmod +x "$TMP/sign/security" "$TMP/sign/codesign"
signs() { # <name> <identities> <expected codesign arguments>
  local out; out="$(PATH="$TMP/sign:$PATH" STUB_IDENTITIES="$2" "$ROOT/scripts/sign_app_bundle.sh" X.app 2>/dev/null)"
  [[ "$out" == "$3" ]] && ok "$1" || bad "$1 (want $3)" "$out"
}
signs "a Mac with the local certificate signs with it" '  1) ABC "SpinLab Local Signing"' "--force --sign SpinLab Local Signing X.app"
signs "a Mac without it signs ad hoc" '  1) ABC "Another Certificate"' "--force --sign - X.app"
for script in build_desktop_app.sh gui_validation/build_test_bundle.sh; do
  grep -q 'scripts/sign_app_bundle.sh"' "$ROOT/scripts/$script" && ! grep -qE '^[^#]*codesign .*--sign' "$ROOT/scripts/$script" \
    && ok "$script signs through sign_app_bundle.sh" || bad "$script signs through sign_app_bundle.sh" "it signs in another way"
done

exit "$fail"
