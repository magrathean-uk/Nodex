import Foundation

/// Whether a screen suggests setting up sudo. A user who monitors with an ordinary account on purpose says so once
/// for each server; the tools card on Overview still names what is limited.
public enum SudoSuggestionPolicy {
    /// The servers for which the user declined, as UUIDs separated by commas, so that a view can observe the value.
    public static let declinedKey = "com.nodex.sudoSuggestionDeclined"

    public static func shouldShow(
        isConnected: Bool, hasSudoAccess: Bool, username: String, serverID: UUID, declined: String
    ) -> Bool {
        isConnected && !hasSudoAccess && username.lowercased() != "root" && !ids(declined).contains(serverID.uuidString)
    }

    public static func declining(_ serverID: UUID, in declined: String) -> String {
        let known = ids(declined)
        return known.contains(serverID.uuidString)
            ? declined : (known + [serverID.uuidString]).joined(separator: ",")
    }

    /// A deleted server's answer goes with it.
    public static func remove(_ serverID: UUID, defaults: UserDefaults = .standard) {
        guard let declined = defaults.string(forKey: declinedKey) else { return }
        let rest = ids(declined).filter { $0 != serverID.uuidString }
        defaults.set(rest.joined(separator: ","), forKey: declinedKey)
    }

    private static func ids(_ declined: String) -> [String] {
        declined.split(separator: ",").map(String.init)
    }
}
