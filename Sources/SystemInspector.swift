import Foundation

struct CommandOutput: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

enum ProcessRunner {
    static func run(executable: String, arguments: [String], stdinText: String? = nil) async -> CommandOutput {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                if let stdinText {
                    let inPipe = Pipe()
                    process.standardInput = inPipe
                    if let data = stdinText.data(using: .utf8) {
                        inPipe.fileHandleForWriting.write(data)
                    }
                    inPipe.fileHandleForWriting.closeFile()
                }

                do {
                    try process.run()
                    process.waitUntilExit()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    let outStr = String(data: outData, encoding: .utf8) ?? ""
                    let errStr = String(data: errData, encoding: .utf8) ?? ""
                    continuation.resume(returning: CommandOutput(exitCode: process.terminationStatus, stdout: outStr, stderr: errStr))
                } catch {
                    continuation.resume(returning: CommandOutput(exitCode: -1, stdout: "", stderr: error.localizedDescription))
                }
            }
        }
    }
}

enum SystemInspectorError: LocalizedError {
    case missingHelper(String)
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingHelper(let name):
            return "Bundled helper script missing: \(name)"
        case .commandFailed(let message):
            return message
        }
    }
}

enum SystemInspector {
    static let daemonLabel = "system/local.chatgpt.proton-routing"

    /// Finds an executable sing-box binary accessible to the current user for preflight checks.
    static func findReadableSingBoxBinary() -> String? {
        var candidates: [String] = []
        if let envBin = ProcessInfo.processInfo.environment["SING_BOX_BIN"], !envBin.isEmpty {
            candidates.append(envBin)
        }
        candidates.append(contentsOf: [
            "/Library/Application Support/ChatGPTProtonRouting/sing-box",
            "/opt/homebrew/bin/sing-box",
            "/usr/local/bin/sing-box"
        ])
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func inspectDaemonStatus() async -> DaemonStatus {
        async let launchRes = ProcessRunner.run(executable: "/bin/launchctl", arguments: ["print", daemonLabel])
        async let ifconfigRes = ProcessRunner.run(executable: "/sbin/ifconfig", arguments: [])
        async let routeRes = ProcessRunner.run(executable: "/sbin/route", arguments: ["-n", "get", "default"])
        async let scutilRes = ProcessRunner.run(executable: "/usr/sbin/scutil", arguments: ["--nc", "list"])

        let (launchOut, ifOut, routeOut, scutilOut) = await (launchRes, ifconfigRes, routeRes, scutilRes)

        var status = DaemonStatus()
        status.lastChecked = Date()

        if launchOut.exitCode == 0 {
            status.isLoaded = true
            status.launchState = parseRegexFirst(launchOut.stdout, pattern: #"^\s*state\s*=\s*(.+)$"#) ?? "loaded"
            if let pidStr = parseRegexFirst(launchOut.stdout, pattern: #"^\s*pid\s*=\s*(\d+)"#),
               let pid = Int(pidStr) {
                status.pid = pid
            }
            if let runsStr = parseRegexFirst(launchOut.stdout, pattern: #"^\s*runs\s*=\s*(\d+)"#),
               let runs = Int(runsStr) {
                status.runsCount = runs
            }
        } else {
            status.isLoaded = false
            status.launchState = "not loaded"
        }

        if let pid = status.pid {
            let psOut = await ProcessRunner.run(executable: "/bin/ps", arguments: ["-p", "\(pid)", "-o", "etime=,args="])
            if psOut.exitCode == 0 {
                let line = psOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                if let firstSpace = line.firstIndex(where: { $0.isWhitespace }) {
                    status.uptime = String(line[..<firstSpace])
                    let argsStr = String(line[firstSpace...]).trimmingCharacters(in: .whitespaces)
                    if argsStr.localizedCaseInsensitiveContains("sing-box") {
                        status.processName = "sing-box"
                    } else if argsStr.localizedCaseInsensitiveContains("start-when-network-ready.sh") || argsStr.contains("zsh") {
                        status.processName = "zsh (network-readiness wait)"
                    } else {
                        status.processName = argsStr
                    }
                } else {
                    status.processName = line
                }
            }
        }

        let (tunIf, tunAddr) = parseTunInterface(ifOut.stdout)
        status.tunInterface = tunIf
        status.tunAddress = tunAddr

        status.physicalInterface = parseRegexFirst(routeOut.stdout, pattern: #"^\s*interface:\s*(\S+)"#)
        status.physicalGateway = parseRegexFirst(routeOut.stdout, pattern: #"^\s*gateway:\s*(\S+)"#)

        status.wholeMacProtonStatus = parseProtonVPNStatus(scutilOut.stdout)
        return status
    }

    /// Validates a generated config using a readable sing-box binary if available (without requiring sudo).
    static func preflightCheckIfReadable(configPath: String) async throws {
        guard let binary = findReadableSingBoxBinary() else { return }
        let res = await ProcessRunner.run(executable: binary, arguments: ["check", "-c", configPath])
        if res.exitCode != 0 {
            let err = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SystemInspectorError.commandFailed("sing-box check failed: \(err)")
        }
    }

    static func applyConfig(pendingConfigPath: String) async throws -> String {
        guard let scriptURL = Bundle.main.url(forResource: "apply-config", withExtension: "sh") else {
            throw SystemInspectorError.missingHelper("apply-config.sh")
        }
        let cmd = "\(shellQuote(scriptURL.path)) \(shellQuote(pendingConfigPath))"
        return try await runWithAdminPrivileges(shellCommand: cmd)
    }

    static func restartService() async throws -> String {
        guard let scriptURL = Bundle.main.url(forResource: "restart-service", withExtension: "sh") else {
            throw SystemInspectorError.missingHelper("restart-service.sh")
        }
        return try await runWithAdminPrivileges(shellCommand: shellQuote(scriptURL.path))
    }

    static func readDaemonLog() async throws -> String {
        guard let scriptURL = Bundle.main.url(forResource: "read-log", withExtension: "sh") else {
            throw SystemInspectorError.missingHelper("read-log.sh")
        }
        return try await runWithAdminPrivileges(shellCommand: shellQuote(scriptURL.path))
    }

    private static func runWithAdminPrivileges(shellCommand: String) async throws -> String {
        let escapedForAppleScript = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escapedForAppleScript)\" with administrator privileges"

        let res = await ProcessRunner.run(executable: "/usr/bin/osascript", arguments: ["-"], stdinText: script)
        if res.exitCode != 0 {
            let err = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if err.localizedCaseInsensitiveContains("User canceled") || err.contains("-128") {
                throw SystemInspectorError.commandFailed("Administrator authorization cancelled.")
            }
            throw SystemInspectorError.commandFailed(err.isEmpty ? "Privileged command failed (exit \(res.exitCode))." : err)
        }
        return res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func parseRegexFirst(_ text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges >= 2,
              let r = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseTunInterface(_ ifconfig: String) -> (String?, String?) {
        var currentIf: String?
        for line in ifconfig.components(separatedBy: .newlines) {
            if !line.hasPrefix("\t") && !line.hasPrefix(" "), let colon = line.firstIndex(of: ":") {
                currentIf = String(line[..<colon])
            } else if let iface = currentIf, iface.hasPrefix("utun"), line.contains("172.30.254.1") {
                return (iface, "172.30.254.1")
            }
        }
        return (nil, nil)
    }

    private static func parseProtonVPNStatus(_ scutil: String) -> String {
        for line in scutil.components(separatedBy: .newlines) {
            if line.localizedCaseInsensitiveContains("ProtonVPN") {
                if let open = line.firstIndex(of: "("), let close = line.firstIndex(of: ")"), open < close {
                    return String(line[line.index(after: open)..<close])
                }
            }
        }
        return "Not Found"
    }
}
