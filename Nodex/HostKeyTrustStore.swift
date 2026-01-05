import Crypto
import Foundation
import SwiftData
@preconcurrency import NIOSSH

struct HostKeyInfo: Equatable {
    let keyType: String
    let fingerprint: String
    let publicKey: String

    init(keyType: String, fingerprint: String, publicKey: String) {
        self.keyType = keyType
        self.fingerprint = fingerprint
        self.publicKey = publicKey
    }

    init?(hostKey: NIOSSHPublicKey) {
        let openSSH = String(openSSHPublicKey: hostKey)
        let parts = openSSH.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2,
              let keyData = Data(base64Encoded: String(parts[1])) else {
            return nil
        }
        let digest = SHA256.hash(data: keyData)
        let fingerprint = "SHA256:\(Data(digest).base64EncodedString())"
        self.keyType = String(parts[0])
        self.fingerprint = fingerprint
        self.publicKey = openSSH
    }
}

struct HostKeyTrustPrompt: Identifiable, Equatable {
    let id: UUID
    let host: String
    let port: Int
    let username: String
    let keyType: String
    let fingerprint: String
    let publicKey: String
}

struct HostKeyMismatchAlert: Identifiable, Equatable {
    let id: UUID
    let host: String
    let port: Int
    let username: String
    let oldFingerprint: String
    let newFingerprint: String
    let keyType: String
}

@MainActor
@Observable
final class HostKeyPromptCenter {
    static let shared = HostKeyPromptCenter()

    var activePrompt: HostKeyTrustPrompt?
    var activeMismatch: HostKeyMismatchAlert?

    private var continuations: [UUID: CheckedContinuation<Bool, Never>] = [:]

    func requestTrust(prompt: HostKeyTrustPrompt) async -> Bool {
        if activePrompt != nil {
            return false
        }
        return await withCheckedContinuation { continuation in
            continuations[prompt.id] = continuation
            activePrompt = prompt
        }
    }

    func respondToPrompt(id: UUID, trust: Bool) {
        if let continuation = continuations.removeValue(forKey: id) {
            continuation.resume(returning: trust)
        }
        if activePrompt?.id == id {
            activePrompt = nil
        }
    }

    func reportMismatch(_ alert: HostKeyMismatchAlert) {
        activeMismatch = alert
    }

    func clearMismatch() {
        activeMismatch = nil
    }
}

enum KnownHostsStoreError: Error {
    case notConfigured
}

@MainActor
final class KnownHostsStore {
    static let shared = KnownHostsStore()

    private var context: ModelContext?

    func configure(context: ModelContext) {
        self.context = context
    }

    func fetch(host: String, port: Int, username: String) throws -> HostKeyInfo? {
        guard let context else { throw KnownHostsStoreError.notConfigured }
        let key = KnownHostKeyRecord.makeKey(host: host, port: port, username: username)
        var descriptor = FetchDescriptor<KnownHostKeyRecord>(
            predicate: #Predicate { $0.key == key }
        )
        descriptor.fetchLimit = 1
        guard let record = try context.fetch(descriptor).first else {
            return nil
        }
        return HostKeyInfo(
            keyType: record.keyType,
            fingerprint: record.fingerprint,
            publicKey: record.publicKey
        )
    }

    func upsert(host: String, port: Int, username: String, info: HostKeyInfo) throws {
        guard let context else { throw KnownHostsStoreError.notConfigured }
        let key = KnownHostKeyRecord.makeKey(host: host, port: port, username: username)
        var descriptor = FetchDescriptor<KnownHostKeyRecord>(
            predicate: #Predicate { $0.key == key }
        )
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first {
            existing.keyType = info.keyType
            existing.fingerprint = info.fingerprint
            existing.publicKey = info.publicKey
            existing.lastSeenAt = Date()
        } else {
            let record = KnownHostKeyRecord(
                host: host,
                port: port,
                username: username,
                keyType: info.keyType,
                fingerprint: info.fingerprint,
                publicKey: info.publicKey
            )
            context.insert(record)
        }
        try context.save()
    }

    func markSeen(host: String, port: Int, username: String) throws {
        guard let context else { throw KnownHostsStoreError.notConfigured }
        let key = KnownHostKeyRecord.makeKey(host: host, port: port, username: username)
        var descriptor = FetchDescriptor<KnownHostKeyRecord>(
            predicate: #Predicate { $0.key == key }
        )
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first {
            existing.lastSeenAt = Date()
            try context.save()
        }
    }

    func remove(host: String, port: Int, username: String) throws {
        guard let context else { throw KnownHostsStoreError.notConfigured }
        let key = KnownHostKeyRecord.makeKey(host: host, port: port, username: username)
        let descriptor = FetchDescriptor<KnownHostKeyRecord>(
            predicate: #Predicate { $0.key == key }
        )
        let records = try context.fetch(descriptor)
        for record in records {
            context.delete(record)
        }
        try context.save()
    }
}
