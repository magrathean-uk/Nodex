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

        let sudoID = try store.saveSudoPassword("sudo", serverID: serverID)
        #expect(store.resolution(authSecretID: newID, sudoSecretID: sudoID).hasSudoSecret)

        store.clearServerSecrets(serverID: serverID, authSecretID: newID, sudoSecretID: sudoID)
        #expect(!store.hasSecret(id: newID))
        #expect(!store.hasSecret(id: sudoID))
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

    func save(id: String, data: Data) throws {
        lock.lock()
        values[id] = data
        lock.unlock()
    }

    func read(id: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return values[id]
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
