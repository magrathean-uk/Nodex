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
        self.fingerprint = normalizeSSHFingerprint(fingerprint)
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
        let fingerprint = normalizeSSHFingerprint("SHA256:\(Data(digest).base64EncodedString())")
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
    private var queuedPrompts: [HostKeyTrustPrompt] = []

    func requestTrust(prompt: HostKeyTrustPrompt) async -> Bool {
        await withCheckedContinuation { continuation in
            continuations[prompt.id] = continuation
            if activePrompt == nil {
                activePrompt = prompt
            } else {
                queuedPrompts.append(prompt)
            }
        }
    }

    func respondToPrompt(id: UUID, trust: Bool) {
        if let continuation = continuations.removeValue(forKey: id) {
            continuation.resume(returning: trust)
        }

        if activePrompt?.id == id {
            activePrompt = nil
            advancePromptQueueIfNeeded()
            return
        }

        if let queuedIndex = queuedPrompts.firstIndex(where: { $0.id == id }) {
            queuedPrompts.remove(at: queuedIndex)
        }
    }

    func reportMismatch(_ alert: HostKeyMismatchAlert) {
        activeMismatch = alert
    }

    func clearMismatch() {
        activeMismatch = nil
    }

    private func advancePromptQueueIfNeeded() {
        guard activePrompt == nil, !queuedPrompts.isEmpty else { return }
        activePrompt = queuedPrompts.removeFirst()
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

    private func fetchRecordByKey(_ key: String, context: ModelContext) throws -> KnownHostKeyRecord? {
        var descriptor = FetchDescriptor<KnownHostKeyRecord>(
            predicate: #Predicate { $0.key == key }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func fetchRecord(host: String, port: Int, username: String?) throws -> KnownHostKeyRecord? {
        guard let context else { throw KnownHostsStoreError.notConfigured }
        let normalizedHost = host.lowercased()
        let normalizedUser = username?.lowercased()
        let key = KnownHostKeyRecord.makeKey(host: normalizedHost, port: port)

        if let record = try fetchRecordByKey(key, context: context) {
            return record
        }

        if let normalizedUser {
            let legacyKey = KnownHostKeyRecord.legacyKey(
                host: normalizedHost,
                port: port,
                username: normalizedUser
            )
            if let record = try fetchRecordByKey(legacyKey, context: context) {
                record.key = key
                record.host = normalizedHost
                record.port = port
                record.username = normalizedUser
                try context.save()
                return record
            }
        }

        let descriptor = FetchDescriptor<KnownHostKeyRecord>(
            predicate: #Predicate { $0.host == normalizedHost && $0.port == port }
        )
        let records = try context.fetch(descriptor)
        guard let primary = records.sorted(by: { $0.lastSeenAt > $1.lastSeenAt }).first else {
            return nil
        }

        var didChange = false
        if primary.key != key {
            primary.key = key
            didChange = true
        }
        if primary.host != normalizedHost {
            primary.host = normalizedHost
            didChange = true
        }
        if primary.port != port {
            primary.port = port
            didChange = true
        }
        if let normalizedUser, primary.username != normalizedUser {
            primary.username = normalizedUser
            didChange = true
        }

        if records.count > 1 {
            for record in records where record !== primary {
                context.delete(record)
            }
            didChange = true
        }

        if didChange {
            try context.save()
        }
        return primary
    }

    func fetch(host: String, port: Int, username: String) throws -> HostKeyInfo? {
        guard let record = try fetchRecord(host: host, port: port, username: username) else {
            return nil
        }
        let normalizedFingerprint = normalizeSSHFingerprint(record.fingerprint)
        if record.fingerprint != normalizedFingerprint, let context {
            record.fingerprint = normalizedFingerprint
            try? context.save()
        }
        return HostKeyInfo(
            keyType: record.keyType,
            fingerprint: normalizedFingerprint,
            publicKey: record.publicKey
        )
    }

    func upsert(host: String, port: Int, username: String, info: HostKeyInfo) throws {
        guard let context else { throw KnownHostsStoreError.notConfigured }
        let normalizedHost = host.lowercased()
        let normalizedUser = username.lowercased()
        let key = KnownHostKeyRecord.makeKey(host: normalizedHost, port: port)
        if let existing = try fetchRecord(host: normalizedHost, port: port, username: normalizedUser) {
            existing.key = key
            existing.host = normalizedHost
            existing.port = port
            existing.username = normalizedUser
            existing.keyType = info.keyType
            existing.fingerprint = normalizeSSHFingerprint(info.fingerprint)
            existing.publicKey = info.publicKey
            existing.lastSeenAt = Date()
        } else {
            let record = KnownHostKeyRecord(
                host: normalizedHost,
                port: port,
                username: normalizedUser,
                keyType: info.keyType,
                fingerprint: normalizeSSHFingerprint(info.fingerprint),
                publicKey: info.publicKey
            )
            context.insert(record)
        }
        try context.save()
    }

    func markSeen(host: String, port: Int, username: String) throws {
        guard let context else { throw KnownHostsStoreError.notConfigured }
        let normalizedHost = host.lowercased()
        let normalizedUser = username.lowercased()
        if let existing = try fetchRecord(host: normalizedHost, port: port, username: normalizedUser) {
            existing.host = normalizedHost
            existing.port = port
            existing.username = normalizedUser
            existing.lastSeenAt = Date()
            try context.save()
        }
    }

    func remove(host: String, port: Int, username: String) throws {
        guard let context else { throw KnownHostsStoreError.notConfigured }
        let normalizedHost = host.lowercased()
        let descriptor = FetchDescriptor<KnownHostKeyRecord>(
            predicate: #Predicate { $0.host == normalizedHost && $0.port == port }
        )
        let records = try context.fetch(descriptor)
        for record in records {
            context.delete(record)
        }
        try context.save()
    }
}

#if DEBUG
@MainActor
enum HostKeyMigrationHarness {
    struct Report {
        let legacyMigration: Bool
        let duplicatesCollapsed: Bool
        let errorMessage: String?
    }

    static func run() -> Report {
        do {
            let schema = Schema([KnownHostKeyRecord.self])
            let config = ModelConfiguration(
                "HostKeyMigrationHarness",
                schema: schema,
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
            let container = try ModelContainer(for: schema, configurations: [config])
            let context = container.mainContext
            let store = KnownHostsStore()
            store.configure(context: context)

            let host = "example.com"
            let port = 22
            let legacy = KnownHostKeyRecord(
                host: host,
                port: port,
                username: "alice",
                keyType: "ssh-ed25519",
                fingerprint: "fp-legacy",
                publicKey: "pub-legacy"
            )
            legacy.key = KnownHostKeyRecord.legacyKey(host: host, port: port, username: "alice")
            context.insert(legacy)
            try context.save()

            _ = try store.fetch(host: host, port: port, username: "alice")
            let migratedKey = KnownHostKeyRecord.makeKey(host: host, port: port)
            var migratedDescriptor = FetchDescriptor<KnownHostKeyRecord>(
                predicate: #Predicate { $0.key == migratedKey }
            )
            migratedDescriptor.fetchLimit = 1
            let legacyMigration = (try context.fetch(migratedDescriptor).first != nil)

            let dupHost = "dup.example.com"
            let older = KnownHostKeyRecord(
                host: dupHost,
                port: port,
                username: "bob",
                keyType: "ssh-ed25519",
                fingerprint: "fp-old",
                publicKey: "pub-old",
                trustedAt: Date().addingTimeInterval(-600),
                lastSeenAt: Date().addingTimeInterval(-60)
            )
            older.key = KnownHostKeyRecord.legacyKey(host: dupHost, port: port, username: "bob")

            let newer = KnownHostKeyRecord(
                host: dupHost,
                port: port,
                username: "carol",
                keyType: "ssh-ed25519",
                fingerprint: "fp-new",
                publicKey: "pub-new",
                trustedAt: Date().addingTimeInterval(-300),
                lastSeenAt: Date()
            )
            newer.key = KnownHostKeyRecord.legacyKey(host: dupHost, port: port, username: "carol")

            context.insert(older)
            context.insert(newer)
            try context.save()

            _ = try store.fetch(host: dupHost, port: port, username: "carol")
            let normalizedDupHost = dupHost.lowercased()
            let dupDescriptor = FetchDescriptor<KnownHostKeyRecord>(
                predicate: #Predicate { $0.host == normalizedDupHost && $0.port == port }
            )
            let dupRecords = try context.fetch(dupDescriptor)
            let duplicatesCollapsed = dupRecords.count == 1 && dupRecords.first?.fingerprint == "fp-new"

            return Report(
                legacyMigration: legacyMigration,
                duplicatesCollapsed: duplicatesCollapsed,
                errorMessage: nil
            )
        } catch {
            return Report(
                legacyMigration: false,
                duplicatesCollapsed: false,
                errorMessage: error.localizedDescription
            )
        }
    }
}
#endif
