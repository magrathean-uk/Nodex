import Foundation

public struct SSHConfigForwardRule: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(bindHost ?? ""):\(bindPort)->\(targetHost):\(targetPort)" }
    public var bindHost: String?
    public var bindPort: Int
    public var targetHost: String
    public var targetPort: Int

    public init(bindHost: String? = nil, bindPort: Int, targetHost: String, targetPort: Int) {
        self.bindHost = bindHost
        self.bindPort = bindPort
        self.targetHost = targetHost
        self.targetPort = targetPort
    }
}

public struct SSHConfigHostCandidate: Codable, Equatable, Identifiable, Sendable {
    public var id: String { alias }
    public var alias: String
    public var hostname: String
    public var username: String?
    public var port: Int
    public var identityFile: String?
    public var proxyJump: String?
    public var localForwards: [SSHConfigForwardRule]

    public init(
        alias: String,
        hostname: String,
        username: String? = nil,
        port: Int = 22,
        identityFile: String? = nil,
        proxyJump: String? = nil,
        localForwards: [SSHConfigForwardRule] = []
    ) {
        self.alias = alias
        self.hostname = hostname
        self.username = username
        self.port = port
        self.identityFile = identityFile
        self.proxyJump = proxyJump
        self.localForwards = localForwards
    }
}

public enum SSHConfigImportPolicy {
    public static func parse(_ raw: String) -> [SSHConfigHostCandidate] {
        var hosts: [SSHConfigHostCandidate] = []
        var currentAliases: [String] = []
        var currentValues: [String: String] = [:]
        var currentForwards: [SSHConfigForwardRule] = []

        func flush() {
            guard !currentAliases.isEmpty else { return }
            for alias in currentAliases where isImportableAlias(alias) {
                let hostname = currentValues["hostname"] ?? alias
                let port = currentValues["port"].flatMap(Int.init).map { min(max($0, 1), 65_535) } ?? 22
                hosts.append(
                    SSHConfigHostCandidate(
                        alias: alias,
                        hostname: hostname,
                        username: currentValues["user"],
                        port: port,
                        identityFile: currentValues["identityfile"],
                        proxyJump: currentValues["proxyjump"],
                        localForwards: currentForwards
                    )
                )
            }
            currentAliases = []
            currentValues = [:]
            currentForwards = []
        }

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = stripComment(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard let keyPart = parts.first else { continue }
            let key = keyPart.lowercased()
            let value = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""

            if key == "host" {
                flush()
                let aliases = value.split(whereSeparator: { $0 == " " || $0 == "\t" })
                currentAliases = aliases.map { String($0) }
                continue
            }

            guard !currentAliases.isEmpty else { continue }
            switch key {
            case "hostname", "user", "port", "identityfile", "proxyjump":
                currentValues[key] = value
            case "localforward":
                if let forward = parseLocalForward(value) {
                    currentForwards.append(forward)
                }
            default:
                continue
            }
        }

        flush()
        return hosts
    }

    private static func isImportableAlias(_ alias: String) -> Bool {
        !alias.isEmpty && !alias.contains("*") && !alias.contains("?") && !alias.hasPrefix("!")
    }

    private static func stripComment(_ line: String) -> String {
        var inQuote = false
        var result = ""
        for character in line {
            if character == "\"" {
                inQuote.toggle()
            }
            if character == "#", !inQuote {
                break
            }
            result.append(character)
        }
        return result
    }

    private static func parseLocalForward(_ value: String) -> SSHConfigForwardRule? {
        let parts = value.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard parts.count >= 2 else { return nil }
        guard let bind = parseEndpoint(parts[0], defaultHost: nil),
              let target = parseEndpoint(parts[1], defaultHost: "127.0.0.1")
        else { return nil }
        return SSHConfigForwardRule(
            bindHost: bind.host,
            bindPort: bind.port,
            targetHost: target.host ?? "127.0.0.1",
            targetPort: target.port
        )
    }

    private static func parseEndpoint(_ value: String, defaultHost: String?) -> (host: String?, port: Int)? {
        let components = value.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if components.count == 1 {
            guard let port = Int(components[0]), (1...65_535).contains(port) else { return nil }
            return (defaultHost, port)
        }
        guard let portPart = components.last,
              let port = Int(portPart),
              (1...65_535).contains(port)
        else { return nil }
        let host = components.dropLast().joined(separator: ":")
        return (host.isEmpty ? defaultHost : host, port)
    }
}
