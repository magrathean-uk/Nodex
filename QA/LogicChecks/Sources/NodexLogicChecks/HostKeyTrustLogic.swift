import Foundation

public struct KnownHostRecordSnapshot: Equatable {
    public let key: String
    public let host: String
    public let port: Int
    public let username: String
    public let fingerprint: String
    public let lastSeenAt: Date

    public init(
        key: String,
        host: String,
        port: Int,
        username: String,
        fingerprint: String,
        lastSeenAt: Date
    ) {
        self.key = key
        self.host = host
        self.port = port
        self.username = username
        self.fingerprint = fingerprint
        self.lastSeenAt = lastSeenAt
    }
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
            .filter { $0.host == normalizedHost && $0.port == port }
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
            fingerprint: normalizeFingerprint(record.fingerprint),
            lastSeenAt: record.lastSeenAt
        )
    }

    public static func makeKey(host: String, port: Int) -> String {
        "\(host.lowercased())|\(port)"
    }

    public static func makeLegacyKey(host: String, port: Int, username: String) -> String {
        "\(host.lowercased())|\(port)|\(username.lowercased())"
    }
}
