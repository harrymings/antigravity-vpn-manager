import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @ObservedObject var vm: VPNManagerViewModel
    @State private var showDiagnostics = true
    @State private var logTab = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                statusHeaderCard
                bannersSection
                actionToolbar
                profilesSection
                routedAppsSection
                diagnosticsSection
            }
            .padding(20)
        }
        .frame(minWidth: 760, minHeight: 640)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Top Status Card

    private var statusHeaderCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Circle()
                    .fill(healthColor)
                    .frame(width: 12, height: 12)
                    .shadow(color: healthColor.opacity(0.5), radius: 4)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("Antigravity & ChatGPT Split-VPN")
                            .font(.headline)
                        Text(vm.overallHealth.title)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(healthColor.opacity(0.16))
                            .foregroundStyle(healthColor)
                            .clipShape(Capsule())
                    }
                    Text("Daemon: \(daemonSummaryText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    Task { await vm.refreshAll(checkIP: true) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(vm.isBusy)
            }

            Divider()

            HStack(spacing: 20) {
                metricBlock(
                    title: "Active VPN Node",
                    value: activeNodeDisplay,
                    subtitle: vm.hasMultiEndpointConflict ? "Multi-tunnel conflict!" : (vm.clashAPIReachable ? "Single-tunnel safe mode" : "Legacy static config")
                )

                Divider().frame(height: 36)

                metricBlock(
                    title: "VPN Exit IP",
                    value: vpnExitIPDisplay,
                    subtitle: vpnExitSubtitle
                )

                Divider().frame(height: 36)

                metricBlock(
                    title: "Direct Mac IP",
                    value: vm.directIP ?? "—",
                    subtitle: physicalRouteSubtitle
                )

                Divider().frame(height: 36)

                metricBlock(
                    title: "TUN Interface",
                    value: vm.daemonStatus.tunInterface ?? "None",
                    subtitle: vm.daemonStatus.tunAddress ?? "Not active"
                )
            }
        }
        .padding(16)
        .background(.background.secondary)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func metricBlock(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Text(value)
                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                .lineLimit(1)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Contextual Banners

    @ViewBuilder
    private var bannersSection: some View {
        if vm.isBusy {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text(vm.busyLabel)
                    .font(.subheadline.weight(.medium))
                Spacer()
            }
            .padding(12)
            .background(Color.accentColor.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }

        if vm.daemonStatus.isWholeMacProtonActive {
            bannerView(
                icon: "exclamationmark.triangle.fill",
                color: .red,
                title: "Whole-Mac ProtonVPN app is currently connected",
                message: "Disconnect the standalone ProtonVPN app so it doesn't conflict with per-app split routing."
            )
        }

        if vm.hasMultiEndpointConflict {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Multi-Tunnel Conflict Detected (ProtonVPN Free 1-Session Limit)")
                        .font(.subheadline.weight(.semibold))
                    Text("The daemon currently has \(vm.loadedDaemonTags.count) simultaneous WireGuard endpoints loaded, causing ProtonVPN Free to kick connections (SSL_ERROR_SYSCALL / timeouts). Apply the Single-Tunnel Fix to connect strictly one server at a time, route ChatGPT/Codex helpers, and disable broken QUIC.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Apply Single-Tunnel Fix") {
                    Task { await vm.applyActiveProfileToSystem() }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(vm.isBusy || vm.state.profiles.isEmpty)
            }
            .padding(12)
            .background(Color.red.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.red.opacity(0.35), lineWidth: 1)
            )
        } else if vm.needsUpgradeToSingleTunnel {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Upgrade Required for Control API & Codex Helper Routing")
                        .font(.subheadline.weight(.semibold))
                    Text("Apply the single-tunnel config once to enable instant status checks, Codex helper routing, and QUIC TCP fallback.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Apply Single-Tunnel Fix") {
                    Task { await vm.applyActiveProfileToSystem() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(vm.isBusy || vm.state.profiles.isEmpty)
            }
            .padding(12)
            .background(Color.orange.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.orange.opacity(0.35), lineWidth: 1)
            )
        } else if vm.hasUnappliedChanges {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "doc.badge.gearshape")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Unapplied Profile or App Rule Changes")
                        .font(.subheadline.weight(.semibold))
                    Text("Click 'Apply to System' to write the updated sing-box configuration and reload the daemon.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Apply to System") {
                    Task { await vm.applyActiveProfileToSystem() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(vm.isBusy || vm.state.profiles.isEmpty)
            }
            .padding(12)
            .background(Color.accentColor.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }

        if let err = vm.errorBannerMessage {
            bannerView(
                icon: "xmark.octagon.fill",
                color: .red,
                title: "Action Error",
                message: err,
                dismissAction: { vm.errorBannerMessage = nil }
            )
        } else if let statusMsg = vm.statusBannerMessage {
            bannerView(
                icon: "checkmark.circle.fill",
                color: .green,
                title: "Status",
                message: statusMsg,
                dismissAction: { vm.statusBannerMessage = nil }
            )
        }
    }

    private func bannerView(
        icon: String,
        color: Color,
        title: String,
        message: String,
        dismissAction: (() -> Void)? = nil
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .font(.body)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            if let dismissAction {
                Button {
                    dismissAction()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(color.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Action Toolbar

    private var actionToolbar: some View {
        HStack(spacing: 10) {
            Button {
                Task { await vm.softReconnect() }
            } label: {
                Label("Soft Reconnect", systemImage: "bolt.horizontal.circle")
            }
            .buttonStyle(.borderedProminent)
            .disabled(vm.isBusy)

            Button {
                Task { await vm.switchToNextProfile() }
            } label: {
                Label("Next Server", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(vm.isBusy || vm.state.profiles.count < 2)

            Button {
                Task { await vm.testActiveNode() }
            } label: {
                Label("Test Active Node", systemImage: "speedometer")
            }
            .disabled(vm.isBusy || !vm.clashAPIReachable)

            Button {
                Task { await vm.hardRestartService() }
            } label: {
                Label("Restart Daemon", systemImage: "power.circle")
            }
            .disabled(vm.isBusy)

            Spacer()

            Toggle(isOn: Binding(
                get: { vm.state.autoWatchdogEnabled },
                set: { vm.setWatchdogEnabled($0) }
            )) {
                Text("Auto-Watchdog (60s)")
                    .font(.subheadline)
            }
            .toggleStyle(.switch)
        }
    }

    // MARK: - VPN Profiles Section

    private var profilesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("WireGuard VPN Servers")
                        .font(.headline)
                    Text("Single-tunnel mode (ProtonVPN Free safe): only the active server connects at a time.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    openWireGuardImporter()
                } label: {
                    Label("Import WireGuard .conf…", systemImage: "plus.circle")
                }
                .disabled(vm.isBusy)

                Button {
                    Task { await vm.applyActiveProfileToSystem() }
                } label: {
                    Label("Apply to System", systemImage: "checkmark.shield")
                }
                .disabled(vm.isBusy || vm.state.profiles.isEmpty)
            }

            VStack(spacing: 0) {
                ForEach(vm.state.profiles) { profile in
                    profileRow(profile)
                    Divider()
                }

                directBypassRow
            }
            .background(.background.secondary)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private func profileRow(_ profile: WireGuardProfile) -> some View {
        let isLoadedInDaemon = (vm.loadedDaemonProfileTag == profile.tag)
        let isSelectedProfile = (vm.activeConfiguredProfile?.tag == profile.tag)
        let isActiveTunnel = isLoadedInDaemon && vm.activeSelectorTarget != "direct"

        return HStack(spacing: 12) {
            Button {
                Task { await vm.selectProfile(profile) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: isSelectedProfile ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isActiveTunnel ? Color.green : (isSelectedProfile ? Color.accentColor : Color.secondary))

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(profile.displayName)
                                .font(.subheadline.weight(isSelectedProfile ? .semibold : .regular))
                                .foregroundStyle(.primary)
                            if isActiveTunnel {
                                Text("CONNECTED")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.green.opacity(0.18))
                                    .foregroundStyle(Color.green)
                                    .clipShape(Capsule())
                            } else if isSelectedProfile {
                                Text("SELECTED")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.18))
                                    .foregroundStyle(Color.accentColor)
                                    .clipShape(Capsule())
                            } else {
                                Text("STANDBY")
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.12))
                                    .foregroundStyle(.secondary)
                                    .clipShape(Capsule())
                            }
                        }
                        Text("Tag: \(profile.tag) • \(profile.sourceFilename)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text(profile.endpointDisplay)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)

                    if let latencyState = vm.nodeHealth[profile.tag]?.state {
                        latencyPill(latencyState)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(vm.isBusy)

            if vm.state.profiles.count > 1 {
                Button(role: .destructive) {
                    vm.removeProfile(profile)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove this profile")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isSelectedProfile ? Color.accentColor.opacity(0.06) : Color.clear)
    }

    private var directBypassRow: some View {
        let isBypassing = (vm.activeSelectorTarget == "direct")
        return HStack(spacing: 12) {
            Button {
                Task { await vm.selectDirectBypass() }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: isBypassing ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isBypassing ? Color.orange : Color.secondary)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Direct (Bypass VPN)")
                                .font(.subheadline.weight(isBypassing ? .semibold : .regular))
                                .foregroundStyle(.primary)
                            if isBypassing {
                                Text("BYPASSING")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.18))
                                    .foregroundStyle(Color.orange)
                                    .clipShape(Capsule())
                            }
                        }
                        Text("Temporarily send Antigravity & ChatGPT direct without stopping the daemon")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text("No tunnel")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(vm.isBusy || !vm.clashAPIReachable)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isBypassing ? Color.orange.opacity(0.06) : Color.clear)
    }

    @ViewBuilder
    private func latencyPill(_ state: NodeHealthState) -> some View {
        switch state {
        case .unknown:
            Text("Untested")
                .font(.caption2)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.14))
                .foregroundStyle(.secondary)
                .clipShape(Capsule())
        case .testing:
            ProgressView()
                .controlSize(.mini)
                .frame(width: 52)
        case .healthy(let ms):
            let color: Color = ms < 400 ? .green : (ms < 1000 ? .orange : .yellow)
            Text("\(ms) ms")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(color.opacity(0.18))
                .foregroundStyle(color)
                .clipShape(Capsule())
        case .unreachable:
            Text("Timeout")
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.red.opacity(0.18))
                .foregroundStyle(.red)
                .clipShape(Capsule())
        }
    }

    // MARK: - Routed Apps Section

    private var routedAppsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Apps Routed Through VPN")
                    .font(.headline)
                Spacer()
                Button {
                    openAppPicker()
                } label: {
                    Label("Add App…", systemImage: "app.badge.checkmark")
                }
                .disabled(vm.isBusy)
            }

            VStack(spacing: 0) {
                ForEach(vm.state.routedApps) { rule in
                    HStack(spacing: 12) {
                        Toggle("", isOn: Binding(
                            get: { rule.enabled },
                            set: { _ in vm.toggleAppRule(rule.id) }
                        ))
                        .labelsHidden()

                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.name)
                                .font(.subheadline.weight(.medium))
                            Text(rule.pathRegex)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if !isBuiltInRule(rule.name) {
                            Button(role: .destructive) {
                                vm.removeRoutedApp(rule)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)

                    if rule.id != vm.state.routedApps.last?.id {
                        Divider()
                    }
                }
            }
            .background(.background.secondary)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private func isBuiltInRule(_ name: String) -> Bool {
        ["Antigravity", "ChatGPT", "ChatGPT Codex Helpers", "Codex Runtime Support"].contains(name)
    }

    // MARK: - Diagnostics & Logs

    private var diagnosticsSection: some View {
        DisclosureGroup("Diagnostics & Logs", isExpanded: $showDiagnostics) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("Log Source", selection: $logTab) {
                        Text("App Activity").tag(0)
                        Text("Daemon service.log").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 280)

                    Spacer()

                    if logTab == 1 {
                        Button("Load Daemon Log (Admin)") {
                            Task { await vm.loadDaemonLog() }
                        }
                    }

                    Button {
                        let summary = vm.buildDiagnosticsSummary()
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(summary, forType: .string)
                        vm.statusBannerMessage = "Diagnostics copied to clipboard."
                    } label: {
                        Label("Copy Diagnostics", systemImage: "doc.on.doc")
                    }
                }

                if logTab == 0 {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(vm.logs) { entry in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(Self.timeFormatter.string(from: entry.timestamp))
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Text(entry.level.rawValue)
                                        .font(.system(.caption2, design: .monospaced).weight(.bold))
                                        .foregroundStyle(colorForLogLevel(entry.level))
                                        .frame(width: 42, alignment: .leading)
                                    Text(entry.message)
                                        .font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                    }
                    .frame(height: 150)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    ScrollView {
                        Text(vm.daemonLogText.isEmpty ? "Click 'Load Daemon Log (Admin)' to view /Library/Application Support/ChatGPTProtonRouting/service.log." : vm.daemonLogText)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .textSelection(.enabled)
                    }
                    .frame(height: 150)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.top, 8)
        }
    }

    // MARK: - Helpers

    private func openWireGuardImporter() {
        let panel = NSOpenPanel()
        panel.title = "Import WireGuard Configuration (.conf)"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "conf") ?? .plainText]
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        if panel.runModal() == .OK {
            vm.importConfFiles(urls: panel.urls)
        }
    }

    private func openAppPicker() {
        let panel = NSOpenPanel()
        panel.title = "Choose macOS Application to Route Through VPN"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url {
            vm.addRoutedApp(url: url)
        }
    }

    private var healthColor: Color {
        switch vm.overallHealth {
        case .connectedHealthy: return .green
        case .needsUpgrade, .starting, .degraded: return .orange
        case .down: return .red
        }
    }

    private var daemonSummaryText: String {
        if let pid = vm.daemonStatus.pid {
            let name = vm.daemonStatus.processName.isEmpty ? "running" : vm.daemonStatus.processName
            return "\(name) (PID \(pid), uptime \(vm.daemonStatus.uptime))"
        }
        return vm.daemonStatus.launchState
    }

    private var activeNodeDisplay: String {
        if !vm.clashAPIReachable {
            return vm.daemonStatus.isSingBoxRunning ? "Legacy Static" : "Offline"
        }
        if let resolved = vm.effectiveActiveNode {
            return resolved
        }
        return vm.activeSelectorTarget
    }

    private var vpnExitIPDisplay: String {
        if vm.isCheckingExitIP { return "Checking…" }
        if let exit = vm.vpnExitIP {
            return exit.isSuccess ? exit.ip : "Error"
        }
        return vm.clashAPIReachable ? "—" : "Needs upgrade"
    }

    private var vpnExitSubtitle: String {
        if let exit = vm.vpnExitIP {
            if exit.isSuccess {
                let parts = [exit.country, exit.isp].compactMap { $0 }
                return parts.isEmpty ? "Routed via tunnel" : parts.joined(separator: " • ")
            }
            return exit.error ?? "Probe failed"
        }
        return "Probe port 18089"
    }

    private var physicalRouteSubtitle: String {
        let iface = vm.daemonStatus.physicalInterface ?? "—"
        let gw = vm.daemonStatus.physicalGateway ?? "—"
        return "Interface \(iface) via \(gw)"
    }

    private func colorForLogLevel(_ level: LogEntry.Level) -> Color {
        switch level {
        case .info: return .secondary
        case .warning: return .orange
        case .error: return .red
        }
    }

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()
}
