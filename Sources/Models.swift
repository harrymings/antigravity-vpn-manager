import Foundation

struct WireGuardProfile: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var tag: String
    var displayName: String
    var endpointHost: String
    var endpointPort: Int
    var publicKey: String
    var privateKey: String
    var presharedKey: String?
    var addresses: [String]
    var allowedIPs: [String]
    var persistentKeepalive: Int
    var mtu: Int?
    var sourceFilename: String

    init(
        id: UUID = UUID(),
        tag: String,
        displayName: String,
        endpointHost: String,
        endpointPort: Int,
        publicKey: String,
        privateKey: String,
        presharedKey: String? = nil,
        addresses: [String],
        allowedIPs: [String] = ["0.0.0.0/0", "::/0"],
        persistentKeepalive: Int = 25,
        mtu: Int? = nil,
        sourceFilename: String
    ) {
        self.id = id
        self.tag = tag
        self.displayName = displayName
        self.endpointHost = endpointHost
        self.endpointPort = endpointPort
        self.publicKey = publicKey
        self.privateKey = privateKey
        self.presharedKey = presharedKey
        self.addresses = addresses
        self.allowedIPs = allowedIPs
        self.persistentKeepalive = persistentKeepalive
        self.mtu = mtu
        self.sourceFilename = sourceFilename
    }

    var endpointDisplay: String {
        if endpointHost.contains(":") {
            return "[\(endpointHost)]:\(endpointPort)"
        }
        return "\(endpointHost):\(endpointPort)"
    }
}

struct RoutedAppRule: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var pathRegex: String
    var enabled: Bool

    init(id: UUID = UUID(), name: String, pathRegex: String, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.pathRegex = pathRegex
        self.enabled = enabled
    }

    static var defaults: [RoutedAppRule] {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let escapedHome = NSRegularExpression.escapedPattern(for: home)
        return [
            RoutedAppRule(
                name: "Antigravity",
                pathRegex: #"^/Applications/Antigravity\.app/Contents/"#,
                enabled: true
            ),
            RoutedAppRule(
                name: "ChatGPT",
                pathRegex: #"^/Applications/ChatGPT\.app/Contents/"#,
                enabled: true
            ),
            RoutedAppRule(
                name: "ChatGPT Codex Helpers",
                pathRegex: "^\(escapedHome)/\\.codex/",
                enabled: true
            ),
            RoutedAppRule(
                name: "Codex Runtime Support",
                pathRegex: "^\(escapedHome)/Library/Application Support/Codex/",
                enabled: true
            )
        ]
    }
}

struct DaemonStatus: Equatable, Sendable {
    var isLoaded: Bool = false
    var launchState: String = "unknown"
    var pid: Int?
    var processName: String = ""
    var uptime: String = ""
    var runsCount: Int = 0
    var tunInterface: String?
    var tunAddress: String?
    var physicalInterface: String?
    var physicalGateway: String?
    var wholeMacProtonStatus: String = "Disconnected"
    var lastChecked: Date = Date()

    var isSingBoxRunning: Bool {
        pid != nil && processName.localizedCaseInsensitiveContains("sing-box")
    }

    var isWaitingForNetworkReady: Bool {
        pid != nil && !isSingBoxRunning && (processName.contains("zsh") || processName.contains("sleep"))
    }

    var isWholeMacProtonActive: Bool {
        let lower = wholeMacProtonStatus.lowercased()
        return lower.contains("connected") && !lower.contains("disconnected")
    }
}

enum NodeHealthState: Equatable, Sendable {
    case unknown
    case testing
    case healthy(Int)
    case unreachable(String)
}

struct NodeHealth: Equatable, Sendable {
    var tag: String
    var state: NodeHealthState = .unknown
    var lastChecked: Date?
}

struct ExitIPResult: Equatable, Sendable {
    var ip: String
    var country: String?
    var isp: String?
    var checkedAt: Date
    var error: String?

    var isSuccess: Bool {
        error == nil && !ip.isEmpty
    }
}

struct AppConfigState: Codable, Equatable, Sendable {
    var profiles: [WireGuardProfile]
    var routedApps: [RoutedAppRule]
    var selectedDefault: String
    var autoWatchdogEnabled: Bool
    var lastAppliedHash: String?

    init(
        profiles: [WireGuardProfile] = [],
        routedApps: [RoutedAppRule] = RoutedAppRule.defaults,
        selectedDefault: String = "",
        autoWatchdogEnabled: Bool = true,
        lastAppliedHash: String? = nil
    ) {
        self.profiles = profiles
        self.routedApps = routedApps
        self.selectedDefault = selectedDefault
        self.autoWatchdogEnabled = autoWatchdogEnabled
        self.lastAppliedHash = lastAppliedHash
    }
}

struct LogEntry: Identifiable, Equatable, Sendable {
    enum Level: String, Sendable {
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"
    }

    let id = UUID()
    let timestamp: Date
    let level: Level
    let message: String
}

enum TunnelHealthSummary: Equatable, Sendable {
    case connectedHealthy
    case needsUpgrade
    case starting
    case degraded
    case down

    var title: String {
        switch self {
        case .connectedHealthy: return "Healthy"
        case .needsUpgrade: return "Upgrade Required"
        case .starting: return "Starting…"
        case .degraded: return "Degraded"
        case .down: return "Stopped"
        }
    }
}
