#!/bin/zsh
# SpinLab's background phone collector: a per-user launchd agent that runs the installed app's
# `--background-intake run` about once a minute, so phone submissions reach the Library and the web page
# without opening SpinLab. build_desktop_app.sh installs or updates it with the app; nothing else starts it.
#
#   scripts/background_intake.sh install [/Applications/SpinLab.app]   install or update, then start
#   scripts/background_intake.sh uninstall                             stop and remove
#   scripts/background_intake.sh status                                is it loaded, and the last run
set -euo pipefail

LABEL="com.spinlab.background-intake"
AGENTS_DIR="${SPINLAB_LAUNCH_AGENTS_DIR:-${HOME}/Library/LaunchAgents}"
PLIST="${AGENTS_DIR}/${LABEL}.plist"
LOG_DIR="${HOME}/Library/Logs/SpinLab"
LOG_FILE="${LOG_DIR}/background-intake.log"
DOMAIN="gui/$(id -u)"
INTERVAL_SECONDS=60

xml_text() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

executable_of() {
  local app="$1" name
  name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "${app}/Contents/Info.plist" 2>/dev/null || true)"
  [[ -n "${name}" && -x "${app}/Contents/MacOS/${name}" ]] || { echo "No SpinLab app at ${app}" >&2; return 1; }
  printf '%s\n' "${app}/Contents/MacOS/${name}"
}

install_agent() {
  local app="${1:-/Applications/SpinLab.app}" exe
  exe="$(executable_of "${app}")"
  mkdir -p "${AGENTS_DIR}" "${LOG_DIR}"
  cat > "${PLIST}.tmp" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>$(xml_text "${exe}")</string>
    <string>--background-intake</string>
    <string>run</string>
  </array>
  <key>StartInterval</key>
  <integer>${INTERVAL_SECONDS}</integer>
  <key>RunAtLoad</key>
  <true/>
  <key>ProcessType</key>
  <string>Background</string>
  <key>LowPriorityIO</key>
  <true/>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>StandardOutPath</key>
  <string>$(xml_text "${LOG_FILE}")</string>
  <key>StandardErrorPath</key>
  <string>$(xml_text "${LOG_FILE}")</string>
</dict>
</plist>
PLIST
  /usr/bin/plutil -lint "${PLIST}.tmp" >/dev/null
  mv "${PLIST}.tmp" "${PLIST}"
  # Reload so a changed agent definition takes effect; each run starts the newly installed app anyway.
  launchctl bootout "${DOMAIN}/${LABEL}" 2>/dev/null || true
  # bootout returns before a running collector has ended, and bootstrap fails until it has: try for a while.
  local attempt problem="" loaded=no
  for (( attempt = 0; attempt < ${SPINLAB_BOOTSTRAP_ATTEMPTS:-25}; attempt++ )); do
    if problem="$(launchctl bootstrap "${DOMAIN}" "${PLIST}" 2>&1)"; then loaded=yes; break; fi
    sleep 1
  done
  if [[ "${loaded}" == yes ]]; then
    echo "Background phone collection: on (every ${INTERVAL_SECONDS} s; log ${LOG_FILE})"
  else
    echo "Background phone collection: installed but not started (${problem:-no answer from launchctl}). It starts at the next login, or run: $0 install" >&2
  fi
}

uninstall_agent() {
  launchctl bootout "${DOMAIN}/${LABEL}" 2>/dev/null || true
  rm -f "${PLIST}"
  echo "Background phone collection: off (removed ${PLIST})"
}

show_status() {
  if launchctl print "${DOMAIN}/${LABEL}" >/dev/null 2>&1; then
    echo "Agent: loaded (${LABEL})"
  elif [[ -f "${PLIST}" ]]; then
    echo "Agent: installed but not loaded (${PLIST})"
  else
    echo "Agent: not installed"
  fi
  local exe
  if exe="$(executable_of /Applications/SpinLab.app 2>/dev/null)"; then
    echo "Last run:"
    "${exe}" --background-intake status
  fi
}

case "${1:-}" in
  install) install_agent "${2:-}" ;;
  uninstall) uninstall_agent ;;
  status) show_status ;;
  *) echo "Usage: $0 install [app] | uninstall | status" >&2; exit 2 ;;
esac
