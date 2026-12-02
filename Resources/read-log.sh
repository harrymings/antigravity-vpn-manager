#!/bin/zsh
set -euo pipefail

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "Error: read-log.sh must run as root." >&2
  exit 1
fi

LOG_FILE="/Library/Application Support/ChatGPTProtonRouting/service.log"
if [[ -f "$LOG_FILE" ]]; then
  /usr/bin/tail -n 120 "$LOG_FILE"
else
  echo "(No service.log found at $LOG_FILE)"
fi
