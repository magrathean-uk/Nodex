import Foundation
import NodexCore
import SwiftData

struct HostKeyInfo: Equatable {
    let keyType: String
    let fingerprint: String
    let publicKey: String

    init(keyType: String, fingerprint: String, publicKey: String) {
        self.keyType = keyType
        self.fingerprint = normalizeSSHFingerprint(fingerprint)
        self.publicKey = publicKey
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

struct KnownHostTrustedRecordSnapshot: Identifiable, Equatable {
    var id: String { "\(host)|\(port)" }
    let host: String
    let port: Int
    let username: String
    let keyType: String
    let fingerprint: String
    let trustedAt: Date
    let lastSeenAt: Date
}

enum HostKeyTrustAuditAction: String, Codable, CaseIterable {
    case trusted
    case rejected
    case mismatchDetected
    case forgotten

    var title: String {
        switch self {
        case .trusted:
            return "Trusted"
        case .rejected:
            return "Rejected"
        case .mismatchDetected:
            return "Mismatch"
        case .forgotten:
            return "Forgotten"
        }
    }
}

struct HostKeyTrustAuditEvent: Identifiable, Equatable {
    let id: UUID
    let host: String
    let port: Int
    let username: String
    let keyType: String
    let fingerprint: String
    let action: HostKeyTrustAuditAction
    let detail: String?
    let timestamp: Date
}

/// The user's answer to a trust prompt, or its withdrawal: the connect that asked ended before any answer (D75).
enum HostKeyTrustAnswer: Sendable {
    case trusted, rejected, withdrawn
}

@MainActor
@Observable
final class HostKeyPromptCenter {
    static let shared = HostKeyPromptCenter()

    var activePrompt: HostKeyTrustPrompt?
    var activeMismatch: HostKeyMismatchAlert?

    private var continuations: [UUID: CheckedContinuation<HostKeyTrustAnswer, Never>] = [:]
    private var promptQueueState = HostKeyPromptQueueState()
    private var promptValues: [UUID: HostKeyTrustPrompt] = [:]
    /// Handshakes to the host and key of a pending prompt, waiting for its answer (D36).
    private var promptFollowers: [UUID: [(id: UUID, continuation: CheckedContinuation<HostKeyTrustAnswer, Never>)]] = [:]
    /// The host ("host:port") of each server the app holds after a rejected or changed key (D36).
    private var heldEndpoints: [UUID: String] = [:]

    private static func endpoint(_ host: String, _ port: Int) -> String { "\(host.lowercased()):\(port)" }

    /// The app holds `serverID` after a rejected or changed key at host:port (D36): until it releases
    /// it, no alert or prompt for that host is shown, whatever races in the transport; handshakes to it
    /// still fail closed.
    func holdPresentation(for serverID: UUID, host: String, port: Int) {
        heldEndpoints[serverID] = Self.endpoint(host, port)
    }

    /// The user's Connect or Retry for the server: its host may show an alert or prompt again.
    func releasePresentation(for serverID: UUID, host: String, port: Int) {
        let endpoint = Self.endpoint(host, port)
        heldEndpoints = heldEndpoints.filter { $0.key != serverID && $0.value != endpoint }
    }

    func requestTrust(prompt: HostKeyTrustPrompt) async -> HostKeyTrustAnswer {
        // One prompt per host (D36): none for a held host (fails closed). A handshake to a host whose
        // prompt is pending shows nothing more and takes that prompt's answer for the same key; another
        // key fails closed.
        // A check whose connect has already ended is no decision: it neither fails closed here (that would
        // record a rejection and hold the server) nor waits on a prompt it could consume the answer of (D90).
        if Task.isCancelled { return .withdrawn }
        let endpoint = Self.endpoint(prompt.host, prompt.port)
        if heldEndpoints.values.contains(endpoint) { return .rejected }
        if let pending = promptValues.values.first(where: { Self.endpoint($0.host, $0.port) == endpoint }) {
            guard pending.fingerprint == prompt.fingerprint else { return .rejected }
            let followerID = UUID()
            let answer = await withTaskCancellationHandler(operation: {
                await withCheckedContinuation { continuation in
                    promptFollowers[pending.id, default: []].append((followerID, continuation))
                    if Task.isCancelled { dropFollower(followerID, of: pending.id) }
                }
            }, onCancel: {
                Task { @MainActor [followerID, pendingID = pending.id] in
                    self.dropFollower(followerID, of: pendingID)
                }
            })
            // The prompt's own connect ended before any answer: a follower whose connect is still live asks
            // again and owns the prompt now; one whose connect has ended takes the withdrawal (D75).
            guard answer == .withdrawn, !Task.isCancelled else { return answer }
            return await requestTrust(prompt: prompt)
        }
        let promptID = prompt.id
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                continuations[promptID] = continuation
                promptValues[promptID] = prompt
                if Task.isCancelled {
                    cancelPrompt(id: promptID)
                    return
                }
                promptQueueState.enqueue(PromptEnvelope(id: promptID, host: prompt.host))
                syncActivePromptFromQueue()
            }
        }, onCancel: {
            Task { @MainActor [promptID] in
                self.cancelPrompt(id: promptID)
            }
        })
    }

    func respondToPrompt(id: UUID, trust: Bool) {
        finishPrompt(id: id, answer: trust ? .trusted : .rejected)
    }

    /// One alert per host (D36): none while the host is held or its alert is on screen.
    func reportMismatch(_ alert: HostKeyMismatchAlert) {
        let endpoint = Self.endpoint(alert.host, alert.port)
        guard !heldEndpoints.values.contains(endpoint),
            activeMismatch.map({ Self.endpoint($0.host, $0.port) }) != endpoint
        else { return }
        activeMismatch = alert
    }

    func clearMismatch() {
        activeMismatch = nil
    }

    func resetForTesting() {
        var promptIDs = promptQueueState.queuedPrompts.map(\.id)
        if let activeID = promptQueueState.activePrompt?.id {
            promptIDs.insert(activeID, at: 0)
        }
        promptQueueState = HostKeyPromptQueueState()
        activePrompt = nil
        promptValues.removeAll()
        for promptID in promptIDs {
            continuations.removeValue(forKey: promptID)?.resume(returning: .rejected)
        }
        continuations.removeAll()
        promptFollowers.values.joined().forEach { $0.continuation.resume(returning: .rejected) }
        promptFollowers.removeAll()
        heldEndpoints.removeAll()
        activeMismatch = nil
    }

    private func syncActivePromptFromQueue() {
        guard let activeID = promptQueueState.activePrompt?.id else {
            activePrompt = nil
            return
        }
        activePrompt = promptValues[activeID]
    }

    private func finishPrompt(id: UUID, answer: HostKeyTrustAnswer) {
        promptQueueState.respond(to: id)
        promptValues.removeValue(forKey: id)
        if let continuation = continuations.removeValue(forKey: id) {
            continuation.resume(returning: answer)
        }
        promptFollowers.removeValue(forKey: id)?.forEach { $0.continuation.resume(returning: answer) }
        syncActivePromptFromQueue()
    }

    /// A follower's connect ended before any answer: it leaves the prompt, so a later answer is not its own.
    private func dropFollower(_ followerID: UUID, of promptID: UUID) {
        guard let index = promptFollowers[promptID]?.firstIndex(where: { $0.id == followerID }),
            let follower = promptFollowers[promptID]?.remove(at: index)
        else { return }
        follower.continuation.resume(returning: .withdrawn)
    }

    /// The asking connect ended before the user answered; an answer already given stays as given (D75).
    private func cancelPrompt(id: UUID) {
        finishPrompt(id: id, answer: .withdrawn)
    }
}

enum KnownHostsStoreError: Error, LocalizedError {
    case notConfigured

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "The trusted host key store is unavailable, so Nodex will not connect."
        }
    }
}

@MainActor
final class KnownHostsStore {
    static let shared = KnownHostsStore()

    private let maxAuditEvents = 100
    private var context: ModelContext?

    func configure(context: ModelContext) {
        self.context = context
    }

    /// False until the persistent store has opened. Without it a changed host key
    /// would look like an unknown one, so no SSH connection may start.
    var isAvailable: Bool { context != nil }

    /// Reads see saved state only: a fresh context never carries anything another part of the app has staged
    /// on the shared one, so the verifier and Settings agree with what a restart would load.
    private func readContext() throws -> ModelContext {
        guard let context else { throw KnownHostsStoreError.notConfigured }
        return ModelContext(context.container)
    }

    func trustedHosts() throws -> [KnownHostTrustedRecordSnapshot] {
        let context = try readContext()
        var descriptor = FetchDescriptor<KnownHostKeyRecord>(
            sortBy: [
                SortDescriptor(\KnownHostKeyRecord.host, order: .forward),
                SortDescriptor(\KnownHostKeyRecord.port, order: .forward),
            ]
        )
        return try context.fetch(descriptor).map {
            KnownHostTrustedRecordSnapshot(
                host: $0.host,
                port: $0.port,
                username: $0.username,
                keyType: $0.keyType,
                fingerprint: normalizeSSHFingerprint($0.fingerprint),
                trustedAt: $0.trustedAt,
                lastSeenAt: $0.lastSeenAt
            )
        }
    }

    func recentAuditEvents(limit: Int = 20) throws -> [HostKeyTrustAuditEvent] {
        let context = try readContext()
        var descriptor = FetchDescriptor<KnownHostTrustEventRecord>(
            sortBy: [SortDescriptor(\KnownHostTrustEventRecord.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = max(0, limit)
        return try context.fetch(descriptor).map {
            HostKeyTrustAuditEvent(
                id: $0.id,
                host: $0.host,
                port: $0.port,
                username: $0.username,
                keyType: $0.keyType,
                fingerprint: normalizeSSHFingerprint($0.fingerprint),
                action: HostKeyTrustAuditAction(rawValue: $0.actionRaw) ?? .trusted,
                detail: $0.detail,
                timestamp: $0.timestamp
            )
        }
    }

    func recordMismatch(
        host: String,
        port: Int,
        username: String,
        keyType: String,
        oldFingerprint: String,
        newFingerprint: String
    ) throws {
        try appendAuditEvent(
            host: host,
            port: port,
            username: username,
            keyType: keyType,
            fingerprint: newFingerprint,
            action: .mismatchDetected,
            detail: "Previous fingerprint: \(normalizeSSHFingerprint(oldFingerprint))"
        )
    }

    func recordRejected(host: String, port: Int, username: String, info: HostKeyInfo) throws {
        try appendAuditEvent(
            host: host,
            port: port,
            username: username,
            keyType: info.keyType,
            fingerprint: info.fingerprint,
            action: .rejected,
            detail: "Trust request was rejected by the user."
        )
    }

    private func appendAuditEvent(
        host: String,
        port: Int,
        username: String,
        keyType: String,
        fingerprint: String,
        action: HostKeyTrustAuditAction,
        detail: String? = nil
    ) throws {
        guard let context else { throw KnownHostsStoreError.notConfigured }
        try StorePersistence.commitThrowing(context, changes: { scratch in
            try stageAuditEvent(
                in: scratch, host: host, port: port, username: username,
                keyType: keyType, fingerprint: fingerprint, action: action, detail: detail
            )
        })
    }

    /// Inserts an audit event and prunes the oldest beyond the cap; the caller saves.
    private func stageAuditEvent(
        in context: ModelContext,
        host: String,
        port: Int,
        username: String,
        keyType: String,
        fingerprint: String,
        action: HostKeyTrustAuditAction,
        detail: String? = nil
    ) throws {
        let record = KnownHostTrustEventRecord(
            host: host,
            port: port,
            username: username,
            keyType: keyType,
            fingerprint: fingerprint,
            actionRaw: action.rawValue,
            detail: detail
        )
        context.insert(record)

        var descriptor = FetchDescriptor<KnownHostTrustEventRecord>(
            sortBy: [SortDescriptor(\KnownHostTrustEventRecord.timestamp, order: .reverse)]
        )
        descriptor.includePendingChanges = true
        let existing = try context.fetch(descriptor)
        if existing.count > maxAuditEvents {
            for staleRecord in existing.dropFirst(maxAuditEvents) {
                context.delete(staleRecord)
            }
        }
    }

    private func fetchRecordByKey(_ key: String, context: ModelContext) throws -> KnownHostKeyRecord? {
        var descriptor = FetchDescriptor<KnownHostKeyRecord>(
            predicate: #Predicate { $0.key == key }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func snapshot(from record: KnownHostKeyRecord) -> KnownHostRecordSnapshot {
        KnownHostRecordSnapshot(
            key: record.key,
            host: record.host,
            port: record.port,
            username: record.username,
            keyType: record.keyType,
            fingerprint: record.fingerprint,
            publicKey: record.publicKey,
            lastSeenAt: record.lastSeenAt
        )
    }

    private func fetchCandidateRecords(
        host: String,
        port: Int,
        username: String?,
        context: ModelContext
    ) throws -> [KnownHostKeyRecord] {
        let normalizedHost = host.lowercased()
        let normalizedUser = username?.lowercased()
        let key = HostKeyTrustLogic.makeKey(host: normalizedHost, port: port)
        var records: [KnownHostKeyRecord] = []
        var seenKeys = Set<String>()

        func append(_ record: KnownHostKeyRecord?) {
            guard let record, !seenKeys.contains(record.key) else { return }
            seenKeys.insert(record.key)
            records.append(record)
        }

        append(try fetchRecordByKey(key, context: context))

        if let normalizedUser {
            let legacyKey = HostKeyTrustLogic.makeLegacyKey(
                host: normalizedHost,
                port: port,
                username: normalizedUser
            )
            append(try fetchRecordByKey(legacyKey, context: context))
        }

        let descriptor = FetchDescriptor<KnownHostKeyRecord>(
            predicate: #Predicate { $0.host == normalizedHost && $0.port == port }
        )
        for record in try context.fetch(descriptor) {
            append(record)
        }

        return records
    }

    func candidateSnapshots(host: String, port: Int, username: String) throws -> [KnownHostRecordSnapshot] {
        try fetchCandidateRecords(
            host: host,
            port: port,
            username: username,
            context: try readContext()
        ).map(snapshot)
    }

    /// Finds the preferred record and stages its clean-up (key, duplicates) on `context`; the caller saves.
    private func fetchRecord(
        host: String,
        port: Int,
        username: String?,
        in context: ModelContext
    ) throws -> KnownHostKeyRecord? {
        let normalizedHost = host.lowercased()
        let normalizedUser = username?.lowercased()
        let records = try fetchCandidateRecords(
            host: normalizedHost,
            port: port,
            username: normalizedUser,
            context: context
        )
        let snapshots = records.map(snapshot)
        guard let preferred = HostKeyTrustLogic.preferredRecord(
            host: normalizedHost,
            port: port,
            username: normalizedUser ?? "",
            records: snapshots
        ) else {
            return nil
        }
        let primary = records.first { snapshot(from: $0) == preferred }
            ?? records.first { $0.key == preferred.key }
            ?? records.sorted(by: { $0.lastSeenAt > $1.lastSeenAt }).first
        guard let primary else { return nil }
        let resolved = HostKeyTrustLogic.resolveRecord(
            host: normalizedHost,
            port: port,
            username: normalizedUser ?? primary.username,
            records: snapshots
        )

        let resolvedKey = resolved?.key ?? HostKeyTrustLogic.makeKey(host: normalizedHost, port: port)
        if primary.key != resolvedKey {
            primary.key = resolvedKey
        }
        if let resolved, primary.host != resolved.host {
            primary.host = resolved.host
        }
        if primary.port != port {
            primary.port = port
        }
        let resolvedUser = resolved?.username ?? normalizedUser
        if let resolvedUser, primary.username != resolvedUser {
            primary.username = resolvedUser
        }
        if let resolved, primary.fingerprint != resolved.fingerprint {
            primary.fingerprint = resolved.fingerprint
        }

        if records.count > 1 {
            for record in records where record !== primary {
                context.delete(record)
            }
        }

        return primary
    }

    func fetch(host: String, port: Int, username: String) throws -> HostKeyInfo? {
        guard let context else { throw KnownHostsStoreError.notConfigured }
        var found: (info: HostKeyInfo, rawFingerprint: String, id: PersistentIdentifier)?
        try StorePersistence.commitThrowing(context, changes: { scratch in
            guard let record = try fetchRecord(host: host, port: port, username: username, in: scratch) else { return }
            found = (
                HostKeyInfo(
                    keyType: record.keyType,
                    fingerprint: normalizeSSHFingerprint(record.fingerprint),
                    publicKey: record.publicKey
                ),
                record.fingerprint,
                record.persistentModelID
            )
        })
        guard let found else { return nil }
        if found.rawFingerprint != found.info.fingerprint {
            // Rewriting the stored form is best effort: a failed save is logged, and the normalised
            // fingerprint is still returned for this comparison.
            StorePersistence.commit(context, "Normalise saved host key fingerprint", changes: { scratch in
                (scratch.model(for: found.id) as? KnownHostKeyRecord)?.fingerprint = found.info.fingerprint
            })
        }
        return found.info
    }

    func upsert(
        host: String,
        port: Int,
        username: String,
        info: HostKeyInfo,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        guard let context else { throw KnownHostsStoreError.notConfigured }
        let normalizedHost = host.lowercased()
        let normalizedUser = username.lowercased()
        let key = KnownHostKeyRecord.makeKey(host: normalizedHost, port: port)
        // The key and its audit entry are staged on one short-lived context and saved once; a failure
        // leaves nothing staged on the shared context.
        try StorePersistence.commitThrowing(context, changes: { scratch in
            if let existing = try fetchRecord(host: normalizedHost, port: port, username: normalizedUser, in: scratch) {
                existing.key = key
                existing.host = normalizedHost
                existing.port = port
                existing.username = normalizedUser
                existing.keyType = info.keyType
                existing.fingerprint = normalizeSSHFingerprint(info.fingerprint)
                existing.publicKey = info.publicKey
                existing.lastSeenAt = Date()
            } else {
                scratch.insert(KnownHostKeyRecord(
                    host: normalizedHost,
                    port: port,
                    username: normalizedUser,
                    keyType: info.keyType,
                    fingerprint: normalizeSSHFingerprint(info.fingerprint),
                    publicKey: info.publicKey
                ))
            }
            try stageAuditEvent(
                in: scratch,
                host: normalizedHost,
                port: port,
                username: normalizedUser,
                keyType: info.keyType,
                fingerprint: info.fingerprint,
                action: .trusted,
                detail: "Host key saved to the local trust store."
            )
        }, save: save)
    }

    func markSeen(host: String, port: Int, username: String) throws {
        guard let context else { throw KnownHostsStoreError.notConfigured }
        let normalizedHost = host.lowercased()
        let normalizedUser = username.lowercased()
        try StorePersistence.commitThrowing(context, changes: { scratch in
            guard let existing = try fetchRecord(host: normalizedHost, port: port, username: normalizedUser, in: scratch) else { return }
            existing.host = normalizedHost
            existing.port = port
            existing.username = normalizedUser
            existing.lastSeenAt = Date()
        })
    }

    func remove(
        host: String,
        port: Int,
        username: String,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        guard let context else { throw KnownHostsStoreError.notConfigured }
        let normalizedHost = host.lowercased()
        let descriptor = FetchDescriptor<KnownHostKeyRecord>(
            predicate: #Predicate { $0.host == normalizedHost && $0.port == port }
        )
        // The audit entries and the deletions are staged on one short-lived context and saved once: either
        // both persist or neither does, and the shared context is never touched on failure.
        try StorePersistence.commitThrowing(context, changes: { scratch in
            let records = try scratch.fetch(descriptor)
            for record in records {
                try stageAuditEvent(
                    in: scratch,
                    host: record.host,
                    port: record.port,
                    username: record.username,
                    keyType: record.keyType,
                    fingerprint: record.fingerprint,
                    action: .forgotten,
                    detail: "Saved host key was removed from the trust store."
                )
                scratch.delete(record)
            }
            if records.isEmpty {
                try stageAuditEvent(
                    in: scratch,
                    host: normalizedHost,
                    port: port,
                    username: username,
                    keyType: "unknown",
                    fingerprint: "unknown",
                    action: .forgotten,
                    detail: "Saved host key was removed from the trust store."
                )
            }
        }, save: save)
    }

    func count() throws -> Int {
        let context = try readContext()
        let descriptor = FetchDescriptor<KnownHostKeyRecord>()
        return try context.fetch(descriptor).count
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
            let schema = Schema([KnownHostKeyRecord.self, KnownHostTrustEventRecord.self])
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
