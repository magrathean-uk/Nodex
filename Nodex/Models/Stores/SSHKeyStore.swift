import Foundation
import NodexCore
import SwiftData
@preconcurrency import NIOSSH
import os.log

// MARK: - SSH Key Store

/// Observable store for the SSH key library.
/// Metadata (name, fingerprint, type) is persisted in SwiftData; raw bytes live in Keychain.
@Observable @MainActor
final class SSHKeyStore {
    static let shared = SSHKeyStore()

    private(set) var keys: [SSHKeyRecord] = []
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
        } catch {
            Logger.store.error("SSH key list fetch failed: \(error, privacy: .public)")
            keys = []
        }
    }

    /// Import raw key bytes, validate, compute fingerprint, and persist.
    @discardableResult
    func importKey(name: String, data: Data, passphrase: String? = nil) throws -> SSHKeyRecord {
        guard let context else { throw SSHKeyStoreError.notConfigured }
        let normalizedPassphrase = normalizedPassphrase(passphrase)
        let fingerprint = try computeFingerprint(data, passphrase: normalizedPassphrase)
        let keyType = try inferKeyType(data, passphrase: normalizedPassphrase)

        let id = UUID()
        let keychainID = KeychainID.sshKey(for: id)
        var didPersistRecord = false
        defer {
            if !didPersistRecord {
                credentialVault.clearAuthSecret(id: keychainID)
            }
        }
        try credentialVault.saveData(data, id: keychainID)
        try credentialVault.savePassphrase(normalizedPassphrase, companionFor: keychainID)

        let record = SSHKeyRecord(
            id: id,
            name: name,
            fingerprint: fingerprint,
            keychainID: keychainID,
            keyType: keyType
        )
        context.insert(record)
        do {
            try context.save()
            didPersistRecord = true
        } catch {
            context.rollback()
            throw error
        }
        reload()
        return record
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

    // MARK: - Helpers

    private func computeFingerprint(_ data: Data, passphrase: String?) throws -> String {
        try SSHKeyMaterialParser.keyLibraryFingerprint(data, passphrase: passphrase)
    }

    private func inferKeyType(_ data: Data, passphrase: String?) throws -> String {
        guard let variants = try? SSHKeyMaterialParser.parseKeyVariants(data, passphrase: passphrase),
              let v = variants.first else {
            throw SSHKeyStoreError.invalidKey("Could not determine key type")
        }
        let line = String(openSSHPublicKey: v.publicKey)
        if line.hasPrefix("ssh-rsa") { return "rsa" }
        if line.hasPrefix("ssh-ed25519") { return "ed25519" }
        if line.hasPrefix("ecdsa") { return "ecdsa" }
        return "rsa"
    }

    private func normalizedPassphrase(_ passphrase: String?) -> String? {
        guard let passphrase, !passphrase.isEmpty else { return nil }
        return passphrase
    }
}

// MARK: - Errors

enum SSHKeyStoreError: LocalizedError {
    case notConfigured
    case invalidKey(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Key store not ready."
        case .invalidKey(let msg): return msg
        }
    }
}
