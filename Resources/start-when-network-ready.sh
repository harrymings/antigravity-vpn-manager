#!/bin/zsh
set -eu
DEST='/Library/Application Support/ChatGPTProtonRouting'
SKIP_FLAG="$DEST/.skip-boot-wait"

if [[ -f "$SKIP_FLAG" ]]; then
  /bin/rm -f "$SKIP_FLAG"
  route_info=$(/sbin/route -n get default 2>/dev/null || true)
  interface=$(print -r -- "$route_info" | /usr/bin/awk '/interface:/ {print $2}')
  gateway=$(print -r -- "$route_info" | /usr/bin/awk '/gateway:/ {print $2}')
  address=''
  if [[ "$interface" == en* ]]; then
    address=$(/usr/sbin/ipconfig getifaddr "$interface" 2>/dev/null || true)
  fi
  if [[ -n "$address" && -n "$gateway" ]]; then
    print 'Fast restart: network already ready; starting app routing immediately.'
    exec "$DEST/sing-box" run -c "$DEST/config.json"
  fi
fi

stable=0
previous=''
while (( stable < 4 )); do
  route_info=$(/sbin/route -n get 1.1.1.1 2>/dev/null || true)
  interface=$(print -r -- "$route_info" | /usr/bin/awk '/interface:/ {print $2}')
  gateway=$(print -r -- "$route_info" | /usr/bin/awk '/gateway:/ {print $2}')
  address=''
  if [[ "$interface" == en* ]]; then
    address=$(/usr/sbin/ipconfig getifaddr "$interface" 2>/dev/null || true)
  fi
  current="$interface/$gateway/$address"
  if [[ -n "$address" && -n "$gateway" && "$current" == "$previous" ]]; then
    (( stable += 1 ))
  else
    stable=0
  fi
  previous="$current"
  /bin/sleep 5
done
print 'Normal network route stable; starting app routing.'
exec "$DEST/sing-box" run -c "$DEST/config.json"
