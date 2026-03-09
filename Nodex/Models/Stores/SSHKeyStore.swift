import CryptoKit
import Foundation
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

    private init() {}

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
    func importKey(name: String, data: Data) throws -> SSHKeyRecord {
        guard let context else { throw SSHKeyStoreError.notConfigured }
        let fingerprint = try computeFingerprint(data)
        let keyType = inferKeyType(data)

        let id = UUID()
        let keychainID = KeychainID.sshKey(for: id)
        try KeychainHelper.save(id: keychainID, data: data)

        let record = SSHKeyRecord(
            id: id,
            name: name,
            fingerprint: fingerprint,
            keychainID: keychainID,
            keyType: keyType
        )
        context.insert(record)
        try? context.save()
        reload()
        return record
    }

    func delete(_ record: SSHKeyRecord) {
        guard let context else { return }
        KeychainHelper.delete(id: record.keychainID)
        context.delete(record)
        try? context.save()
        reload()
    }

    func keyData(for record: SSHKeyRecord) -> Data? {
        KeychainHelper.read(id: record.keychainID)
    }

    func record(forKeychainID id: String) -> SSHKeyRecord? {
        keys.first { $0.keychainID == id }
    }

    // MARK: - Helpers

    private func computeFingerprint(_ data: Data) throws -> String {
        let variants = try OpenSSHPrivateKeyParser.parseKeyVariants(data, passphrase: nil)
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
        return "SHA256:\(b64)"
    }

    private func inferKeyType(_ data: Data) -> String {
        guard let variants = try? OpenSSHPrivateKeyParser.parseKeyVariants(data, passphrase: nil),
              let v = variants.first else { return "rsa" }
        let line = String(openSSHPublicKey: v.publicKey)
        if line.hasPrefix("ssh-rsa") { return "rsa" }
        if line.hasPrefix("ssh-ed25519") { return "ed25519" }
        if line.hasPrefix("ecdsa") { return "ecdsa" }
        return "rsa"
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
