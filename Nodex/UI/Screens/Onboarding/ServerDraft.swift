import Foundation

// MARK: - Server Draft Model

struct ServerDraft {
    var host: String
    var port: Int
    var distro: DistroFamily
    var username: String
    var authChoice: AuthChoice
    var password: String
    var keyData: Data?
    var sshKeyPassphrase: String
    var serverName: String
    var sudoPassword: String  // Optional sudo password for journal access

    enum AuthChoice: String, CaseIterable, Identifiable, Hashable {
        case password
        case sshKey
        case none
        var id: String { rawValue }
    }

    static func prefilled() -> ServerDraft {
        ServerDraft(
            host: "",
            port: 22,
            distro: .debian,
            username: "",
            authChoice: .password,
            password: "",
            keyData: nil,
            sshKeyPassphrase: "",
            serverName: "",
            sudoPassword: ""
        )
    }

    var normalizedHost: String {
        ServerInputNormalizer.host(host)
    }

    var normalizedUsername: String {
        ServerInputNormalizer.username(username)
    }

    var normalizedServerName: String {
        ServerInputNormalizer.displayName(serverName, fallbackHost: normalizedHost)
    }

    var hasRequiredIdentity: Bool {
        !normalizedHost.isEmpty && !normalizedUsername.isEmpty
    }

    var canAttemptAuthenticatedConnection: Bool {
        guard hasRequiredIdentity else { return false }
        switch authChoice {
        case .password:
            return !password.isEmpty
        case .sshKey:
            return keyData != nil
        case .none:
            return true
        }
    }

    mutating func normalizeConnectionFields() {
        host = normalizedHost
        username = normalizedUsername
        serverName = normalizedServerName
        port = ServerInputNormalizer.clampedPort(port)
    }
}

enum ServerInputNormalizer {
    private static let whitespace = CharacterSet.whitespacesAndNewlines

    static func host(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: whitespace)
        if value.lowercased().hasPrefix("ssh://") {
            value = String(value.dropFirst("ssh://".count))
        }

        if let delimiterIndex = value.firstIndex(where: { ["/", "?", "#"].contains($0) }) {
            value = String(value[..<delimiterIndex])
        }

        if let atIndex = value.lastIndex(of: "@") {
            value = String(value[value.index(after: atIndex)...])
        }

        value = value.trimmingCharacters(in: whitespace)

        if value.hasPrefix("[") {
            if let closingBracket = value.firstIndex(of: "]") {
                return String(value[value.index(after: value.startIndex)..<closingBracket])
            }
            return String(value.dropFirst())
        }

        let colonCount = value.reduce(into: 0) { count, character in
            if character == ":" {
                count += 1
            }
        }
        if colonCount == 1, let colonIndex = value.lastIndex(of: ":") {
            return String(value[..<colonIndex]).trimmingCharacters(in: whitespace)
        }

        return value
    }

    static func username(_ raw: String) -> String {
        raw.trimmingCharacters(in: whitespace)
    }

    static func displayName(_ raw: String, fallbackHost: String) -> String {
        let trimmed = raw.trimmingCharacters(in: whitespace)
        return trimmed.isEmpty ? fallbackHost : trimmed
    }

    static func clampedPort(_ value: Int) -> Int {
        min(max(value, 1), 65_535)
    }

    static func sanitizedPort(from raw: String, fallback: Int = 22) -> (port: Int, text: String) {
        let digits = raw.filter(\.isNumber)
        guard !digits.isEmpty else {
            return (clampedPort(fallback), "")
        }
        let port = clampedPort(Int(digits) ?? fallback)
        return (port, "\(port)")
    }
}
