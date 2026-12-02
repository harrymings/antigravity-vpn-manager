import CryptoKit
import Foundation

enum SingBoxConfigError: LocalizedError {
    case noProfiles
    case serializationFailed

    var errorDescription: String? {
        switch self {
        case .noProfiles:
            return "At least one WireGuard profile is required to generate sing-box config."
        case .serializationFailed:
            return "Failed to serialize sing-box JSON configuration."
        }
    }
}

enum SingBoxConfigGenerator {
    static let clashAPIPort = 19090
    static let probeProxyPort = 18089
    static let probeUsername = "probe"

    /// Generates a single-tunnel sing-box 1.14.2 configuration JSON.
    /// Emits strictly 1 WireGuard endpoint to avoid ProtonVPN Free 1-connection-per-account conflicts,
    /// routes helper subprocesses, and rejects UDP/443 QUIC for routed apps so TCP/HTTP2 is used reliably.
    static func generateJSON(
        activeProfile: WireGuardProfile,
        routedApps: [RoutedAppRule],
        apiSecret: String,
        bypassDirect: Bool = false
    ) throws -> Data {
        var peer: [String: Any] = [
            "address": activeProfile.endpointHost,
            "port": activeProfile.endpointPort,
            "public_key": activeProfile.publicKey,
            "allowed_ips": activeProfile.allowedIPs,
            "persistent_keepalive_interval": activeProfile.persistentKeepalive
        ]
        if let psk = activeProfile.presharedKey, !psk.isEmpty {
            peer["pre_shared_key"] = psk
        }

        var endpoint: [String: Any] = [
            "type": "wireguard",
            "tag": activeProfile.tag,
            "system": false,
            "address": activeProfile.addresses,
            "private_key": activeProfile.privateKey,
            "peers": [peer]
        ]
        if let mtu = activeProfile.mtu {
            endpoint["mtu"] = mtu
        }

        let enabledRegexes = routedApps
            .filter(\.enabled)
            .map(\.pathRegex)

        var routeRules: [[String: Any]] = [
            [
                "ip_version": 6,
                "action": "reject",
                "no_drop": true
            ],
            [
                "inbound": ["vpn-probe"],
                "action": "route",
                "outbound": "proton"
            ],
            [
                "ip_is_private": true,
                "action": "route",
                "outbound": "direct"
            ]
        ]

        if !enabledRegexes.isEmpty {
            // Reject UDP/443 QUIC for routed apps to prevent stalled HTTP/3 streams over WireGuard
            routeRules.append([
                "network": "udp",
                "port": 443,
                "process_path_regex": enabledRegexes,
                "action": "reject",
                "no_drop": true
            ])
            routeRules.append([
                "process_path_regex": enabledRegexes,
                "action": "route",
                "outbound": "proton"
            ])
        }

        let root: [String: Any] = [
            "log": [
                "level": "info",
                "timestamp": true
            ],
            "experimental": [
                "clash_api": [
                    "external_controller": "127.0.0.1:\(clashAPIPort)",
                    "secret": apiSecret
                ]
            ],
            "dns": [
                "servers": [
                    [
                        "type": "local",
                        "tag": "local"
                    ]
                ],
                "final": "local"
            ],
            "inbounds": [
                [
                    "type": "tun",
                    "tag": "app-tun",
                    "address": [
                        "172.30.254.1/30",
                        "fdfe:dcba:9876::1/126"
                    ],
                    "mtu": 1400,
                    "auto_route": true,
                    "strict_route": false,
                    "stack": "mixed"
                ],
                [
                    "type": "mixed",
                    "tag": "vpn-probe",
                    "listen": "127.0.0.1",
                    "listen_port": probeProxyPort,
                    "users": [
                        [
                            "username": probeUsername,
                            "password": apiSecret
                        ]
                    ]
                ]
            ],
            "endpoints": [endpoint],
            "outbounds": [
                [
                    "type": "direct",
                    "tag": "direct"
                ],
                [
                    "type": "selector",
                    "tag": "proton",
                    "outbounds": [activeProfile.tag, "direct"],
                    "default": bypassDirect ? "direct" : activeProfile.tag
                ]
            ],
            "route": [
                "auto_detect_interface": true,
                "rules": routeRules,
                "final": "direct"
            ]
        ]

        let data = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        var out = data
        out.append(0x0A)
        return out
    }

    /// Computes a stable SHA-256 fingerprint of the active profile + routed apps to detect unapplied changes.
    static func configFingerprint(
        activeProfile: WireGuardProfile?,
        routedApps: [RoutedAppRule]
    ) -> String {
        struct Input: Codable {
            let activeProfile: WireGuardProfile?
            let routedApps: [RoutedAppRule]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(Input(activeProfile: activeProfile, routedApps: routedApps)) else {
            return UUID().uuidString
        }
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
