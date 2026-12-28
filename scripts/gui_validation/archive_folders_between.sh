#!/bin/zsh
# Between the two launches of archive_folders_settings: change and add a mapping through the command line (the
# folder picker cannot be driven in the background). Usage: archive_folders_between.sh <app> <fixture> <run-dir>
set -uo pipefail
APP="$1"; FX="$2"; RUN="$3"
OUT="$RUN/cli_between"; mkdir -p "$OUT"
cli=("$APP/Contents/MacOS/SpinLabGUITest" --spinlab-isolated-config "$FX/config" --spinlab-isolated-library "$FX/library" --inbox-agent archive-folders)
"${cli[@]}" set --prefix PT --folder "$FX/config/archive/PT_changed" --library "$FX/library" > "$OUT/set_PT.json" 2> "$OUT/set_PT.err" || true
"${cli[@]}" set --prefix SL --folder "$FX/config/archive/SL_folder" --library "$FX/library" > "$OUT/set_SL.json" 2> "$OUT/set_SL.err" || true
