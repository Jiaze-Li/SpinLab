#!/bin/bash
# Deletes the private folders of one test process when that process has ended, however it ended.
#
# Usage: test_files_reaper.sh <folder>... with standard input held open by the test process.
# It knows nothing but the folders it is given: no app state, no Library, no other test run. It
# accepts only a real folder of this user with the name that scripts/test_files.py and
# Tests/TestFilesBoundary create, and it never follows a link out of it.
set -u
[[ $# -gt 0 ]] || exit 2
for folder in "$@"; do
  if [[ "$folder" != /* || "$folder" == */../* || ! "${folder##*/}" =~ ^spinlab-tests\.[A-Za-z0-9_]{6,}$ || -L "$folder" || ! -d "$folder" || ! -O "$folder" ]]; then
    echo "test_files_reaper: not a private test folder: $folder" >&2
    exit 2
  fi
done

exec 3<&0 0</dev/null
(
  trap '' HUP INT TERM
  exec >/dev/null 2>&1
  cat <&3  # returns when the test process is gone, because only it holds the other end
  for _ in $(seq 120); do
    left=0
    for folder in "$@"; do
      [[ -e "$folder" && ! -L "$folder" ]] || continue
      rm -rf -- "$folder" && continue
      # A test may leave folders or files that refuse deletion.
      chflags -R -P nouchg "$folder"
      find -P "$folder" -type d ! -perm -700 -exec chmod u+rwx {} +
      rm -rf -- "$folder" && continue
      # macOS lets nobody delete a TemporaryItems folder that Apple's functions made; it goes at the
      # next restart. Everything else must be gone.
      [[ "$(ls -A "$folder")" == TemporaryItems ]] || left=1
    done
    [[ $left -eq 0 ]] && exit 0
    sleep 0.5  # a helper that is still closing down may write once more
  done
) &
exit 0
