import Foundation
import SwiftUI

@MainActor
final class VPNManagerViewModel: ObservableObject {
    @Published var state: AppConfigState
    @Published var daemonStatus = DaemonStatus()
    @Published var clashSnapshot: ClashProxySnapshot?
    @Published var clashAPIReachable = false
    @Published var clashAPIUnauthorized = false
    @Published var nodeHealth: [String: NodeHealth] = [:]
    @Published var vpnExitIP: ExitIPResult?
    @Published var directIP: String?
    @Published var logs: [LogEntry] = []
    @Published var daemonLogText: String = ""
    @Published var statusBannerMessage: String?
    @Published var errorBannerMessage: String?
    @Published var isBusy = false
    @Published var busyLabel = ""
    @Published var isCheckingExitIP = false

    private let store: ProfileStore
    private let clashClient = ClashAPIClient()
    private var apiSecret: String
    private var pollTask: Task<Void, Never>?
    private var watchdogConsecutiveFailures = 0

    init(store: ProfileStore = ProfileStore()) {
        self.store = store
        self.apiSecret = (try? store.loadOrCreateAPISecret()) ?? UUID().uuidString
        let loaded = store.loadState()
        self.state = loaded.state

        if !loaded.autoImportedFiles.isEmpty {
            appendLog(.info, "Imported existing WireGuard configs from ~/Documents: \(loaded.autoImportedFiles.joined(separator: ", "))")
        } else {
            appendLog(.info, "Loaded \(loaded.state.profiles.count) WireGuard profile(s).")
        }
        for skipped in loaded.skippedFiles {
            appendLog(.warning, "Skipped \(skipped.filename): \(skipped.reason)")
        }
        if let note = loaded.migratedNote {
            appendLog(.info, note)
        }

        startPeriodicLoop()
        Task {
            await refreshAll(checkIP: true)
        }
    }

    deinit {
        pollTask?.cancel()
    }

    private init(demo: ()) {
        self.store = ProfileStore(supportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("ag-vpn-demo"))
        self.apiSecret = "demo-secret"
        let demoProfiles = [
            WireGuardProfile(
                tag: "US-FREE-01",
                displayName: "US-FREE#01",
                endpointHost: "198.51.100.10",
                endpointPort: 51820,
                publicKey: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
                privateKey: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=",
                addresses: ["10.2.0.2/32"],
                persistentKeepalive: 25,
                sourceFilename: "wg-US-FREE-01.conf"
            ),
            WireGuardProfile(
                tag: "US-FREE-02",
                displayName: "US-FREE#02",
                endpointHost: "198.51.100.20",
                endpointPort: 51820,
                publicKey: "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC=",
                privateKey: "DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD=",
                addresses: ["10.2.0.2/32"],
                persistentKeepalive: 25,
                sourceFilename: "wg-US-FREE-02.conf"
            ),
            WireGuardProfile(
                tag: "CA-FREE-01",
                displayName: "CA-FREE#01",
                endpointHost: "198.51.100.30",
                endpointPort: 51820,
                publicKey: "EEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEE=",
                privateKey: "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF=",
                addresses: ["10.2.0.2/32"],
                persistentKeepalive: 25,
                sourceFilename: "wg-CA-FREE-01.conf"
            )
        ]
        let demoApps = [
            RoutedAppRule(name: "Antigravity", pathRegex: #"^/Applications/Antigravity\.app/Contents/"#, enabled: true),
            RoutedAppRule(name: "ChatGPT", pathRegex: #"^/Applications/ChatGPT\.app/Contents/"#, enabled: true),
            RoutedAppRule(name: "ChatGPT Codex Helpers", pathRegex: #"^/Users/alice/\.codex/"#, enabled: true),
            RoutedAppRule(name: "Codex Runtime Support", pathRegex: #"^/Users/alice/Library/Application Support/Codex/"#, enabled: true)
        ]
        let fingerprint = SingBoxConfigGenerator.configFingerprint(activeProfile: demoProfiles[0], routedApps: demoApps)
        self.state = AppConfigState(
            profiles: demoProfiles,
            routedApps: demoApps,
            selectedDefault: "US-FREE-01",
            autoWatchdogEnabled: true,
            lastAppliedHash: fingerprint
        )
    }

    /// Creates an isolated demo ViewModel with RFC 5737 documentation IPs for screenshots and previews.
    static func makeDemo() -> VPNManagerViewModel {
        let vm = VPNManagerViewModel(demo: ())
        vm.daemonStatus = DaemonStatus(
            isLoaded: true,
            launchState: "running",
            pid: 4218,
            processName: "sing-box",
            uptime: "02:14:09",
            runsCount: 1,
            tunInterface: "utun4",
            tunAddress: "172.30.254.1",
            physicalInterface: "en0",
            physicalGateway: "192.0.2.1",
            wholeMacProtonStatus: "Disconnected",
            lastChecked: Date()
        )
        vm.clashAPIReachable = true
        vm.clashSnapshot = ClashProxySnapshot(
            activeSelectorTarget: "US-FREE-01",
            availableTargets: ["US-FREE-01", "direct"],
            autoResolvedTarget: nil,
            latestDelays: ["US-FREE-01": 148]
        )
        vm.nodeHealth["US-FREE-01"] = NodeHealth(tag: "US-FREE-01", state: .healthy(148), lastChecked: Date())
        vm.vpnExitIP = ExitIPResult(
            ip: "198.51.100.42",
            country: "United States",
            isp: "Example VPN Provider",
            checkedAt: Date(),
            error: nil
        )
        vm.directIP = "203.0.113.10"
        let now = Date()
        vm.logs = [
            LogEntry(timestamp: now.addingTimeInterval(-5), level: .info, message: "Soft reconnect verified exit IP 198.51.100.42."),
            LogEntry(timestamp: now.addingTimeInterval(-35), level: .info, message: "Active tunnel US-FREE-01 healthy (148 ms)."),
            LogEntry(timestamp: now.addingTimeInterval(-120), level: .info, message: "Applied single-tunnel config for US-FREE-01 (198.51.100.10:51820) with Codex helper + QUIC rules."),
            LogEntry(timestamp: now.addingTimeInterval(-180), level: .info, message: "Loaded 3 WireGuard profile(s).")
        ]
        return vm
    }

    var activeConfiguredProfile: WireGuardProfile? {
        if let match = state.profiles.first(where: { $0.tag == state.selectedDefault }) {
            return match
        }
        return state.profiles.first
    }

    var loadedDaemonTags: [String] {
        (clashSnapshot?.availableTargets ?? []).filter { $0 != "direct" && $0 != "auto-proton" }
    }

    var loadedDaemonProfileTag: String? {
        guard !hasMultiEndpointConflict else { return nil }
        return loadedDaemonTags.first
    }

    var hasMultiEndpointConflict: Bool {
        guard clashAPIReachable, let snap = clashSnapshot else { return false }
        return snap.availableTargets.contains("auto-proton") || loadedDaemonTags.count > 1
    }

    var currentFingerprint: String {
        SingBoxConfigGenerator.configFingerprint(
            activeProfile: activeConfiguredProfile,
            routedApps: state.routedApps
        )
    }

    var hasUnappliedChanges: Bool {
        guard let applied = state.lastAppliedHash else { return true }
        return applied != currentFingerprint
    }

    var needsUpgradeToSingleTunnel: Bool {
        (daemonStatus.isSingBoxRunning && !clashAPIReachable) || hasMultiEndpointConflict
    }

    var activeSelectorTarget: String {
        clashSnapshot?.activeSelectorTarget ?? state.selectedDefault
    }

    var effectiveActiveNode: String? {
        guard let target = clashSnapshot?.activeSelectorTarget else { return nil }
        if target == "auto-proton" {
            return clashSnapshot?.autoResolvedTarget ?? "auto-proton"
        }
        return target
    }

    var overallHealth: TunnelHealthSummary {
        if !daemonStatus.isLoaded || daemonStatus.pid == nil {
            return .down
        }
        if daemonStatus.isWaitingForNetworkReady {
            return .starting
        }
        if needsUpgradeToSingleTunnel {
            return .needsUpgrade
        }
        if !daemonStatus.isSingBoxRunning || daemonStatus.tunInterface == nil {
            return .down
        }
        if clashAPIUnauthorized {
            return .degraded
        }
        if let exit = vpnExitIP, !exit.isSuccess {
            return .degraded
        }
        if clashAPIReachable {
            return .connectedHealthy
        }
        return .degraded
    }

    // MARK: - Refresh & Inspection

    func refreshAll(checkIP: Bool = true) async {
        daemonStatus = await SystemInspector.inspectDaemonStatus()

        if daemonStatus.isSingBoxRunning {
            do {
                let snap = try await clashClient.fetchProxySnapshot(secret: apiSecret)
                clashSnapshot = snap
                clashAPIReachable = true
                clashAPIUnauthorized = false
                for (tag, delay) in snap.latestDelays {
                    nodeHealth[tag] = NodeHealth(tag: tag, state: .healthy(delay), lastChecked: Date())
                }
            } catch ClashAPIError.unauthorized {
                clashSnapshot = nil
                clashAPIReachable = false
                clashAPIUnauthorized = true
            } catch {
                clashSnapshot = nil
                clashAPIReachable = false
                clashAPIUnauthorized = false
            }
        } else {
            clashSnapshot = nil
            clashAPIReachable = false
            clashAPIUnauthorized = false
        }

        if checkIP {
            await refreshIPAddresses()
        }
    }

    func refreshIPAddresses() async {
        isCheckingExitIP = true
        defer { isCheckingExitIP = false }

        async let directTask = clashClient.checkDirectIP()
        if clashAPIReachable && !clashAPIUnauthorized {
            async let vpnTask = clashClient.checkVPNExitIP(secret: apiSecret)
            let (dIP, vExit) = await (directTask, vpnTask)
            directIP = dIP
            vpnExitIP = vExit
        } else {
            directIP = await directTask
            vpnExitIP = nil
        }
    }

    // MARK: - Switching & Reconnecting (Single-Tunnel Safe)

    func selectProfile(_ profile: WireGuardProfile) async {
        errorBannerMessage = nil
        state.selectedDefault = profile.tag
        persistState()

        // Fast passwordless path when this exact single endpoint is already loaded in sing-box
        if !hasMultiEndpointConflict, clashAPIReachable, loadedDaemonProfileTag == profile.tag {
            do {
                try await clashClient.selectNode(tag: profile.tag, secret: apiSecret)
                try? await clashClient.flushAllConnections(secret: apiSecret)
                appendLog(.info, "Activated \(profile.tag) via Clash API and flushed connections.")
                await refreshAll(checkIP: true)
                if let ip = vpnExitIP?.ip, !ip.isEmpty {
                    let country = vpnExitIP?.country.map { " (\($0))" } ?? ""
                    statusBannerMessage = "Active: \(profile.displayName) — Exit IP: \(ip)\(country)"
                } else {
                    statusBannerMessage = "Active: \(profile.displayName)."
                }
            } catch {
                errorBannerMessage = error.localizedDescription
                appendLog(.error, "Failed to activate \(profile.tag): \(error.localizedDescription)")
            }
            return
        }

        // Switching to a different Proton server in single-tunnel mode replaces the 1 active WireGuard endpoint
        await applyActiveProfileToSystem()
    }

    func selectDirectBypass() async {
        errorBannerMessage = nil
        guard clashAPIReachable else {
            errorBannerMessage = "Direct bypass toggle requires applying the single-tunnel config first."
            return
        }
        do {
            try await clashClient.selectNode(tag: "direct", secret: apiSecret)
            try? await clashClient.flushAllConnections(secret: apiSecret)
            appendLog(.info, "Switched selector to Direct (Bypass VPN).")
            await refreshAll(checkIP: true)
            statusBannerMessage = "Bypassing VPN (Direct mode)."
        } catch {
            errorBannerMessage = error.localizedDescription
            appendLog(.error, "Failed to switch to Direct: \(error.localizedDescription)")
        }
    }

    func switchToNextProfile() async {
        guard state.profiles.count > 1 else {
            errorBannerMessage = "Import another WireGuard .conf file to switch between servers."
            return
        }
        let currentTag = loadedDaemonProfileTag ?? activeConfiguredProfile?.tag
        let nextProfile: WireGuardProfile
        if let currentTag, let idx = state.profiles.firstIndex(where: { $0.tag == currentTag }) {
            nextProfile = state.profiles[(idx + 1) % state.profiles.count]
        } else {
            nextProfile = state.profiles[0]
        }
        appendLog(.info, "Rotating to next server: \(nextProfile.displayName)…")
        await selectProfile(nextProfile)
    }

    func testActiveNode() async {
        guard clashAPIReachable else {
            errorBannerMessage = "Apply the config first before testing the active node."
            return
        }
        guard let target = loadedDaemonProfileTag ?? activeConfiguredProfile?.tag else {
            errorBannerMessage = "No active WireGuard profile found."
            return
        }

        errorBannerMessage = nil
        nodeHealth[target] = NodeHealth(tag: target, state: .testing, lastChecked: Date())
        appendLog(.info, "Testing active node \(target)…")

        do {
            let ms = try await clashClient.testNodeDelay(tag: target, secret: apiSecret)
            nodeHealth[target] = NodeHealth(tag: target, state: .healthy(ms), lastChecked: Date())
            statusBannerMessage = "\(target) responded in \(ms) ms."
        } catch {
            nodeHealth[target] = NodeHealth(tag: target, state: .unreachable(error.localizedDescription), lastChecked: Date())
            errorBannerMessage = "\(target) timed out (\(error.localizedDescription)). Try 'Next Server'."
        }
        await refreshAll(checkIP: true)
    }

    func softReconnect() async {
        errorBannerMessage = nil
        guard clashAPIReachable else {
            await hardRestartService()
            return
        }

        isBusy = true
        busyLabel = "Flushing stale connections & verifying active tunnel…"
        defer { isBusy = false }

        do {
            try await clashClient.flushAllConnections(secret: apiSecret)
            appendLog(.info, "Flushed active connections via Clash API.")
        } catch {
            appendLog(.warning, "Connection flush failed: \(error.localizedDescription)")
        }

        if let target = loadedDaemonProfileTag ?? activeConfiguredProfile?.tag {
            nodeHealth[target] = NodeHealth(tag: target, state: .testing, lastChecked: Date())
            do {
                let ms = try await clashClient.testNodeDelay(tag: target, secret: apiSecret)
                nodeHealth[target] = NodeHealth(tag: target, state: .healthy(ms), lastChecked: Date())
            } catch {
                nodeHealth[target] = NodeHealth(tag: target, state: .unreachable(error.localizedDescription), lastChecked: Date())
            }
        }

        await refreshIPAddresses()

        if let exit = vpnExitIP, exit.isSuccess {
            watchdogConsecutiveFailures = 0
            statusBannerMessage = "Tunnel healthy via \(effectiveActiveNode ?? activeSelectorTarget) (\(exit.ip))."
            appendLog(.info, "Soft reconnect verified exit IP \(exit.ip).")
        } else {
            errorBannerMessage = "Active server failed probe. Click 'Next Server' to rotate or 'Restart Daemon'."
            appendLog(.warning, "Soft reconnect probe failed on \(effectiveActiveNode ?? activeSelectorTarget).")
        }
    }

    func hardRestartService() async {
        errorBannerMessage = nil
        isBusy = true
        busyLabel = "Restarting daemon (admin password required)…"
        defer { isBusy = false }

        do {
            _ = try await SystemInspector.restartService()
            appendLog(.info, "Daemon restart triggered; waiting for sing-box…")
            await waitForDaemonRecovery(timeoutSeconds: 40)
        } catch {
            errorBannerMessage = error.localizedDescription
            appendLog(.error, "Daemon restart failed: \(error.localizedDescription)")
        }
    }

    func applyActiveProfileToSystem() async {
        errorBannerMessage = nil
        guard let profile = activeConfiguredProfile else {
            errorBannerMessage = "Import at least one WireGuard .conf file before applying."
            return
        }

        isBusy = true
        busyLabel = "Validating single-tunnel config for \(profile.displayName)…"
        defer {
            isBusy = false
            store.removePendingConfig()
        }

        do {
            let bypass = (clashSnapshot?.activeSelectorTarget == "direct")
            let configData = try SingBoxConfigGenerator.generateJSON(
                activeProfile: profile,
                routedApps: state.routedApps,
                apiSecret: apiSecret,
                bypassDirect: bypass
            )
            let pendingURL = try store.writePendingConfig(configData)
            try await SystemInspector.preflightCheckIfReadable(configPath: pendingURL.path)

            busyLabel = "Authorizing & switching daemon to \(profile.displayName)…"
            _ = try await SystemInspector.applyConfig(pendingConfigPath: pendingURL.path)

            state.selectedDefault = profile.tag
            state.lastAppliedHash = currentFingerprint
            persistState()
            appendLog(.info, "Applied single-tunnel config for \(profile.tag) (\(profile.endpointDisplay)) with Codex helper + QUIC rules.")

            await waitForDaemonRecovery(timeoutSeconds: 40)
        } catch {
            errorBannerMessage = error.localizedDescription
            appendLog(.error, "Apply config failed: \(error.localizedDescription)")
        }
    }

    private func waitForDaemonRecovery(timeoutSeconds: Int) async {
        let start = Date()
        let deadline = start.addingTimeInterval(TimeInterval(timeoutSeconds))

        while Date() < deadline {
            let elapsed = Int(Date().timeIntervalSince(start))
            daemonStatus = await SystemInspector.inspectDaemonStatus()

            if daemonStatus.isWaitingForNetworkReady {
                busyLabel = "Waiting for network-readiness check (\(elapsed)s)…"
            } else if daemonStatus.isSingBoxRunning {
                busyLabel = "Connecting to Clash API & verifying exit IP…"
                await refreshAll(checkIP: true)
                if clashAPIReachable {
                    if let target = loadedDaemonProfileTag ?? activeConfiguredProfile?.tag {
                        nodeHealth[target] = NodeHealth(tag: target, state: .testing, lastChecked: Date())
                        if let ms = try? await clashClient.testNodeDelay(tag: target, secret: apiSecret) {
                            nodeHealth[target] = NodeHealth(tag: target, state: .healthy(ms), lastChecked: Date())
                        }
                    }
                    if let ip = vpnExitIP?.ip, !ip.isEmpty {
                        let country = vpnExitIP?.country.map { " (\($0))" } ?? ""
                        statusBannerMessage = "Connected via \(effectiveActiveNode ?? activeSelectorTarget) — Exit IP: \(ip)\(country)"
                    } else {
                        statusBannerMessage = "Service running in single-tunnel mode."
                    }
                    return
                }
            } else {
                busyLabel = "Waiting for LaunchDaemon (\(elapsed)s)…"
            }

            try? await Task.sleep(for: .seconds(1))
        }

        await refreshAll(checkIP: true)
        if !daemonStatus.isSingBoxRunning {
            errorBannerMessage = "Daemon is still starting or failed to start. Check Daemon Log for details."
        }
    }

    // MARK: - Profile & App Management

    func importConfFiles(urls: [URL]) {
        errorBannerMessage = nil
        var existingTags = Set(state.profiles.map(\.tag))
        var importedNames: [String] = []

        for url in urls {
            do {
                let parsed = try WireGuardParser.parseFile(at: url, existingTags: existingTags)
                if let dupIdx = state.profiles.firstIndex(where: {
                    $0.sourceFilename == parsed.sourceFilename ||
                    ($0.endpointHost == parsed.endpointHost && $0.endpointPort == parsed.endpointPort)
                }) {
                    var updated = parsed
                    updated.tag = state.profiles[dupIdx].tag
                    state.profiles[dupIdx] = updated
                } else {
                    existingTags.insert(parsed.tag)
                    state.profiles.append(parsed)
                }
                importedNames.append(parsed.displayName)
            } catch {
                errorBannerMessage = "Failed to import \(url.lastPathComponent): \(error.localizedDescription)"
                appendLog(.error, "Import error (\(url.lastPathComponent)): \(error.localizedDescription)")
            }
        }

        if !importedNames.isEmpty {
            if state.selectedDefault.isEmpty || state.selectedDefault == "auto-proton" {
                state.selectedDefault = ProfileStore.preferredInitialProfileTag(from: state.profiles)
            }
            persistState()
            statusBannerMessage = "Imported \(importedNames.joined(separator: ", ")). Click a server row to switch to it."
            appendLog(.info, "Imported WireGuard profile(s): \(importedNames.joined(separator: ", ")).")
        }
    }

    func removeProfile(_ profile: WireGuardProfile) {
        state.profiles.removeAll { $0.id == profile.id }
        nodeHealth.removeValue(forKey: profile.tag)
        if state.selectedDefault == profile.tag {
            state.selectedDefault = ProfileStore.preferredInitialProfileTag(from: state.profiles)
        }
        persistState()
        appendLog(.info, "Removed profile \(profile.displayName) (\(profile.tag)).")
    }

    func toggleAppRule(_ ruleID: UUID) {
        guard let idx = state.routedApps.firstIndex(where: { $0.id == ruleID }) else { return }
        state.routedApps[idx].enabled.toggle()
        persistState()
    }

    func addRoutedApp(url: URL) {
        let standardized = url.standardizedFileURL.path
        let appName = url.deletingPathExtension().lastPathComponent
        let escaped = NSRegularExpression.escapedPattern(for: standardized)
        let regex = "^\(escaped)/Contents/"

        if state.routedApps.contains(where: { $0.pathRegex == regex }) {
            statusBannerMessage = "\(appName) is already in the routed apps list."
            return
        }

        state.routedApps.append(RoutedAppRule(name: appName, pathRegex: regex, enabled: true))
        persistState()
        appendLog(.info, "Added routed app rule for \(appName). Click 'Apply to System' to update sing-box.")
    }

    func removeRoutedApp(_ rule: RoutedAppRule) {
        state.routedApps.removeAll { $0.id == rule.id }
        persistState()
    }

    func setWatchdogEnabled(_ enabled: Bool) {
        state.autoWatchdogEnabled = enabled
        watchdogConsecutiveFailures = 0
        persistState()
        appendLog(.info, "Auto-watchdog \(enabled ? "enabled" : "disabled").")
    }

    func loadDaemonLog() async {
        errorBannerMessage = nil
        do {
            daemonLogText = try await SystemInspector.readDaemonLog()
            appendLog(.info, "Loaded latest daemon service.log.")
        } catch {
            errorBannerMessage = error.localizedDescription
        }
    }

    func buildDiagnosticsSummary() -> String {
        var lines: [String] = [
            "Antigravity VPN Manager Diagnostics (\(ISO8601DateFormatter().string(from: Date())))",
            "Daemon loaded: \(daemonStatus.isLoaded), state: \(daemonStatus.launchState), PID: \(daemonStatus.pid.map(String.init) ?? "none"), proc: \(daemonStatus.processName)",
            "TUN: \(daemonStatus.tunInterface ?? "none") (\(daemonStatus.tunAddress ?? "-"))",
            "Physical route: \(daemonStatus.physicalInterface ?? "none") via \(daemonStatus.physicalGateway ?? "-")",
            "Whole-Mac ProtonVPN: \(daemonStatus.wholeMacProtonStatus)",
            "Clash API reachable: \(clashAPIReachable), multi-endpoint conflict: \(hasMultiEndpointConflict), active target: \(activeSelectorTarget), loaded tags: \(loadedDaemonTags)",
            "VPN Exit IP: \(vpnExitIP?.ip ?? "unavailable") (\(vpnExitIP?.country ?? "-")), Direct IP: \(directIP ?? "unavailable")",
            "Saved Profiles (\(state.profiles.count)):"
        ]
        for p in state.profiles {
            let healthStr: String
            switch nodeHealth[p.tag]?.state {
            case .healthy(let ms): healthStr = "\(ms) ms"
            case .unreachable(let err): healthStr = "unreachable (\(err))"
            case .testing: healthStr = "testing"
            default: healthStr = "untested"
            }
            let marker = (p.tag == loadedDaemonProfileTag) ? " [LOADED]" : ""
            lines.append("  - \(p.tag)\(marker) [\(p.displayName)] \(p.endpointDisplay) -> \(healthStr)")
        }
        lines.append("Routed Apps:")
        for app in state.routedApps {
            lines.append("  - [\(app.enabled ? "ON" : "OFF")] \(app.name): \(app.pathRegex)")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Periodic Watchdog (Active Single Tunnel Only)

    private func startPeriodicLoop() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self, !Task.isCancelled else { break }
                tick += 1

                if !self.isBusy {
                    await self.refreshAll(checkIP: false)
                    if self.state.autoWatchdogEnabled && tick % 4 == 0 {
                        await self.runWatchdogCheck()
                    }
                }
            }
        }
    }

    private func runWatchdogCheck() async {
        guard clashAPIReachable, !clashAPIUnauthorized, !isBusy, !hasMultiEndpointConflict else { return }
        guard activeSelectorTarget != "direct", let targetToTest = loadedDaemonProfileTag else { return }

        do {
            let ms = try await clashClient.testNodeDelay(tag: targetToTest, secret: apiSecret, timeoutMs: 5000)
            nodeHealth[targetToTest] = NodeHealth(tag: targetToTest, state: .healthy(ms), lastChecked: Date())
            watchdogConsecutiveFailures = 0
        } catch {
            nodeHealth[targetToTest] = NodeHealth(tag: targetToTest, state: .unreachable(error.localizedDescription), lastChecked: Date())
            watchdogConsecutiveFailures += 1
            appendLog(.warning, "Watchdog check failed for \(targetToTest) (\(watchdogConsecutiveFailures)/2).")

            if watchdogConsecutiveFailures >= 2 {
                watchdogConsecutiveFailures = 0
                try? await clashClient.flushAllConnections(secret: apiSecret)
                errorBannerMessage = "Active server \(targetToTest) timed out twice. Click 'Next Server' to switch."
                appendLog(.error, "Watchdog flushed stale connections on \(targetToTest); click 'Next Server' to rotate.")
            }
        }
    }

    private func persistState() {
        do {
            try store.saveState(state)
        } catch {
            appendLog(.error, "Failed to save state: \(error.localizedDescription)")
        }
    }

    private func appendLog(_ level: LogEntry.Level, _ message: String) {
        logs.insert(LogEntry(timestamp: Date(), level: level, message: message), at: 0)
        if logs.count > 200 {
            logs.removeLast(logs.count - 200)
        }
    }
}
