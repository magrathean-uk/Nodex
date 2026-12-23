import Foundation
import NodexCore
import SwiftData
import os.log

// MARK: - SSH Key Store

/// Observable store for the SSH key library.
/// Metadata (name, fingerprint, type) is persisted in SwiftData; raw bytes live in Keychain.
@Observable @MainActor
final class SSHKeyStore {
    static let shared = SSHKeyStore()

    private(set) var keys: [SSHKeyRecord] = []
    /// The last fetch failed, so an empty `keys` does not mean that there are none.
    private(set) var loadFailed = false
    private var context: ModelContext?
    private let credentialVault: any CredentialVault

    private init(credentialVault: any CredentialVault = AppCredentialStore.live) {
        self.credentialVault = credentialVault
    }

    func configure(context: ModelContext) {
        self.context = context
        reload()
    }

    func reload() {
        guard let context else { return }
        let descriptor = FetchDescriptor<SSHKeyRecord>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        do {
            keys = try context.fetch(descriptor)
            loadFailed = false
        } catch {
            Logger.store.error("SSH key list fetch failed: \(error, privacy: .public)")
            keys = []
            loadFailed = true
        }
    }

    /// Saves a key that SSHKeyCheck opened, or throws what the check found. The check has the fingerprint and
    /// the type already, so nothing is parsed again here.
    @discardableResult
    func importKey(name: String, check: SSHKeyCheck) throws -> SSHKeyRecord {
        guard let context else { throw SSHKeyStoreError.notConfigured }
        let details = try check.result.get()

        let id = UUID()
        let keychainID = KeychainID.sshKey(for: id)
        var didPersistRecord = false
        defer {
            if !didPersistRecord {
                credentialVault.clearAuthSecret(id: keychainID)
            }
        }
        try credentialVault.saveData(check.data, id: keychainID)
        try credentialVault.savePassphrase(check.passphrase, companionFor: keychainID)

        let record = SSHKeyRecord(
            id: id,
            name: name,
            fingerprint: details.fingerprint,
            keychainID: keychainID,
            keyType: details.keyType
        )
        try StorePersistence.commitThrowing(context, changes: { $0.insert(record) })
        didPersistRecord = true
        reload()
        return keys.first { $0.id == id } ?? record
    }

    /// Removes the row first and the Keychain item only once that save has succeeded, so a failed save
    /// never leaves a key row whose secret is gone. A failure rolls back and is thrown to the caller.
    func delete(_ record: SSHKeyRecord) throws {
        guard let context else { throw SSHKeyStoreError.notConfigured }
        let keychainID = record.keychainID
        let vault = credentialVault
        try StorePersistence.deleteRow(record, in: context, afterSave: {
            vault.clearAuthSecret(id: keychainID)
        })
        reload()
    }

    func keyData(for record: SSHKeyRecord) -> Data? {
        credentialVault.readData(id: record.keychainID)
    }

    func passphrase(for record: SSHKeyRecord) -> String? {
        credentialVault.readString(id: KeychainID.passphraseCompanion(for: record.keychainID))
    }

    func record(forKeychainID id: String) -> SSHKeyRecord? {
        keys.first { $0.keychainID == id }
    }

    /// The key's line for authorized_keys, with its name in the library as the comment.
    func publicKeyLine(for record: SSHKeyRecord) async throws -> String {
        guard let data = keyData(for: record) else { throw SSHKeyStoreError.unreadable }
        let comment = record.name.components(separatedBy: .newlines).joined(separator: " ")
        let check = await SSHKeyCheck.run(data, passphrase: passphrase(for: record))
        return "\(try check.result.get().publicKey) \(comment)"
    }
}

// MARK: - Errors

enum SSHKeyStoreError: LocalizedError {
    case notConfigured
    /// The row exists but its Keychain item did not come back.
    case unreadable

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Key store not ready."
        case .unreadable:
            return "This key could not be read from the Keychain. Try again, or delete it and import the key file again."
        }
    }
}
