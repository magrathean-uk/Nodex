import Foundation
import Testing

/// The app's KnownHostsStore on an in-memory SwiftData container: rows of older versions, and what the list of
/// trust decisions records.
struct HostKeyStoreTests {
    private static let sources = [
        "Nodex/Models/Models.swift",
        "Nodex/Models/Data/PersistentModels.swift",
        "Nodex/Models/Data/MetricRecordData.swift",
        "Nodex/Models/Stores/MetricsStore.swift",
        "Nodex/Core/Utils/Logging.swift",
        "Nodex/Models/Stores/HostKeyTrustStore.swift",
    ]

    private static func run(_ scenario: String) throws -> [String] {
        try SourceHarness.run(
            sourceFiles: sources,
            program: """
            import Darwin
            import Foundation
            import NodexCore
            import SwiftData

            Task { @MainActor in
                do {
                    let container = try ModelContainer(
                        for: Schema([KnownHostKeyRecord.self, KnownHostTrustEventRecord.self, ServerConfigRecord.self, MetricRecordData.self]),
                        configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
                    let shared = container.mainContext
                    let store = KnownHostsStore.shared
                    store.configure(context: shared)
            \(scenario)
                    exit(0)
                } catch {
                    print(error)
                    exit(1)
                }
            }
            dispatchMain()
            """,
            linkNodexCore: true
        )
        .split(whereSeparator: \.isNewline).map(String.init)
    }

    /// Older versions kept one row per user. The first contact moves the row to the host's key; of several rows
    /// for one host the last seen one stays, and the others go.
    @Test(.timeLimit(.minutes(5)))
    func perUserRowsOfOlderVersionsBecomeOneRowPerHost() throws {
        let lines = try Self.run("""
                    @MainActor func oldRow(_ host: String, _ user: String, _ fingerprint: String, seen: TimeInterval) {
                        let row = KnownHostKeyRecord(
                            host: host, port: 22, username: user, keyType: "ssh-ed25519", fingerprint: fingerprint,
                            publicKey: "pub", trustedAt: Date().addingTimeInterval(seen - 60),
                            lastSeenAt: Date().addingTimeInterval(seen))
                        row.key = HostKeyTrustLogic.makeLegacyKey(host: host, port: 22, username: user)
                        shared.insert(row)
                    }
                    @MainActor func rows(_ host: String) throws -> String {
                        try ModelContext(container).fetch(FetchDescriptor<KnownHostKeyRecord>())
                            .filter { $0.host == host }
                            .map { "\\($0.key)=\\($0.fingerprint)" }.sorted().joined(separator: ",")
                    }
                    oldRow("one.example", "alice", "fp-one", seen: -60)
                    oldRow("two.example", "bob", "fp-old", seen: -600)
                    oldRow("two.example", "carol", "fp-new", seen: -60)
                    try shared.save()

                    try store.markSeen(host: "one.example", port: 22, username: "alice")
                    try store.markSeen(host: "two.example", port: 22, username: "dave")
                    print("one \\(try rows("one.example"))")
                    print("two \\(try rows("two.example"))")
        """)
        #expect(lines == ["one one.example|22=fp-one", "two two.example|22=fp-new"])
    }

    /// Deleting a server that never connected removes no key, so it adds no entry; a refusal the user was never
    /// asked about is not listed as the user's rejection.
    @Test(.timeLimit(.minutes(5)))
    func trustDecisionsListOnlyWhatHappened() throws {
        let lines = try Self.run("""
                    let info = HostKeyInfo(keyType: "ecdsa-sha2-nistp256", fingerprint: "SHA256:abc", publicKey: "pub")
                    @MainActor func actions() throws -> [String] {
                        try store.recentAuditEvents(limit: 50).map(\\.action.rawValue).sorted()
                    }
                    try store.remove(host: "never.example", port: 22, username: "root")
                    print("never-saved \\(try actions())")

                    try store.upsert(host: "db.example", port: 22, username: "root", info: info)
                    let other = store.savedKeyType(host: "db.example", port: 2222, username: "root") ?? "none"
                    print("key-type \\(store.savedKeyType(host: "DB.example", port: 22, username: "admin") ?? "none") other-port=\\(other)")
                    try store.remove(host: "db.example", port: 22, username: "root")
                    print("saved \\(try actions())")

                    try store.recordRefused(host: "db.example", port: 22, username: "root", info: info, reason: .otherKeyPending)
                    let refused = try store.recentAuditEvents(limit: 50).first { $0.action == .refused }
                    print("refused by-user=\\(refused?.detail?.contains("rejected by the user") ?? true)")
        """)
        #expect(lines == [
            "never-saved []",
            "key-type ecdsa-sha2-nistp256 other-port=none",
            "saved [\"forgotten\", \"trusted\"]",
            "refused by-user=false",
        ])
    }
}
