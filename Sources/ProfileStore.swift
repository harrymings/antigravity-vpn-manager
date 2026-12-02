import Foundation
import Security

final class ProfileStore: @unchecked Sendable {
    let supportDirectory: URL
    let stateFileURL: URL
    let secretFileURL: URL
    let pendingConfigURL: URL

    init(supportDirectory: URL? = nil) {
        if let custom = supportDirectory {
            self.supportDirectory = custom
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.supportDirectory = appSupport.appendingPathComponent("AntigravityVPNManager", isDirectory: true)
        }
        self.stateFileURL = self.supportDirectory.appendingPathComponent("state.json")
        self.secretFileURL = self.supportDirectory.appendingPathComponent("api_secret")
        self.pendingConfigURL = self.supportDirectory.appendingPathComponent("pending-config.json")
    }

    func ensureDirectory() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: supportDirectory.path) {
            try fm.createDirectory(
                at: supportDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supportDirectory.path)
        }
    }

    func loadOrCreateAPISecret() throws -> String {
        try ensureDirectory()
        if FileManager.default.fileExists(atPath: secretFileURL.path),
           let existing = try? String(contentsOf: secretFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           existing.count >= 32 {
            return existing
        }

        var bytes = [UInt8](repeating: 0, count: 24)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let secret: String
        if status == errSecSuccess {
            secret = bytes.map { String(format: "%02x", $0) }.joined()
        } else {
            secret = UUID().uuidString.replacingOccurrences(of: "-", with: "")
                + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        }

        try writeRestricted(Data((secret + "\n").utf8), to: secretFileURL)
        return secret
    }

    func loadState() -> (state: AppConfigState, autoImportedFiles: [String], skippedFiles: [(filename: String, reason: String)], migratedNote: String?) {
        try? ensureDirectory()
        if FileManager.default.fileExists(atPath: stateFileURL.path),
           let data = try? Data(contentsOf: stateFileURL),
           let decoded = try? JSONDecoder().decode(AppConfigState.self, from: data) {
            let (migrated, note) = migrateStateIfNeeded(decoded)
            if migrated != decoded {
                try? saveState(migrated)
            }
            return (migrated, [], [], note)
        }

        // First run: discover existing WireGuard configs in ~/Documents
        var importedProfiles: [WireGuardProfile] = []
        var importedFilenames: [String] = []
        var skippedFiles: [(filename: String, reason: String)] = []
        var usedTags = Set<String>()

        let candidateDirs = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
        ]

        var candidateFiles: [URL] = []
        for dir in candidateDirs {
            if let contents = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) {
                let confs = contents
                    .filter { $0.pathExtension.lowercased() == "conf" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                candidateFiles.append(contentsOf: confs)
            }
        }

        for url in candidateFiles {
            do {
                let profile = try WireGuardParser.parseFile(at: url, existingTags: usedTags)
                usedTags.insert(profile.tag)
                importedProfiles.append(profile)
                importedFilenames.append(url.lastPathComponent)
            } catch {
                skippedFiles.append((filename: url.lastPathComponent, reason: error.localizedDescription))
            }
        }

        let defaultTag = Self.preferredInitialProfileTag(from: importedProfiles)
        let initial = AppConfigState(
            profiles: importedProfiles,
            routedApps: RoutedAppRule.defaults,
            selectedDefault: defaultTag,
            autoWatchdogEnabled: true,
            lastAppliedHash: nil
        )
        try? saveState(initial)
        return (initial, importedFilenames, skippedFiles, nil)
    }

    /// Migrates v1.0 states (which used `auto-proton` and lacked Codex helper rules) safely to single-tunnel mode.
    func migrateStateIfNeeded(_ state: AppConfigState) -> (AppConfigState, String?) {
        var updated = state
        var changes: [String] = []

        // 1. Add missing default helper rules (ChatGPT Codex Helpers & Codex Runtime Support)
        let existingRegexes = Set(updated.routedApps.map(\.pathRegex))
        for defRule in RoutedAppRule.defaults {
            if !existingRegexes.contains(defRule.pathRegex) {
                updated.routedApps.append(defRule)
                changes.append("added '\(defRule.name)'")
            }
        }

        // 2. Replace legacy `auto-proton` or missing profile tag with a concrete single profile tag
        let validTags = Set(updated.profiles.map(\.tag))
        if updated.selectedDefault == "auto-proton" ||
            (!updated.selectedDefault.isEmpty && updated.selectedDefault != "direct" && !validTags.contains(updated.selectedDefault)) ||
            updated.selectedDefault.isEmpty {
            let chosen = Self.preferredInitialProfileTag(from: updated.profiles)
            if chosen != updated.selectedDefault {
                updated.selectedDefault = chosen
                changes.append("switched default to single profile '\(chosen)'")
            }
        }

        if !changes.isEmpty {
            updated.lastAppliedHash = nil
            return (updated, "Migrated config: " + changes.joined(separator: ", "))
        }
        return (updated, nil)
    }

    static func preferredInitialProfileTag(from profiles: [WireGuardProfile]) -> String {
        profiles.first?.tag ?? ""
    }

    func saveState(_ state: AppConfigState) throws {
        try ensureDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try writeRestricted(data, to: stateFileURL)
    }

    func writePendingConfig(_ data: Data) throws -> URL {
        try ensureDirectory()
        try writeRestricted(data, to: pendingConfigURL)
        return pendingConfigURL
    }

    func removePendingConfig() {
        try? FileManager.default.removeItem(at: pendingConfigURL)
    }

    private func writeRestricted(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
