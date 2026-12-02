#!/bin/zsh
set -euo pipefail
umask 077

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "Error: apply-config.sh must run as root." >&2
  exit 1
fi

if [[ $# -ne 1 ]]; then
  echo "Usage: apply-config.sh <pending_json_path>" >&2
  exit 1
fi

PENDING="$1"
if [[ ! -f "$PENDING" ]]; then
  echo "Error: pending config file not found: $PENDING" >&2
  exit 1
fi

SCRIPT_DIR="${0:A:h}"
DEST="/Library/Application Support/ChatGPTProtonRouting"
SINGBOX="$DEST/sing-box"
CONFIG="$DEST/config.json"
STARTUP_SCRIPT="$DEST/start-when-network-ready.sh"
BUNDLED_STARTUP="$SCRIPT_DIR/start-when-network-ready.sh"
SKIP_FLAG="$DEST/.skip-boot-wait"
PLIST="/Library/LaunchDaemons/local.chatgpt.proton-routing.plist"
LABEL="system/local.chatgpt.proton-routing"

if [[ ! -x "$SINGBOX" ]]; then
  echo "Error: sing-box binary not found at $SINGBOX" >&2
  exit 1
fi

# Validate config before touching installed files
"$SINGBOX" check -c "$PENDING"

STAMP="$(/bin/date +%Y%m%d-%H%M%S)"
BACKUP=""
if [[ -f "$CONFIG" ]]; then
  BACKUP="$DEST/config-backup-$STAMP.json"
  /bin/cp -p "$CONFIG" "$BACKUP"
  /bin/chmod 600 "$BACKUP"
fi

STAGED="$(/usr/bin/mktemp "$DEST/config.pending.XXXXXX")"
/bin/cp "$PENDING" "$STAGED"
/usr/sbin/chown root:wheel "$STAGED"
/bin/chmod 600 "$STAGED"
/bin/mv -f "$STAGED" "$CONFIG"

# Install updated start-when-network-ready.sh with fast-restart support
if [[ -f "$BUNDLED_STARTUP" ]]; then
  if [[ -f "$STARTUP_SCRIPT" ]] && ! /usr/bin/cmp -s "$BUNDLED_STARTUP" "$STARTUP_SCRIPT"; then
    /bin/cp -p "$STARTUP_SCRIPT" "$DEST/start-when-network-ready.backup-$STAMP.sh"
    /bin/chmod 700 "$DEST/start-when-network-ready.backup-$STAMP.sh"
  fi
  STAGED_SH="$(/usr/bin/mktemp "$DEST/startup.pending.XXXXXX")"
  /bin/cp "$BUNDLED_STARTUP" "$STAGED_SH"
  /usr/sbin/chown root:wheel "$STAGED_SH"
  /bin/chmod 700 "$STAGED_SH"
  /bin/mv -f "$STAGED_SH" "$STARTUP_SCRIPT"
fi

/usr/bin/touch "$SKIP_FLAG"
/usr/sbin/chown root:wheel "$SKIP_FLAG"
/bin/chmod 600 "$SKIP_FLAG"

/bin/launchctl enable "$LABEL" >/dev/null 2>&1 || true
if ! /bin/launchctl print "$LABEL" >/dev/null 2>&1; then
  if ! /bin/launchctl bootstrap system "$PLIST"; then
    /bin/rm -f "$SKIP_FLAG"
    if [[ -n "$BACKUP" && -f "$BACKUP" ]]; then
      /bin/cp -p "$BACKUP" "$CONFIG"
      /bin/chmod 600 "$CONFIG"
    fi
    echo "Error: failed to bootstrap $LABEL" >&2
    exit 1
  fi
fi

if ! /bin/launchctl kickstart -k "$LABEL"; then
  /bin/rm -f "$SKIP_FLAG"
  if [[ -n "$BACKUP" && -f "$BACKUP" ]]; then
    /bin/cp -p "$BACKUP" "$CONFIG"
    /bin/chmod 600 "$CONFIG"
    /bin/launchctl kickstart -k "$LABEL" >/dev/null 2>&1 || true
  fi
  echo "Error: failed to kickstart $LABEL; restored previous config." >&2
  exit 1
fi

echo "Applied config and restarted $LABEL."
