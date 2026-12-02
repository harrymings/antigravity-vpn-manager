import Foundation

struct ClashProxySnapshot: Sendable {
    var activeSelectorTarget: String?
    var availableTargets: [String]
    var autoResolvedTarget: String?
    var latestDelays: [String: Int]
}

enum ClashAPIError: LocalizedError {
    case unreachable
    case unauthorized
    case httpError(Int, String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .unreachable:
            return "Clash API (127.0.0.1:\(SingBoxConfigGenerator.clashAPIPort)) is not reachable."
        case .unauthorized:
            return "Clash API rejected the local secret token. Click 'Apply Multi-VPN Config' to sync."
        case .httpError(let code, let body):
            return "Clash API returned HTTP \(code): \(body)"
        case .invalidResponse:
            return "Invalid JSON response from Clash API."
        }
    }
}

final class ClashAPIClient: Sendable {
    private let baseURL = URL(string: "http://127.0.0.1:\(SingBoxConfigGenerator.clashAPIPort)")!
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 7.0
        config.connectionProxyDictionary = [:]
        self.session = URLSession(configuration: config)
    }

    func fetchProxySnapshot(secret: String) async throws -> ClashProxySnapshot {
        let data = try await request(method: "GET", path: "/proxies", secret: secret)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let proxies = root["proxies"] as? [String: Any] else {
            throw ClashAPIError.invalidResponse
        }

        let protonObj = proxies["proton"] as? [String: Any]
        let autoObj = proxies["auto-proton"] as? [String: Any]

        var delays: [String: Int] = [:]
        for (name, val) in proxies {
            if let dict = val as? [String: Any],
               let history = dict["history"] as? [[String: Any]],
               let last = history.last,
               let delay = last["delay"] as? Int,
               delay > 0 {
                delays[name] = delay
            }
        }

        return ClashProxySnapshot(
            activeSelectorTarget: protonObj?["now"] as? String,
            availableTargets: protonObj?["all"] as? [String] ?? [],
            autoResolvedTarget: autoObj?["now"] as? String,
            latestDelays: delays
        )
    }

    func selectNode(tag: String, secret: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["name": tag])
        _ = try await request(method: "PUT", path: "/proxies/proton", secret: secret, body: body)
    }

    func testNodeDelay(tag: String, secret: String, timeoutMs: Int = 5000) async throws -> Int {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "#/?")
        let encodedTag = tag.addingPercentEncoding(withAllowedCharacters: allowed) ?? tag
        let query = "timeout=\(timeoutMs)&url=https%3A%2F%2Fwww.gstatic.com%2Fgenerate_204"
        let data = try await request(
            method: "GET",
            path: "/proxies/\(encodedTag)/delay?\(query)",
            secret: secret
        )
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let delay = obj["delay"] as? Int else {
            throw ClashAPIError.invalidResponse
        }
        return delay
    }

    func flushAllConnections(secret: String) async throws {
        _ = try await request(method: "DELETE", path: "/connections", secret: secret)
    }

    func checkVPNExitIP(secret: String) async -> ExitIPResult {
        let proxyURL = "http://\(SingBoxConfigGenerator.probeUsername):\(secret)@127.0.0.1:\(SingBoxConfigGenerator.probeProxyPort)"
        let primary = await ProcessRunner.run(
            executable: "/usr/bin/curl",
            arguments: ["-4", "-sS", "--max-time", "8", "--proxy", proxyURL, "https://ipwho.is/"]
        )

        if primary.exitCode == 0,
           let data = primary.stdout.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let ip = json["ip"] as? String,
           !ip.isEmpty {
            let country = json["country"] as? String
            let conn = json["connection"] as? [String: Any]
            let isp = (conn?["isp"] as? String) ?? (conn?["org"] as? String)
            return ExitIPResult(ip: ip, country: country, isp: isp, checkedAt: Date(), error: nil)
        }

        // Fallback to ipify through the probe proxy
        let fallback = await ProcessRunner.run(
            executable: "/usr/bin/curl",
            arguments: ["-4", "-sS", "--max-time", "6", "--proxy", proxyURL, "https://api.ipify.org"]
        )
        let trimmed = fallback.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if fallback.exitCode == 0, !trimmed.isEmpty {
            return ExitIPResult(ip: trimmed, country: nil, isp: nil, checkedAt: Date(), error: nil)
        }

        let errMsg = primary.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return ExitIPResult(
            ip: "",
            country: nil,
            isp: nil,
            checkedAt: Date(),
            error: errMsg.isEmpty ? "VPN probe request failed" : errMsg
        )
    }

    func checkDirectIP() async -> String? {
        let res = await ProcessRunner.run(
            executable: "/usr/bin/curl",
            arguments: ["-4", "-sS", "--max-time", "5", "--noproxy", "*", "https://api.ipify.org"]
        )
        let ip = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return (res.exitCode == 0 && !ip.isEmpty) ? ip : nil
    }

    private func request(method: String, path: String, secret: String, body: Data? = nil) async throws -> Data {
        guard let url = URL(string: path, relativeTo: baseURL) else {
            throw ClashAPIError.invalidResponse
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw ClashAPIError.invalidResponse
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                throw ClashAPIError.unauthorized
            }
            guard (200..<300).contains(http.statusCode) else {
                let text = String(data: data, encoding: .utf8) ?? ""
                throw ClashAPIError.httpError(http.statusCode, text)
            }
            return data
        } catch let err as ClashAPIError {
            throw err
        } catch {
            throw ClashAPIError.unreachable
        }
    }
}
