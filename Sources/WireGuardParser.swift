import Foundation

enum WireGuardParseError: LocalizedError {
    case emptyFile
    case missingField(String)
    case invalidKey(String)
    case invalidEndpoint(String)
    case invalidPort(String)

    var errorDescription: String? {
        switch self {
        case .emptyFile:
            return "The WireGuard config file is empty."
        case .missingField(let field):
            return "Missing required WireGuard field: \(field)"
        case .invalidKey(let field):
            return "\(field) is missing or not a valid 32-byte base64 WireGuard key (note: ProtonVPN hides PrivateKey on re-downloads)."
        case .invalidEndpoint(let value):
            return "Invalid WireGuard Endpoint format: \(value)"
        case .invalidPort(let value):
            return "Invalid WireGuard port: \(value)"
        }
    }
}

enum WireGuardParser {
    /// Parses a standard WireGuard `.conf` file into a `WireGuardProfile`.
    /// Private keys are kept in memory/state and never logged.
    static func parse(
        content: String,
        sourceFilename: String,
        existingTags: Set<String> = []
    ) throws -> WireGuardProfile {
        let lines = content.components(separatedBy: .newlines)
        guard !lines.isEmpty else { throw WireGuardParseError.emptyFile }

        enum Section {
            case none
            case interface
            case peer
        }

        var section: Section = .none
        var privateKey: String?
        var addressesRaw: String?
        var mtu: Int?
        var publicKey: String?
        var presharedKey: String?
        var endpointRaw: String?
        var allowedIPsRaw: String?
        var persistentKeepalive = 25
        var peerCommentName: String?

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            if trimmed.hasPrefix("#") || trimmed.hasPrefix(";") {
                let comment = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                if section == .peer, peerCommentName == nil, !comment.isEmpty, !comment.contains("=") {
                    peerCommentName = comment
                }
                continue
            }

            let lower = trimmed.lowercased()
            if lower == "[interface]" {
                section = .interface
                continue
            } else if lower == "[peer]" {
                section = .peer
                continue
            }

            // Strip inline comments only if preceded by whitespace
            let codePart: String
            if let hashRange = trimmed.range(of: #"\s+#"#, options: .regularExpression) {
                codePart = String(trimmed[..<hashRange.lowerBound])
            } else {
                codePart = trimmed
            }

            guard let eqIndex = codePart.firstIndex(of: "=") else { continue }
            let key = codePart[..<eqIndex].trimmingCharacters(in: .whitespaces).lowercased()
            let val = codePart[codePart.index(after: eqIndex)...].trimmingCharacters(in: .whitespaces)

            switch (section, key) {
            case (.interface, "privatekey"):
                privateKey = val
            case (.interface, "address"):
                addressesRaw = val
            case (.interface, "mtu"):
                mtu = Int(val)
            case (.peer, "publickey"):
                publicKey = val
            case (.peer, "presharedkey"):
                if !val.isEmpty { presharedKey = val }
            case (.peer, "endpoint"):
                endpointRaw = val
            case (.peer, "allowedips"):
                allowedIPsRaw = val
            case (.peer, "persistentkeepalive"):
                if let parsed = Int(val), parsed >= 0 {
                    persistentKeepalive = parsed
                }
            default:
                break
            }
        }

        guard let priv = privateKey, !priv.isEmpty else {
            throw WireGuardParseError.missingField("PrivateKey")
        }
        guard isValidWireGuardKey(priv) else {
            throw WireGuardParseError.invalidKey("PrivateKey")
        }
        guard let pub = publicKey, !pub.isEmpty else {
            throw WireGuardParseError.missingField("PublicKey")
        }
        guard isValidWireGuardKey(pub) else {
            throw WireGuardParseError.invalidKey("PublicKey")
        }
        if let psk = presharedKey, !isValidWireGuardKey(psk) {
            throw WireGuardParseError.invalidKey("PresharedKey")
        }
        guard let addrStr = addressesRaw, !addrStr.isEmpty else {
            throw WireGuardParseError.missingField("Address")
        }
        guard let endpointStr = endpointRaw, !endpointStr.isEmpty else {
            throw WireGuardParseError.missingField("Endpoint")
        }

        let allAddresses = addrStr
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // Prefer IPv4 CIDRs when present to match ipv4-trial.json behavior
        let ipv4Addresses = allAddresses.filter { !$0.contains(":") }
        let selectedAddresses = ipv4Addresses.isEmpty ? allAddresses : ipv4Addresses
        guard !selectedAddresses.isEmpty else {
            throw WireGuardParseError.missingField("Address")
        }

        let (host, port) = try parseEndpoint(endpointStr)

        let allowedIPs: [String]
        if let rawAllowed = allowedIPsRaw, !rawAllowed.isEmpty {
            allowedIPs = rawAllowed
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        } else {
            allowedIPs = ["0.0.0.0/0", "::/0"]
        }

        let stem = URL(fileURLWithPath: sourceFilename).deletingPathExtension().lastPathComponent
        let friendlyName = peerCommentName ?? stem
        let baseTag = sanitizeTag(friendlyName.isEmpty ? stem : friendlyName)
        let uniqueTag = deduplicateTag(baseTag, existing: existingTags)

        return WireGuardProfile(
            tag: uniqueTag,
            displayName: friendlyName,
            endpointHost: host,
            endpointPort: port,
            publicKey: pub,
            privateKey: priv,
            presharedKey: presharedKey,
            addresses: selectedAddresses,
            allowedIPs: allowedIPs,
            persistentKeepalive: persistentKeepalive,
            mtu: mtu,
            sourceFilename: sourceFilename
        )
    }

    static func isValidWireGuardKey(_ value: String) -> Bool {
        guard let decoded = Data(base64Encoded: value) else { return false }
        return decoded.count == 32
    }

    static func parseFile(at url: URL, existingTags: Set<String> = []) throws -> WireGuardProfile {
        let content = try String(contentsOf: url, encoding: .utf8)
        return try parse(content: content, sourceFilename: url.lastPathComponent, existingTags: existingTags)
    }

    private static func parseEndpoint(_ raw: String) throws -> (String, Int) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("[") {
            guard let closeBracket = trimmed.firstIndex(of: "]") else {
                throw WireGuardParseError.invalidEndpoint(raw)
            }
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeBracket])
            let after = trimmed[trimmed.index(after: closeBracket)...]
            guard after.hasPrefix(":") else {
                throw WireGuardParseError.invalidEndpoint(raw)
            }
            let portStr = String(after.dropFirst())
            guard let port = Int(portStr), (1...65535).contains(port) else {
                throw WireGuardParseError.invalidPort(portStr)
            }
            return (host, port)
        } else {
            guard let colon = trimmed.lastIndex(of: ":") else {
                throw WireGuardParseError.invalidEndpoint(raw)
            }
            let host = String(trimmed[..<colon])
            let portStr = String(trimmed[trimmed.index(after: colon)...])
            guard !host.isEmpty else {
                throw WireGuardParseError.invalidEndpoint(raw)
            }
            guard let port = Int(portStr), (1...65535).contains(port) else {
                throw WireGuardParseError.invalidPort(portStr)
            }
            return (host, port)
        }
    }

    static func sanitizeTag(_ raw: String) -> String {
        let mapped = raw.map { ch -> Character in
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_") {
                return ch
            }
            return "-"
        }
        var result = String(mapped)
        while result.contains("--") {
            result = result.replacingOccurrences(of: "--", with: "-")
        }
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        if result.isEmpty || result == "direct" || result == "auto-proton" || result == "proton" {
            result = "wg-\(result.isEmpty ? "node" : result)"
        }
        return result
    }

    private static func deduplicateTag(_ base: String, existing: Set<String>) -> String {
        if !existing.contains(base) { return base }
        var idx = 2
        while existing.contains("\(base)-\(idx)") {
            idx += 1
        }
        return "\(base)-\(idx)"
    }
}
