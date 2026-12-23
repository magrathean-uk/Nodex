import Foundation

/// Finds the stored secrets that no saved server or library key can reach any more.
public enum OrphanedSecretPolicy {
    /// `referencedIDs` are the IDs that rows name themselves; older versions used other names than today's. The
    /// caller must have read every row: a list that failed to load is not an empty one.
    public static func orphans(among storedIDs: [String], serverIDs: [UUID], referencedIDs: [String]) -> [String] {
        // Both auth slots of a server are kept: a save that was interrupted may have written the other one.
        let slots = serverIDs.flatMap {
            [CredentialIdentifiers.auth(for: $0), CredentialIdentifiers.alternateAuth(for: $0), CredentialIdentifiers.sudo(for: $0)]
        }
        let owners = Set(referencedIDs + slots)
        return storedIDs.filter { id in
            let owner = id.hasPrefix(passphrasePrefix) ? String(id.dropFirst(passphrasePrefix.count)) : id
            return !owners.contains(owner) && !owners.contains(id) && isOwnName(owner)
        }
    }

    private static let passphrasePrefix = CredentialIdentifiers.passphraseCompanion(for: "")

    /// A name this app gives its items: a UUID, alone for the temporary secret of a connection test. Anything
    /// else is left alone.
    private static func isOwnName(_ id: String) -> Bool {
        let prefix = ["auth-alt-", "auth-", "sudo-", "sshkey-"].first { id.hasPrefix($0) } ?? ""
        return UUID(uuidString: String(id.dropFirst(prefix.count))) != nil
    }
}
