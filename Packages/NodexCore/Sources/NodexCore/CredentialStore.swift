import Foundation

/// What a store can say about one item without returning it.
public enum SecureItemPresence: Sendable {
    case present
    case absent
    /// Any other answer (for example a locked device): the item may exist.
    case unknown
}

public protocol SecureStoreAdapter: Sendable {
    func save(id: String, data: Data) throws
    func read(id: String) -> Data?
    /// Only `.absent` means the item does not exist.
    func presence(id: String) -> SecureItemPresence
    func delete(id: String)
    func deleteAll()
}

public enum CredentialIdentifiers {
    public static func auth(for serverID: UUID) -> String {
        "auth-\(serverID.uuidString)"
    }

    /// A server's second auth slot: a commit writes the slot the saved row does not use, so a
    /// failure never touches the credential the row still reads. As canonical as auth(for:).
    public static func alternateAuth(for serverID: UUID) -> String {
        "auth-alt-\(serverID.uuidString)"
    }

    public static func sudo(for serverID: UUID) -> String {
        "sudo-\(serverID.uuidString)"
    }

    public static func sshKey(for keyID: UUID) -> String {
        "sshkey-\(keyID.uuidString)"
    }

    public static func passphraseCompanion(for secretID: String) -> String {
        "passphrase-\(secretID)"
    }

    public static func sshKeyPassphrase(for keyID: UUID) -> String {
        passphraseCompanion(for: sshKey(for: keyID))
    }

    public static func authPassphrase(for serverID: UUID) -> String {
        passphraseCompanion(for: auth(for: serverID))
    }
}

public enum CredentialKind: Equatable, Sendable {
    case password(secretID: String)
    case keyData(secretID: String, passphraseID: String)
    case keyFile(path: String, passphraseID: String)
    case none
}

public struct CredentialResolution: Equatable, Sendable {
    public let authSecretID: String?
    public let sudoSecretID: String?
    public let hasAuthSecret: Bool
    public let hasSudoSecret: Bool

    public init(
        authSecretID: String?,
        sudoSecretID: String?,
        hasAuthSecret: Bool,
        hasSudoSecret: Bool
    ) {
        self.authSecretID = authSecretID
        self.sudoSecretID = sudoSecretID
        self.hasAuthSecret = hasAuthSecret
        self.hasSudoSecret = hasSudoSecret
    }
}

public protocol CredentialVault: Sendable {
    func saveString(_ value: String, id: String) throws
    func saveData(_ data: Data, id: String) throws
    func readString(id: String) -> String?
    func readData(id: String) -> Data?
    func hasSecret(id: String?) -> Bool
    @discardableResult
    func migrateSecret(from oldID: String, to newID: String) throws -> String
    func saveAuthPassword(_ password: String, serverID: UUID) throws -> String
    func saveAuthKeyData(_ data: Data, passphrase: String?, serverID: UUID) throws -> String
    func savePassphrase(_ passphrase: String?, companionFor secretID: String) throws
    func saveSudoPassword(_ password: String?, serverID: UUID) throws -> String?
    func deleteSecret(id: String?)
    func clearAuthSecret(id: String?)
    func clearServerSecrets(serverID: UUID, authSecretID: String?, sudoSecretID: String?)
    func resolution(authSecretID: String?, sudoSecretID: String?) -> CredentialResolution
}

public struct CredentialStore<Store: SecureStoreAdapter>: CredentialVault, Sendable {
    public let secureStore: Store

    public init(secureStore: Store) {
        self.secureStore = secureStore
    }

    public func saveString(_ value: String, id: String) throws {
        guard let data = value.data(using: .utf8) else {
            throw CredentialStoreError.stringEncodingFailed
        }
        try secureStore.save(id: id, data: data)
    }

    public func saveData(_ data: Data, id: String) throws {
        try secureStore.save(id: id, data: data)
    }

    public func readString(id: String) -> String? {
        guard let data = secureStore.read(id: id) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func readData(id: String) -> Data? {
        secureStore.read(id: id)
    }

    public func hasSecret(id: String?) -> Bool {
        guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return false
        }
        return secureStore.read(id: id) != nil
    }

    @discardableResult
    public func migrateSecret(from oldID: String, to newID: String) throws -> String {
        guard oldID != newID else { return oldID }
        guard let data = secureStore.read(id: oldID) else { return oldID }
        let oldPassphraseID = CredentialIdentifiers.passphraseCompanion(for: oldID)
        let newPassphraseID = CredentialIdentifiers.passphraseCompanion(for: newID)
        // A passphrase that may exist but cannot be read aborts the move: the old ID keeps both
        // items and the caller retries later.
        let passphraseData: Data?
        switch secureStore.presence(id: oldPassphraseID) {
        case .absent:
            passphraseData = nil
        case .present:
            guard let stored = secureStore.read(id: oldPassphraseID) else { throw CredentialStoreError.itemUnreadable }
            passphraseData = stored
        case .unknown:
            throw CredentialStoreError.itemUnreadable
        }
        // Copy both before deleting anything; a failed copy removes what it wrote, so no staged
        // item outlives the old ID.
        do {
            try secureStore.save(id: newID, data: data)
            if let passphraseData {
                try secureStore.save(id: newPassphraseID, data: passphraseData)
            } else {
                secureStore.delete(id: newPassphraseID)
            }
        } catch {
            secureStore.delete(id: newID)
            secureStore.delete(id: newPassphraseID)
            throw error
        }
        secureStore.delete(id: oldPassphraseID)
        secureStore.delete(id: oldID)
        return newID
    }

    public func saveAuthPassword(_ password: String, serverID: UUID) throws -> String {
        let id = CredentialIdentifiers.auth(for: serverID)
        try saveString(password, id: id)
        secureStore.delete(id: CredentialIdentifiers.passphraseCompanion(for: id))
        return id
    }

    public func saveAuthKeyData(_ data: Data, passphrase: String?, serverID: UUID) throws -> String {
        let id = CredentialIdentifiers.auth(for: serverID)
        try saveData(data, id: id)
        try savePassphrase(passphrase, companionFor: id)
        return id
    }

    public func savePassphrase(_ passphrase: String?, companionFor secretID: String) throws {
        let passphraseID = CredentialIdentifiers.passphraseCompanion(for: secretID)
        guard let passphrase, !passphrase.isEmpty else {
            secureStore.delete(id: passphraseID)
            return
        }
        try saveString(passphrase, id: passphraseID)
    }

    public func saveSudoPassword(_ password: String?, serverID: UUID) throws -> String? {
        let id = CredentialIdentifiers.sudo(for: serverID)
        guard let password, !password.isEmpty else {
            secureStore.delete(id: id)
            return nil
        }
        try saveString(password, id: id)
        return id
    }

    public func deleteSecret(id: String?) {
        guard let id else { return }
        secureStore.delete(id: id)
    }

    public func clearAuthSecret(id: String?) {
        guard let id else { return }
        secureStore.delete(id: id)
        secureStore.delete(id: CredentialIdentifiers.passphraseCompanion(for: id))
    }

    public func clearServerSecrets(serverID: UUID, authSecretID: String?, sudoSecretID: String?) {
        clearAuthSecret(id: authSecretID)
        // Both auth slots (and the key-file passphrase, the stable slot's companion), whatever the
        // row references: a failed cleanup can leave an item in the other slot.
        clearAuthSecret(id: CredentialIdentifiers.auth(for: serverID))
        clearAuthSecret(id: CredentialIdentifiers.alternateAuth(for: serverID))
        secureStore.delete(id: sudoSecretID ?? CredentialIdentifiers.sudo(for: serverID))
    }

    public func resolution(authSecretID: String?, sudoSecretID: String?) -> CredentialResolution {
        CredentialResolution(
            authSecretID: authSecretID,
            sudoSecretID: sudoSecretID,
            hasAuthSecret: hasSecret(id: authSecretID),
            hasSudoSecret: hasSecret(id: sudoSecretID)
        )
    }
}

public enum CredentialStoreError: LocalizedError, Equatable {
    case stringEncodingFailed
    case itemUnreadable

    public var errorDescription: String? {
        switch self {
        case .stringEncodingFailed:
            return "Could not encode this value for secure storage."
        case .itemUnreadable:
            return "A stored item could not be read."
        }
    }
}
