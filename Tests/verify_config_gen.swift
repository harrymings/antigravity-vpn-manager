import Foundation

@main
struct VerifyConfigGen {
    static func main() async {
        do {
            try await runChecks()
            print("ALL_VERIFICATION_CHECKS_PASSED")
        } catch {
            fputs("VERIFICATION_FAILED: \(error)\n", stderr)
            exit(1)
        }
    }

    static func runChecks() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ag_vpn_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Verify valid WireGuard .conf parsing with RFC 5737 documentation IPs
        let validConf = """
        [Interface]
        PrivateKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
        Address = 10.2.0.2/32
        DNS = 10.2.0.1

        [Peer]
        # US-FREE#01
        PublicKey = BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=
        AllowedIPs = 0.0.0.0/0, ::/0
        Endpoint = 198.51.100.10:51820
        PersistentKeepalive = 25
        """
        let confURL1 = tempDir.appendingPathComponent("wg-US-FREE-01.conf")
        try validConf.write(to: confURL1, atomically: true, encoding: .utf8)

        let p1 = try WireGuardParser.parseFile(at: confURL1, existingTags: [])
        print("Parsed profile 1: tag=\(p1.tag), name=\(p1.displayName), endpoint=\(p1.endpointDisplay), addr=\(p1.addresses), keepalive=\(p1.persistentKeepalive)")
        assertTrue(p1.tag == "US-FREE-01", "Expected tag US-FREE-01, got \(p1.tag)")
        assertTrue(p1.endpointHost == "198.51.100.10" && p1.endpointPort == 51820, "Unexpected endpoint")
        assertTrue(WireGuardParser.isValidWireGuardKey(p1.privateKey), "PrivateKey must be valid 32-byte base64")

        // 2. Verify redacted/placeholder PrivateKey is cleanly rejected
        let redactedConf = """
        [Interface]
        PrivateKey = *****
        Address = 10.2.0.2/32

        [Peer]
        # US-FREE#02
        PublicKey = CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC=
        AllowedIPs = 0.0.0.0/0
        Endpoint = 198.51.100.20:51820
        """
        let confURL2 = tempDir.appendingPathComponent("wg-US-FREE-02-redacted.conf")
        try redactedConf.write(to: confURL2, atomically: true, encoding: .utf8)

        var rejectedRedacted = false
        do {
            _ = try WireGuardParser.parseFile(at: confURL2, existingTags: [p1.tag])
        } catch WireGuardParseError.invalidKey(let field) {
            print("Properly rejected redacted config: invalidKey(\(field))")
            rejectedRedacted = true
        }
        assertTrue(rejectedRedacted, "Expected redacted PrivateKey config to be rejected")

        // 3. Verify ProfileStore migration of legacy v1.0 state.json (auto-proton + only 2 rules)
        let store = ProfileStore(supportDirectory: tempDir)
        let secret = try store.loadOrCreateAPISecret()
        assertTrue(secret.count >= 32, "API secret too short")

        let attrs = try FileManager.default.attributesOfItem(atPath: store.secretFileURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        assertTrue(perms == 0o600, "Expected 0600 permissions on api_secret, got \(String(perms, radix: 8))")

        let p2 = WireGuardProfile(
            tag: "US-FREE-02",
            displayName: "US-FREE#02",
            endpointHost: "198.51.100.20",
            endpointPort: 51820,
            publicKey: "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC=",
            privateKey: "DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD=",
            addresses: ["10.2.0.2/32"],
            persistentKeepalive: 25,
            sourceFilename: "wg-US-FREE-02.conf"
        )
        let legacyRules = [
            RoutedAppRule(name: "Antigravity", pathRegex: #"^/Applications/Antigravity\.app/Contents/"#, enabled: true),
            RoutedAppRule(name: "ChatGPT", pathRegex: #"^/Applications/ChatGPT\.app/Contents/"#, enabled: true)
        ]
        let legacyState = AppConfigState(
            profiles: [p1, p2],
            routedApps: legacyRules,
            selectedDefault: "auto-proton",
            autoWatchdogEnabled: true,
            lastAppliedHash: "oldhash"
        )
        try store.saveState(legacyState)

        let migratedResult = store.loadState()
        assertTrue(migratedResult.state.profiles.count == 2, "Migration must preserve all profiles")
        assertTrue(migratedResult.state.selectedDefault == "US-FREE-01", "Expected migration to select first profile US-FREE-01, got \(migratedResult.state.selectedDefault)")
        assertTrue(migratedResult.state.routedApps.count == 4, "Expected 4 default routed rules after migration, got \(migratedResult.state.routedApps.count)")
        assertTrue(migratedResult.state.routedApps.contains(where: { $0.pathRegex.contains(".codex") }), "Missing .codex helper rule")
        assertTrue(migratedResult.state.routedApps.contains(where: { $0.pathRegex.contains("Application Support/Codex") }), "Missing Codex runtime rule")
        assertTrue(migratedResult.state.lastAppliedHash == nil, "Migration must mark config as unapplied")
        print("Legacy v1.0 state migration verified cleanly: \(migratedResult.migratedNote ?? "")")

        // 4. Generate single-tunnel sing-box config and validate structure
        let cfgData = try SingBoxConfigGenerator.generateJSON(
            activeProfile: p2,
            routedApps: migratedResult.state.routedApps,
            apiSecret: secret
        )
        let jsonObj = try JSONSerialization.jsonObject(with: cfgData) as! [String: Any]
        let endpoints = jsonObj["endpoints"] as! [[String: Any]]
        let outbounds = jsonObj["outbounds"] as! [[String: Any]]
        let route = jsonObj["route"] as! [String: Any]
        let rules = route["rules"] as! [[String: Any]]

        assertTrue(endpoints.count == 1, "Single-tunnel mode must emit strictly 1 WireGuard endpoint, got \(endpoints.count)")
        assertTrue(!outbounds.contains(where: { ($0["type"] as? String) == "urltest" }), "urltest outbound must not be present")
        let selector = outbounds.first(where: { ($0["tag"] as? String) == "proton" })!
        assertTrue((selector["outbounds"] as? [String]) == ["US-FREE-02", "direct"], "Unexpected selector outbounds")
        assertTrue(rules.contains(where: { ($0["network"] as? String) == "udp" && ($0["port"] as? Int) == 443 && ($0["action"] as? String) == "reject" }), "Missing UDP/443 QUIC reject rule")

        let pendingURL = try store.writePendingConfig(cfgData)
        if let singBoxBin = SystemInspector.findReadableSingBoxBinary() {
            let checkRes = await ProcessRunner.run(executable: singBoxBin, arguments: ["check", "-c", pendingURL.path])
            if checkRes.exitCode != 0 {
                throw NSError(domain: "Verify", code: 2, userInfo: [NSLocalizedDescriptionKey: "sing-box check failed: \(checkRes.stderr)"])
            }
            print("sing-box check passed cleanly for single-tunnel + Codex helper + QUIC-reject config.")
        } else if let envBin = ProcessInfo.processInfo.environment["SING_BOX_BIN"], !envBin.isEmpty {
            throw NSError(domain: "Verify", code: 3, userInfo: [NSLocalizedDescriptionKey: "SING_BOX_BIN not executable: \(envBin)"])
        } else {
            print("No readable sing-box binary found in environment/default paths; skipped sing-box check.")
        }

        // 5. Conditional live daemon check when installed on host
        if FileManager.default.fileExists(atPath: "/Library/LaunchDaemons/local.chatgpt.proton-routing.plist") {
            let status = await SystemInspector.inspectDaemonStatus()
            print("Live daemon status: loaded=\(status.isLoaded), state=\(status.launchState), pid=\(status.pid.map(String.init) ?? "nil"), proc=\(status.processName)")
            assertTrue(status.isLoaded, "Expected local.chatgpt.proton-routing LaunchDaemon to be loaded")
        }
    }

    static func assertTrue(_ cond: Bool, _ msg: String) {
        if !cond {
            fputs("ASSERTION_FAILED: \(msg)\n", stderr)
            exit(1)
        }
    }
}
