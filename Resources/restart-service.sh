#!/bin/zsh
set -euo pipefail

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "Error: restart-service.sh must run as root." >&2
  exit 1
fi

DEST="/Library/Application Support/ChatGPTProtonRouting"
SINGBOX="$DEST/sing-box"
CONFIG="$DEST/config.json"
SKIP_FLAG="$DEST/.skip-boot-wait"
PLIST="/Library/LaunchDaemons/local.chatgpt.proton-routing.plist"
LABEL="system/local.chatgpt.proton-routing"

if [[ ! -x "$SINGBOX" ]]; then
  echo "Error: sing-box binary not found at $SINGBOX" >&2
  exit 1
fi

if [[ ! -f "$CONFIG" ]]; then
  echo "Error: config.json not found at $CONFIG" >&2
  exit 1
fi

"$SINGBOX" check -c "$CONFIG"

/usr/bin/touch "$SKIP_FLAG"
/usr/sbin/chown root:wheel "$SKIP_FLAG"
/bin/chmod 600 "$SKIP_FLAG"

/bin/launchctl enable "$LABEL" >/dev/null 2>&1 || true
if ! /bin/launchctl print "$LABEL" >/dev/null 2>&1; then
  /bin/launchctl bootstrap system "$PLIST"
fi

/bin/launchctl kickstart -k "$LABEL"
echo "Restarted $LABEL."
