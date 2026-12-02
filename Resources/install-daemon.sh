#!/bin/zsh
set -euo pipefail
umask 077

SCRIPT_DIR="${0:A:h}"
DEST="/Library/Application Support/ChatGPTProtonRouting"
PLIST_DEST="/Library/LaunchDaemons/local.chatgpt.proton-routing.plist"
PLIST_SRC="$SCRIPT_DIR/local.chatgpt.proton-routing.plist"
STARTUP_SRC="$SCRIPT_DIR/start-when-network-ready.sh"
CUSTOM_SINGBOX=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sing-box)
      [[ $# -ge 2 ]] || { echo "Error: --sing-box requires a path." >&2; exit 1; }
      CUSTOM_SINGBOX="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: sudo $0 [--sing-box /path/to/sing-box]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "Please run with sudo:"
  echo "  sudo $0${CUSTOM_SINGBOX:+ --sing-box \"$CUSTOM_SINGBOX\"}"
  exit 1
fi

locate_singbox() {
  local candidates=()
  if [[ -n "$CUSTOM_SINGBOX" ]]; then
    candidates+=("$CUSTOM_SINGBOX")
  fi
  candidates+=(
    "/opt/homebrew/bin/sing-box"
    "/usr/local/bin/sing-box"
  )
  if command -v sing-box >/dev/null 2>&1; then
    candidates+=("$(command -v sing-box)")
  fi
  for c in "${candidates[@]}"; do
    if [[ -x "$c" ]]; then
      echo "$c"
      return 0
    fi
  done
  return 1
}

SINGBOX_SRC="$(locate_singbox || true)"
if [[ -z "$SINGBOX_SRC" ]]; then
  echo "Error: sing-box binary not found." >&2
  echo "Install it first with Homebrew:" >&2
  echo "  brew install sing-box" >&2
  echo "Or pass --sing-box /path/to/sing-box." >&2
  exit 1
fi

[[ -f "$PLIST_SRC" ]] || { echo "Missing $PLIST_SRC" >&2; exit 1; }
[[ -f "$STARTUP_SRC" ]] || { echo "Missing $STARTUP_SRC" >&2; exit 1; }

echo "Using sing-box: $SINGBOX_SRC"
/usr/bin/install -d -o root -g wheel -m 700 "$DEST"
/usr/bin/install -o root -g wheel -m 755 "$SINGBOX_SRC" "$DEST/sing-box"
/usr/bin/install -o root -g wheel -m 700 "$STARTUP_SRC" "$DEST/start-when-network-ready.sh"
/usr/bin/install -o root -g wheel -m 644 "$PLIST_SRC" "$PLIST_DEST"
/usr/bin/plutil -lint "$PLIST_DEST"

echo ""
echo "Daemon prerequisites installed successfully:"
echo "  - $DEST/sing-box"
echo "  - $DEST/start-when-network-ready.sh"
echo "  - $PLIST_DEST"
echo ""
echo "Next steps:"
echo "  1. Open /Applications/Antigravity VPN Manager.app"
echo "  2. Import your WireGuard .conf file(s) from your VPN provider"
echo "  3. Click 'Apply Single-Tunnel Fix' / 'Apply to System' to generate config.json and start the service."
