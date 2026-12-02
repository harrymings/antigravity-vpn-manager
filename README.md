# Antigravity VPN Manager

A native macOS (SwiftUI + AppKit) menu bar and desktop manager for **per-app WireGuard split-VPN routing** powered by [`sing-box`](https://sing-box.sagernet.org/).

Designed for developers running **Antigravity** and **ChatGPT / Codex** on macOS who want *only* those apps (and their background helper subprocesses) routed through a WireGuard tunnel while keeping the rest of the Mac on direct networking — with 1-click reconnects, exit-IP verification, and safe server switching.

![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-blue)
![Apple Silicon](https://img.shields.io/badge/arch-arm64-informational)
![SwiftUI](https://img.shields.io/badge/UI-SwiftUI%20%2B%20AppKit-orange)
![sing-box](https://img.shields.io/badge/core-sing--box-purple)
![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)

![Antigravity VPN Manager](docs/screenshot.png)

---

## Why This Exists

Per-app WireGuard routing on macOS solves whole-Mac VPN slowdowns, but running a raw `sing-box` `LaunchDaemon` manually hits three common issues:

1. **ProtonVPN Free 1-Session Conflicts**: Loading multiple free WireGuard endpoints into `sing-box` simultaneously (or probing idle servers with `urltest`) causes the VPN provider to kick active sessions (`SSL_ERROR_SYSCALL` / timeouts). **Antigravity VPN Manager** enforces **Single-Tunnel Mode** — keeping a library of `.conf` profiles while activating strictly **one** WireGuard endpoint in `sing-box` at a time.
2. **Helper Subprocesses Leaking Direct**: Modern Electron/Codex apps spawn helpers outside `/Applications/ChatGPT.app/Contents/` (such as `~/.codex/` and `~/Library/Application Support/Codex/`). If only the `.app` bundle path is matched, those helpers leak onto the direct interface and fail region checks.
3. **Stalled QUIC (`UDP/443`) Over WireGuard**: Chromium-based helpers open QUIC streams that stall over some WireGuard paths. The generated config cleanly rejects `udp/443` (`no_drop: true`) for routed apps so they fall back immediately to reliable TCP/HTTP2.

---

## Features

- **Menu Bar Status & Quick Switcher**: Dynamic shield icon in the macOS menu bar showing live tunnel health, active server, verified exit IP, **Soft Reconnect**, **Next Server**, **Test Active Node**, and **Restart Daemon**.
- **Single-Tunnel Safe Switching**: Import multiple WireGuard `.conf` files (`ProtonVPN`, etc.) into your local library; switch cleanly between servers or bypass temporarily with **Direct (Bypass VPN)**.
- **Live Exit IP & Latency Verification**: Compares your actual routed VPN Exit IP (via an authenticated local `mixed` probe inbound on `127.0.0.1:18089`) against your direct Mac IP (`--noproxy '*'`) and queries `sing-box` Clash API (`127.0.0.1:19090`) for active latency.
- **Soft Reconnect & 60s Watchdog**: Flushes stale connections (`DELETE /connections`) without restarting the daemon, and monitors the active tunnel every 60s.
- **Fast Restarts (~1–2s)**: Uses a `.skip-boot-wait` flag when physical `en*` networking is already up so manual restarts skip the 20s boot-readiness loop.
- **Custom Routed App Rules**: Pre-configured for `Antigravity.app`, `ChatGPT.app`, `~/.codex/`, and `~/Library/Application Support/Codex/`, plus an **Add App…** picker for any `.app` bundle.
- **Safe Privileged Config Updates**: Pre-validates every generated config with `sing-box check`, creates timestamped backups, installs atomically (`0600`), and rolls back automatically on failure.

---

## Quick Start

### Prerequisites
- macOS 14.0+ (Apple Silicon `arm64`)
- Xcode Command Line Tools (`swiftc`, `codesign`, `iconutil`)
- `sing-box` (v1.14+ recommended, built with `with_wireguard` and `with_clash_api`):
  ```bash
  brew install sing-box
  ```
- One or more WireGuard `.conf` files from your VPN provider (e.g., ProtonVPN) containing a valid 32-byte base64 `PrivateKey`.
- Keep the standalone whole-Mac VPN app (such as `ProtonVPN.app`) **disconnected** while split routing is active.

### 1. Build & Install the App
```bash
git clone https://github.com/harrymings/antigravity-vpn-manager.git
cd antigravity-vpn-manager
./build.sh
```
This compiles the Swift sources, generates the app icon, ad-hoc signs the bundle, and installs `/Applications/Antigravity VPN Manager.app`.

### 2. Install the LaunchDaemon Prerequisites (First-Time Only)
```bash
sudo ./Resources/install-daemon.sh
```
*(Or pass `--sing-box /path/to/sing-box` if `sing-box` is not in Homebrew's default path.)*

This installs:
- `/Library/Application Support/ChatGPTProtonRouting/sing-box` (`0755`)
- `/Library/Application Support/ChatGPTProtonRouting/start-when-network-ready.sh` (`0700`)
- `/Library/LaunchDaemons/local.chatgpt.proton-routing.plist` (`0644`)

### 3. Import Your WireGuard Config & Apply
1. Open **Antigravity VPN Manager** from `/Applications`.
2. Click **Import WireGuard .conf…** and select your `.conf` file(s).
3. Click **Apply to System** (or **Apply Single-Tunnel Fix**) and enter your macOS administrator password once.

---

## Security & Privacy Architecture

- **Loopback-Only Control Plane**: `clash_api` (`127.0.0.1:19090`) and the exit-IP probe (`127.0.0.1:18089`) bind strictly to `127.0.0.1` and require a randomly generated 24-byte (`48`-hex-char) secret stored in `~/Library/Application Support/AntigravityVPNManager/api_secret` with `0600` permissions.
- **No Exposed Keys**: WireGuard `PrivateKey` values are never logged to the UI or diagnostics export, and `.gitignore` excludes `*.conf`, `state.json`, `api_secret`, and `config.json`.
- **Atomic Root Helper Scripts**: Privileged actions run through bundled shell scripts via AppleScript authorization (`osascript ... with administrator privileges`), always validating with `sing-box check` before swapping `/Library/Application Support/ChatGPTProtonRouting/config.json`.

---

## Project Layout

```text
AntigravityVPNManager/
├── Sources/
│   ├── AppMain.swift                 # NSApplicationDelegate & NSStatusItem menu bar
│   ├── MainView.swift                # SwiftUI dashboard UI
│   ├── VPNManagerViewModel.swift     # State, watchdog, Clash API & daemon orchestration
│   ├── WireGuardParser.swift         # .conf parser & 32-byte base64 key validation
│   ├── SingBoxConfigGenerator.swift  # Single-tunnel sing-box JSON generator
│   ├── ClashAPIClient.swift          # Clash API & exit-IP probe client
│   ├── ProfileStore.swift            # Restricted (0700/0600) state & migration store
│   ├── SystemInspector.swift         # launchctl/ifconfig/route inspection & admin bridge
│   └── Models.swift                  # Data models & default routed app rules
├── Resources/
│   ├── install-daemon.sh             # First-time root LaunchDaemon installer
│   ├── apply-config.sh               # Atomic config validator, backup & kickstart
│   ├── restart-service.sh            # Fast daemon restart helper
│   ├── read-log.sh                   # Tail root service.log
│   ├── start-when-network-ready.sh   # Boot wait + .skip-boot-wait fast restart
│   └── local.chatgpt.proton-routing.plist
├── Scripts/
│   └── render_screenshot.swift       # Offscreen Retina screenshot generator (demo data)
├── Tests/
│   └── verify_config_gen.swift       # Self-contained parser, migration & sing-box check tests
└── build.sh                          # Icon generator, swiftc build, codesign & install
```

---

## Running Verification Tests

The test suite uses synthetic RFC 5737 documentation IPs and validates WireGuard parsing, redacted-key rejection, legacy state migration, `0600` permissions, and `sing-box check` (when a readable `sing-box` binary is present or passed via `SING_BOX_BIN`):

```bash
./build.sh
swiftc -vfsoverlay build/vfs.yaml -Xcc -ivfsoverlay -Xcc build/vfs.yaml \
  -parse-as-library -target arm64-apple-macosx14.0 \
  -framework Foundation -framework Security -framework CryptoKit \
  Sources/Models.swift Sources/WireGuardParser.swift \
  Sources/SingBoxConfigGenerator.swift Sources/ProfileStore.swift \
  Sources/SystemInspector.swift Tests/verify_config_gen.swift \
  -o build/verify_config_gen
./build/verify_config_gen
```

---

## License

[MIT](LICENSE)
