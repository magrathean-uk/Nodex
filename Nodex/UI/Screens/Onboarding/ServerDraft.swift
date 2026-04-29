import Foundation
import NodexCore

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
    var tmuxEnabled: Bool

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
            sudoPassword: "",
            tmuxEnabled: false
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
    static func host(_ raw: String) -> String {
        ServerInputNormalizerLogic.host(raw)
    }

    static func username(_ raw: String) -> String {
        ServerInputNormalizerLogic.username(raw)
    }

    static func displayName(_ raw: String, fallbackHost: String) -> String {
        ServerInputNormalizerLogic.displayName(raw, fallbackHost: fallbackHost)
    }

    static func clampedPort(_ value: Int) -> Int {
        ServerInputNormalizerLogic.clampedPort(value)
    }

    static func sanitizedPort(from raw: String, fallback: Int = 22) -> (port: Int, text: String) {
        ServerInputNormalizerLogic.sanitizedPort(from: raw, fallback: fallback)
    }
}
