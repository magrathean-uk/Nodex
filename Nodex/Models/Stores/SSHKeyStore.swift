import CryptoKit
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
        keys = (try? context.fetch(descriptor)) ?? []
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

    func delete(_ record: SSHKeyRecord) {
        guard let context else { return }
        credentialVault.clearAuthSecret(id: record.keychainID)
        context.delete(record)
        try? context.save()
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
        let variants = try OpenSSHPrivateKeyParser.parseKeyVariants(data, passphrase: passphrase)
        guard let key = variants.last ?? variants.first else {
            throw SSHKeyStoreError.invalidKey("No key variants parsed")
        }
        let line = String(openSSHPublicKey: key.publicKey)  // "ssh-ed25519 AAAA..."
        let parts = line.split(separator: " ", maxSplits: 1)
        guard parts.count >= 2, let keyBytes = Data(base64Encoded: String(parts[1])) else {
            return "unknown"
        }
        let digest = SHA256.hash(data: keyBytes)
        let b64 = Data(digest).base64EncodedString()
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return normalizeSSHFingerprint("SHA256:\(b64)")
    }

    private func inferKeyType(_ data: Data, passphrase: String?) throws -> String {
        guard let variants = try? OpenSSHPrivateKeyParser.parseKeyVariants(data, passphrase: passphrase),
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
