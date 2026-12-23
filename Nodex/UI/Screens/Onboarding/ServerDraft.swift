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
            port: ServerInputNormalizer.defaultPort,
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

    /// Host and port as one line, with an IPv6 address in brackets.
    var endpointText: String {
        let host = normalizedHost
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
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

    /// Splits an address such as "admin@example.com:2222" or an ssh:// link into host, port and username.
    /// The address is what the user entered last, so the port and name in it replace the ones in their fields.
    mutating func applyTypedAddress() {
        let address = ServerInputNormalizer.connectionComponents(from: host)
        guard !address.host.isEmpty else { return }
        host = address.host
        if let typedPort = address.port { port = typedPort }
        if let typedUsername = address.username { username = typedUsername }
    }

    mutating func normalizeConnectionFields() {
        applyTypedAddress()
        host = normalizedHost
        username = normalizedUsername
        serverName = normalizedServerName
        port = ServerInputNormalizer.clampedPort(port)
    }
}

enum ServerInputNormalizer {
    /// The port of an empty port field, which shows it as its placeholder.
    static let defaultPort = 22

    static func connectionComponents(from raw: String) -> ServerInputConnectionComponentsLogic {
        ServerInputNormalizerLogic.connectionComponents(from: raw)
    }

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
