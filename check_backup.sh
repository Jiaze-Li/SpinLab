#!/bin/bash
# One-off check for #1068, not for main. Reads the Library, writes only into ~/spinlab-backup-check, which it removes at the end.
set -u
cd "$(dirname "$0")" || exit 1
LIBRARY="$HOME/Downloads/data"
[ -f "$LIBRARY/_spinlab/layout_version.json" ] || { echo "Library not found at $LIBRARY"; exit 1; }
mkdir ~/spinlab-backup-check/work || exit 1
cp -Rc "$LIBRARY" ~/spinlab-backup-check/work/library || { echo "copy failed"; exit 1; }
SPINLAB_CHECK_WORK="$HOME/spinlab-backup-check/work" SPINLAB_CHECK_COPY="$HOME/spinlab-backup-check/work/library" \
  ./scripts/run_full_tests.sh --filter BackupOnLibraryCopyTests/backupAndRestore > ~/spinlab-backup-check/log.txt 2>&1
code=$?
grep '\[check\]' ~/spinlab-backup-check/log.txt
grep -q 'RESULT PASS' ~/spinlab-backup-check/log.txt || code=1
if [ $code -ne 0 ]; then tail -30 ~/spinlab-backup-check/log.txt; echo "EXIT $code (log kept in ~/spinlab-backup-check)"; exit $code; fi
cd ~ && rm -rf ~/spinlab-backup-check
echo "DONE, temporary files removed"
