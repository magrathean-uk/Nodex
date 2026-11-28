import Foundation
import Testing
@testable import NodexCore

struct NodexCorePolicyTests {
    @Test
    func dockerIdentifiersRejectShellMutation() {
        #expect(DockerCommandPolicy.sanitizeContainerIdentifier("web_01") == "web_01")
        #expect(DockerCommandPolicy.sanitizeContainerIdentifier("web;whoami") == nil)
    }

    @Test
    func runtimePolicyKeepsSudoNonInteractive() {
        let wrapped = SSHRuntimePolicyLogic.sudoWrapped("systemctl restart 'ssh'")
        #expect(wrapped == "sudo -n sh -c 'systemctl restart '\"'\"'ssh'\"'\"''")
        #expect(!wrapped.contains("-S"))
    }

    @Test
    func remoteCommandPlanDefaultsToUserShellOnOpsChannel() {
        let plan = RemoteCommandPlan.shell("uptime", timeout: 12)

        #expect(plan.rawCommand == "uptime")
        #expect(plan.timeout == 12)
        #expect(plan.transport == .shell(channel: .ops))
        #expect(plan.privilege == .user)
    }

    @Test
    func remoteCommandPlanMarksPrivilegedIntentWithoutEmbeddingSecrets() {
        let plan = RemoteCommandPlan
            .shell("systemctl restart ssh", timeout: 30, channel: .logs)
            .requiringSudo()

        #expect(plan.transport == .shell(channel: .logs))
        #expect(plan.privilege == .sudo)
        #expect(!plan.rawCommand.contains("-S"))
        #expect(!plan.rawCommand.localizedCaseInsensitiveContains("password"))
    }

    /// Routing audit (A4): callers select between the shell-pipeline and
    /// direct-channel transports via `RemoteCommandPlan.transport`. The
    /// `direct()` factory is the lone constructor that pins `.direct`,
    /// and the executor honors the field as a per-command routing decision
    /// (RealSSHExecutor.execute(on:plan:) at line 185–199 in RealSSHExecutor.swift).
    @Test
    func remoteCommandPlanDirectFactoryUsesDirectTransport() {
        let plan = RemoteCommandPlan.direct("uname -a", timeout: 5)

        #expect(plan.rawCommand == "uname -a")
        #expect(plan.timeout == 5)
        #expect(plan.transport == .direct)
        #expect(plan.privilege == .user)
    }

    /// All three command channels (`.fast`, `.ops`, `.logs`) must be
    /// constructable via the shell factory and round-trip identically
    /// through equality. The executor caches a separate PTY runner per
    /// (host, channel), so callers picking different channels get
    /// concurrent shell pipelines on the same SSH connection.
    @Test
    func remoteCommandPlanAllChannelVariantsConstructIdentically() {
        let channels: [RemoteCommandChannel] = [.fast, .ops, .logs]
        for channel in channels {
            let plan = RemoteCommandPlan.shell("uptime", timeout: 4, channel: channel)
            #expect(plan.transport == .shell(channel: channel), "channel=\(channel.rawValue)")
            #expect(plan.privilege == .user, "channel=\(channel.rawValue)")
        }
    }

    /// `requiringSudo()` is value-preserving for everything except
    /// privilege. Critical: the transport choice (direct vs which shell
    /// channel) and the timeout MUST round-trip unchanged so escalation
    /// can be applied late without rebuilding the command plan.
    @Test
    func remoteCommandPlanRequiringSudoPreservesTransportAndTimeout() {
        let cases: [RemoteCommandPlan] = [
            .shell("apt update", timeout: 90, channel: .logs),
            .shell("ps -auxf", timeout: 5, channel: .ops),
            .shell("ss -ltn", timeout: 3, channel: .fast),
            .direct("systemctl is-active sshd", timeout: 8),
        ]
        for original in cases {
            let escalated = original.requiringSudo()
            #expect(escalated.rawCommand == original.rawCommand)
            #expect(escalated.timeout == original.timeout)
            #expect(escalated.transport == original.transport)
            #expect(escalated.privilege == .sudo)
        }
    }

    /// Direct transport with sudo escalation is a valid combination —
    /// the executor's plan handler dispatches to `executeDirect` after
    /// priming the sudo ticket via `sudoSession`. Cover the path so a
    /// future refactor doesn't accidentally reject the combination.
    @Test
    func remoteCommandPlanDirectPlusSudoIsRepresentable() {
        let plan = RemoteCommandPlan.direct("apt-mark hold linux-image", timeout: 30)
            .requiringSudo()

        #expect(plan.transport == .direct)
        #expect(plan.privilege == .sudo)
    }

    /// `RemoteCommandPlan` is `Equatable`/`Sendable` — value semantics
    /// must hold so plans can be built once and reused across actors,
    /// and so test assertions on the (transport, privilege, command,
    /// timeout) tuple work via `==`.
    @Test
    func remoteCommandPlanEqualityIsStructural() {
        let a = RemoteCommandPlan.shell("uptime", timeout: 5)
        let b = RemoteCommandPlan.shell("uptime", timeout: 5)
        let c = RemoteCommandPlan.shell("uptime", timeout: 5).requiringSudo()
        let d = RemoteCommandPlan.direct("uptime", timeout: 5)

        #expect(a == b, "identical plans equal")
        #expect(a != c, "privilege differs → not equal")
        #expect(a != d, "transport differs → not equal")
    }

    @Test
    func hostKeyLogicNormalizesLegacyRecords() {
        let record = KnownHostRecordSnapshot(
            key: "node.example|22|root",
            host: "node.example",
            port: 22,
            username: "root",
            fingerprint: "SHA256:abc===",
            lastSeenAt: Date(timeIntervalSince1970: 1)
        )

        let resolved = HostKeyTrustLogic.resolveRecord(
            host: "node.example",
            port: 22,
            username: "root",
            records: [record]
        )

        #expect(resolved?.key == "node.example|22")
        #expect(resolved?.fingerprint == "SHA256:abc")
    }

    @Test
    func redactionScrubsSecrets() {
        #expect(
            RedactionLogic.redactedSSHLogMessage("password=secret token=abc")
                == "password=[redacted] token=[redacted]"
        )
    }

    @Test
    func credentialStoreSavesMigratesAndClearsSecrets() throws {
        let backing = FakeSecureStore()
        let store = CredentialStore(secureStore: backing)
        let serverID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let oldID = "legacy-auth"
        let newID = CredentialIdentifiers.auth(for: serverID)

        try store.saveString("old", id: oldID)
        try store.saveString("phrase", id: CredentialIdentifiers.passphraseCompanion(for: oldID))
        let migrated = try store.migrateSecret(from: oldID, to: newID)

        #expect(migrated == newID)
        #expect(store.readString(id: newID) == "old")
        #expect(store.readString(id: CredentialIdentifiers.passphraseCompanion(for: newID)) == "phrase")
        #expect(store.readData(id: oldID) == nil)

        let whitespacePassphrase = "  SSH key passphrase \n"
        try store.savePassphrase(whitespacePassphrase, companionFor: newID)
        #expect(
            store.readString(id: CredentialIdentifiers.passphraseCompanion(for: newID))
                == whitespacePassphrase
        )

        let sudoID = try store.saveSudoPassword("sudo", serverID: serverID)
        #expect(store.resolution(authSecretID: newID, sudoSecretID: sudoID).hasSudoSecret)

        store.clearServerSecrets(serverID: serverID, authSecretID: newID, sudoSecretID: sudoID)
        #expect(!store.hasSecret(id: newID))
        #expect(!store.hasSecret(id: sudoID))
    }

    @Test
    func migrationKeepsTheOldItemsWhenThePassphraseCopyFails() throws {
        let backing = FakeSecureStore()
        let store = CredentialStore(secureStore: backing)
        let oldID = "auth-alt-server"
        let newID = "auth-server"
        try store.saveString("key", id: oldID)
        try store.saveString("phrase", id: CredentialIdentifiers.passphraseCompanion(for: oldID))
        backing.failSaves = [CredentialIdentifiers.passphraseCompanion(for: newID)]

        #expect(throws: (any Error).self) { try store.migrateSecret(from: oldID, to: newID) }
        #expect(store.readString(id: oldID) == "key")
        #expect(store.readString(id: CredentialIdentifiers.passphraseCompanion(for: oldID)) == "phrase")
        // No staged copy is left for a later server delete to miss.
        #expect(store.readData(id: newID) == nil)
    }

    @Test
    func migrationKeepsEverythingWhenThePassphraseCannotBeRead() throws {
        let backing = FakeSecureStore()
        let store = CredentialStore(secureStore: backing)
        let oldID = "legacy-key"
        let newID = "auth-server"
        try store.saveString("key", id: oldID)
        try store.saveString("phrase", id: CredentialIdentifiers.passphraseCompanion(for: oldID))
        backing.locked = [CredentialIdentifiers.passphraseCompanion(for: oldID)]

        #expect(throws: (any Error).self) { try store.migrateSecret(from: oldID, to: newID) }
        backing.locked = []
        #expect(store.readString(id: oldID) == "key")
        #expect(store.readString(id: CredentialIdentifiers.passphraseCompanion(for: oldID)) == "phrase")
        #expect(store.readData(id: newID) == nil)
    }

    @Test
    func credentialVaultInterfaceCoversSaveResolveMigrateAndDelete() throws {
        let backing = FakeSecureStore()
        let vault: any CredentialVault = CredentialStore(secureStore: backing)
        let serverID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
        let legacyID = "legacy-password"

        try vault.saveString("secret", id: legacyID)
        let stableID = try vault.migrateSecret(
            from: legacyID,
            to: CredentialIdentifiers.auth(for: serverID)
        )

        #expect(vault.resolution(authSecretID: stableID, sudoSecretID: nil).hasAuthSecret)
        vault.deleteSecret(id: stableID)
        #expect(!vault.resolution(authSecretID: stableID, sudoSecretID: nil).hasAuthSecret)
    }
}

private final class FakeSecureStore: SecureStoreAdapter, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    /// Writes to these fail.
    var failSaves: Set<String> = []
    struct WriteFailed: Error {}

    func save(id: String, data: Data) throws {
        if failSaves.contains(id) { throw WriteFailed() }
        lock.lock()
        values[id] = data
        lock.unlock()
    }

    /// Reads of these fail as on a locked device.
    var locked: Set<String> = []

    func read(id: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return locked.contains(id) ? nil : values[id]
    }

    func presence(id: String) -> SecureItemPresence {
        if locked.contains(id) { return .unknown }
        return read(id: id) == nil ? .absent : .present
    }

    func delete(id: String) {
        lock.lock()
        values[id] = nil
        lock.unlock()
    }

    func deleteAll() {
        lock.lock()
        values.removeAll()
        lock.unlock()
    }
}
