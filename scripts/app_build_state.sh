#!/usr/bin/env bash
# Decides whether the installed SpinLab app has to be rebuilt, and whether this checkout may
# replace it. Used by check_required_actions.sh and build_desktop_app.sh.
#
#   app_build_state.sh digest                     digest of everything that goes into the bundle
#   app_build_state.sh clean                      "yes" if those inputs are exactly what HEAD holds
#   app_build_state.sh needs-build <app>          prints "yes: <why>" or "no: <why>"
#   app_build_state.sh guard-install <app>        exit 0 if this checkout may replace <app>
#   app_build_state.sh signature <app>            "ok", "none: <why>" or "broken: <what codesign says>"
#   app_build_state.sh install-checkout           "yes" on a clean, up-to-date main checkout, else "no: <why>"
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$repo_root"

# Keep in step with what build_desktop_app.sh compiles or copies into the bundle.
inputs=(
  Package.swift
  Package.resolved
  Sources
  Resources/AppIcon.icns
  Resources/WebLibraryTemplate
  scripts/build_desktop_app.sh
  scripts/sign_app_bundle.sh
  scripts/background_intake.sh
  scripts/publish_web_library.sh
  scripts/export_static_library.py
  scripts/validate_web_library.py
  scripts/check_web_library_page.py
  scripts/check_web_library_changes.py
  scripts/publish_research_topics.py
  scripts/verify_research_page.mjs
  scripts/start_chrome.mjs
  scripts/web_library_export
  scripts/tests/web_library_compare_harness.js
)

digest() {
  local present=() path toolchain files
  for path in "${inputs[@]}"; do
    [[ -e "$path" ]] && present+=("$path")
  done
  toolchain="$(swift --version 2>/dev/null)"
  files="$(find "${present[@]}" -type f ! -path '*/__pycache__/*' ! -name .DS_Store -print0 \
    | LC_ALL=C sort -z | xargs -0 shasum -a 256)"
  printf '%s\n%s\n' "$toolchain" "$files" | shasum -a 256 | cut -d' ' -f1
}

# A source commit describes a build only if no input differed from it. Unknown counts as no.
clean() {
  local status
  if status="$(git status --porcelain --untracked-files=all -- "${inputs[@]}")" && [[ -z "$status" ]]; then
    echo yes
  else
    echo no
  fi
}

plist_value() {
  [[ -f "$1/Contents/Info.plist" ]] || return 0
  /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || true
}

# The main branch as this clone knows it.
main_ref() {
  local ref
  for ref in refs/remotes/origin/main refs/heads/main; do
    if git rev-parse -q --verify "$ref" >/dev/null; then echo "$ref"; return 0; fi
  done
  return 1
}

# Only a named development branch can ignore the installed app. Check the committed
# diff and the index/worktree separately so a local edit cannot hide a committed change.
# Any Git failure leaves the normal installed-app decision in force.
branch_inputs_unchanged() {
  local branch ref base
  branch="$(git symbolic-ref -q HEAD)" || return 1
  [[ "$branch" == refs/heads/* && "$branch" != refs/heads/main ]] || return 1
  ref="$(main_ref)" || return 1
  base="$(git merge-base HEAD "$ref")" || return 1
  git diff --quiet --no-renames "$base" HEAD -- "${inputs[@]}" || return 1
  [[ "$(clean)" == yes ]]
}

# Only a clean checkout of the latest main installs into /Applications (#566); every other
# checkout makes isolated builds. Its inputs are exactly what main holds, so the installed
# app's recorded source is always a commit of main. Unknown counts as no.
install_checkout() {
  local ref
  [[ "$(git rev-parse --abbrev-ref HEAD)" == "main" ]] || { echo "no: not on the main branch"; return; }
  git fetch --quiet origin main 2>/dev/null || { echo "no: the latest main could not be fetched"; return; }
  ref="$(main_ref)" || { echo "no: main is unknown here"; return; }
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse FETCH_HEAD)" && "$(git rev-parse HEAD)" == "$(git rev-parse "$ref")" ]] \
    || { echo "no: main is not up to date with origin/main"; return; }
  [[ "$(clean)" == "yes" ]] || { echo "no: the build inputs differ from main"; return; }
  echo yes
}

needs_build() {
  local app="$1" recorded
  if branch_inputs_unchanged; then
    # Stable result for closeout, distinct from a verified installed build.
    echo "no: branch-unaffected"
    return
  fi
  if [[ ! -d "$app" ]]; then
    echo "yes: the app is not installed"
    return
  fi
  recorded="$(plist_value "$app" SpinLabInputDigest)"
  if [[ -z "$recorded" ]] || ! codesign --verify "$app" >/dev/null 2>&1; then
    echo "yes: the installed app has no trustworthy build record"
  elif [[ "$recorded" != "$(digest)" ]]; then
    echo "yes: build inputs differ from the installed app"
  elif [[ "$(plist_value "$app" SpinLabSourceClean)" != "yes" && "$(clean)" == "yes" ]]; then
    echo "yes: these inputs are committed now; rebuild to record their source"
  else
    echo "no: the installed app was built from these inputs"
  fi
}

# Is the installed app still exactly what was signed? A file written into the bundle breaks the signature, and macOS
# then forgets the permissions given to SpinLab.
signature() {
  local app="$1" detail
  [[ -d "$app" ]] || { echo "none: the app is not installed"; return; }
  if detail="$(codesign --verify --deep --strict --verbose=2 "$app" 2>&1)"; then
    echo "ok"
  else
    echo "broken: $(tr '\n' ' ' <<<"$detail")"
  fi
}

refuse() {
  echo "Error: not replacing the installed app: $1" >&2
  echo "  To replace it anyway (a person's decision, never an automatic step):" >&2
  echo "  SPINLAB_FORCE_INSTALL=1 ./scripts/build_desktop_app.sh debug" >&2
  exit 1
}

# Succeeds when dotted version $1 is higher than $2.
version_higher() {
  local a="${1#v}" b="${2#v}"
  [[ "$a" != "$b" && "$(printf '%s\n%s\n' "$a" "$b" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)" == "$a" ]]
}

# Is everything <commit> changed in the bundle inputs already in main? True when the commit is
# reachable from main (merge commit, rebase) or, for a squash merge, when its input changes
# apply in reverse onto main's tree (checked in a temporary index; nothing is checked out).
merged_into_main() {
  local commit="$1" ref base idx ok=1
  ref="$(main_ref)" || return 1
  git merge-base --is-ancestor "$commit" "$ref" && return 0
  base="$(git merge-base "$commit" "$ref")" || return 1
  idx="$(mktemp "${TMPDIR:-/tmp}/spinlab.XXXXXXXX")"
  if GIT_INDEX_FILE="$idx" git read-tree "$ref" 2>/dev/null \
    && git diff --binary --no-renames "$base" "$commit" -- "${inputs[@]}" \
      | GIT_INDEX_FILE="$idx" git apply --cached --check -R 2>/dev/null; then
    ok=0
  fi
  rm -f "$idx"
  return "$ok"
}

guard_install() {
  local app="$1" commit branch installed mine
  # No Info.plist: nothing installed, or the remains of a failed build. Nothing to protect.
  [[ -f "$app/Contents/Info.plist" ]] || return 0
  if [[ "${SPINLAB_FORCE_INSTALL:-}" == "1" ]]; then
    echo "Warning: SPINLAB_FORCE_INSTALL=1, replacing the installed app without checks"
    return 0
  fi

  installed="$(plist_value "$app" CFBundleShortVersionString)"
  mine="$(sed -n 's/^[[:space:]]*\(package[[:space:]]\{1,\}\)\{0,1\}static let library = "\([^"]*\)".*/\2/p' Sources/SpinLabCore/AppVersion.swift | head -n 1)"
  [[ -n "$installed" && -n "$mine" ]] || refuse "its version or this checkout's version cannot be read"
  local installed_major="${installed#v}" my_major="${mine#v}"
  if (( ${installed_major%%.*} > ${my_major%%.*} )); then
    refuse "it is a higher major version ($installed, this checkout is $mine)"
  fi

  commit="$(plist_value "$app" SpinLabSourceCommit)"
  if [[ -z "$commit" ]]; then
    # Installed before builds recorded their source: the version is all there is.
    ! version_higher "$installed" "$mine" || refuse "it is newer ($installed, this checkout is $mine)"
    return 0
  fi
  branch="$(plist_value "$app" SpinLabSourceBranch)"
  git cat-file -e "${commit}^{commit}" 2>/dev/null \
    || refuse "its source commit $commit (branch ${branch:-unknown}) is unknown here"

  # Built with uncommitted changes: containing the commit says nothing about containing those.
  # Only identical inputs, or the same branch in the same worktree (where they were), may replace it.
  if [[ "$(plist_value "$app" SpinLabSourceClean)" != "yes" ]]; then
    [[ "$(plist_value "$app" SpinLabInputDigest)" != "$(digest)" ]] || return 0
    local worktree
    worktree="$(plist_value "$app" SpinLabSourceWorktree)"
    if [[ "$worktree" == "$repo_root" && "$branch" != "HEAD" && "$branch" == "$(git rev-parse --abbrev-ref HEAD)" ]]; then
      :
    elif [[ -n "$worktree" && ! -e "$worktree" ]] && merged_into_main "$commit"; then
      # The worktree is gone, so no uncommitted work can be lost, and its commit is in main.
      echo "Note: the worktree of the installed app is gone and its changes are in main"
    else
      refuse "it may hold uncommitted changes (branch ${branch:-unknown}, worktree ${worktree:-unknown})"
    fi
  fi

  git merge-base --is-ancestor "$commit" HEAD && return 0
  if git merge-base --is-ancestor HEAD "$commit"; then
    refuse "this checkout is an older state of what is installed ($installed, branch ${branch:-unknown})"
  fi

  # Different lines of history. Requiring the latest main means nothing already merged can
  # disappear from the app, however it was merged (merge commit, squash or rebase).
  git fetch --quiet origin main 2>/dev/null || refuse "the latest main could not be fetched"
  git merge-base --is-ancestor FETCH_HEAD HEAD \
    || refuse "it comes from another branch (${branch:-unknown}) and this checkout lacks the latest main; update from main first"
  echo "Note: replacing the app built from branch ${branch:-unknown} ($installed, ${commit:0:12})"
}

case "${1:-}" in
  digest) digest ;;
  clean) clean ;;
  needs-build) needs_build "${2:?app path}" ;;
  guard-install) guard_install "${2:?app path}" ;;
  signature) signature "${2:?app path}" ;;
  install-checkout) install_checkout ;;
  *) echo "Usage: $0 digest | clean | needs-build <app> | guard-install <app> | signature <app> | install-checkout" >&2; exit 2 ;;
esac
