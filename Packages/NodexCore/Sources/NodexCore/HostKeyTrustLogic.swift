import Foundation

public struct PromptEnvelope: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let host: String

    public init(id: UUID = UUID(), host: String) {
        self.id = id
        self.host = host
    }
}

public struct HostKeyPromptQueueState: Equatable, Sendable {
    public private(set) var activePrompt: PromptEnvelope?
    public private(set) var queuedPrompts: [PromptEnvelope] = []

    public init() {}

    public mutating func enqueue(_ prompt: PromptEnvelope) {
        if activePrompt == nil {
            activePrompt = prompt
        } else {
            queuedPrompts.append(prompt)
        }
    }

    public mutating func respond(to id: UUID) {
        if activePrompt?.id == id {
            activePrompt = nil
            advancePromptQueueIfNeeded()
            return
        }

        if let queuedIndex = queuedPrompts.firstIndex(where: { $0.id == id }) {
            queuedPrompts.remove(at: queuedIndex)
        }
    }

    public mutating func advancePromptQueueIfNeeded() {
        guard activePrompt == nil, !queuedPrompts.isEmpty else { return }
        activePrompt = queuedPrompts.removeFirst()
    }
}

public struct KnownHostRecordSnapshot: Equatable, Sendable {
    public let key: String
    public let host: String
    public let port: Int
    public let username: String
    public let keyType: String
    public let fingerprint: String
    public let publicKey: String
    public let lastSeenAt: Date

    public init(
        key: String,
        host: String,
        port: Int,
        username: String,
        keyType: String = "",
        fingerprint: String,
        publicKey: String = "",
        lastSeenAt: Date
    ) {
        self.key = key
        self.host = host
        self.port = port
        self.username = username
        self.keyType = keyType
        self.fingerprint = fingerprint
        self.publicKey = publicKey
        self.lastSeenAt = lastSeenAt
    }
}

/// Why a host key was turned down without asking the user. Both fail closed.
public enum HostKeyAutomaticRefusal: Equatable, Sendable {
    /// The host is on hold after an earlier rejected or changed key, until the user reconnects.
    case endpointHeld
    /// The host presented this key while the prompt for another key of the same host was still open.
    case otherKeyPending

    /// What the list of trust decisions says about it.
    public var auditDetail: String {
        switch self {
        case .endpointHeld:
            return "Refused without asking: this host is on hold after an earlier host key decision."
        case .otherKeyPending:
            return "Refused without asking: the host presented this key while a prompt for a different key was open."
        }
    }
}

public enum HostKeyTrustEvaluationResult: Equatable, Sendable {
    case trusted(KnownHostRecordSnapshot)
    case promptRequired
    case mismatch(KnownHostRecordSnapshot)
}

public enum HostKeyTrustLogic {
    public static func normalizeFingerprint(_ fingerprint: String) -> String {
        let trimmed = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("SHA256:") else { return trimmed }
        let suffix = String(trimmed.dropFirst("SHA256:".count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        return "SHA256:\(suffix)"
    }

    public static func preferredRecord(
        host: String,
        port: Int,
        username: String,
        records: [KnownHostRecordSnapshot]
    ) -> KnownHostRecordSnapshot? {
        let normalizedHost = host.lowercased()
        let normalizedUser = username.lowercased()
        let primaryKey = makeKey(host: normalizedHost, port: port)

        if let exact = records.first(where: { $0.key == primaryKey }) {
            return exact
        }

        let legacyKey = makeLegacyKey(host: normalizedHost, port: port, username: normalizedUser)
        if let legacy = records.first(where: { $0.key == legacyKey }) {
            return legacy
        }

        return records
            .filter { $0.host.lowercased() == normalizedHost && $0.port == port }
            .sorted { $0.lastSeenAt > $1.lastSeenAt }
            .first
    }

    public static func resolveRecord(
        host: String,
        port: Int,
        username: String,
        records: [KnownHostRecordSnapshot]
    ) -> KnownHostRecordSnapshot? {
        guard let record = preferredRecord(host: host, port: port, username: username, records: records)
        else {
            return nil
        }

        return KnownHostRecordSnapshot(
            key: makeKey(host: host, port: port),
            host: host.lowercased(),
            port: port,
            username: username.lowercased(),
            keyType: record.keyType,
            fingerprint: normalizeFingerprint(record.fingerprint),
            publicKey: record.publicKey,
            lastSeenAt: record.lastSeenAt
        )
    }

    public static func evaluate(
        host: String,
        port: Int,
        username: String,
        presentedKeyType: String,
        presentedFingerprint: String,
        records: [KnownHostRecordSnapshot]
    ) -> HostKeyTrustEvaluationResult {
        guard let record = resolveRecord(host: host, port: port, username: username, records: records) else {
            return .promptRequired
        }

        let normalizedFingerprint = normalizeFingerprint(presentedFingerprint)
        if record.fingerprint == normalizedFingerprint && record.keyType == presentedKeyType {
            return .trusted(record)
        }

        return .mismatch(record)
    }

    public static func makeKey(host: String, port: Int) -> String {
        "\(host.lowercased())|\(port)"
    }

    public static func makeLegacyKey(host: String, port: Int, username: String) -> String {
        "\(host.lowercased())|\(port)|\(username.lowercased())"
    }
}
