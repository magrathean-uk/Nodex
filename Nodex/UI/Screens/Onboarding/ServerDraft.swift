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
}
