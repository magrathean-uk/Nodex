import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #14: the server detail screen saves on disappear. That save must write
/// nothing once the server has been deleted, and a half-finished switch to key
/// auth (Key chosen, no key picked) must keep the saved password.
struct ServerDetailPersistenceTests {
    private static let program = """
    import Darwin
    import Foundation
    import NodexCore
    import SwiftData

    final class MemorySecureStore: SecureStoreAdapter, @unchecked Sendable {
        var items: [String: Data] = [:]
        func save(id: String, data: Data) throws { items[id] = data }
        func read(id: String) -> Data? { items[id] }
        func delete(id: String) { items.removeValue(forKey: id) }
        func deleteAll() { items.removeAll() }
    }

    enum TmuxWorkspacePolicy {
        static func defaultSessionName(for serverID: UUID) -> String {
            TmuxWorkspacePolicyLogic.defaultSessionName(for: serverID)
        }
    }

    @MainActor
    func makeServer(_ id: UUID, auth: AuthMethod) -> HostConfig {
        HostConfig(
            id: id,
            displayName: "box",
            hostname: "box.example",
            port: 22,
            username: "root",
            authMethod: auth,
            pollIntervalSeconds: 5,
            alertLookbackMinutes: 60
        )
    }

    /// Mirrors ServerDetailView: state loaded at init, then the onDisappear save.
    @MainActor
    func persistLikeDetailView(
        coordinator: ServerSetupCoordinator,
        store: ServerPersistenceStore,
        working: HostConfig,
        authChoice: ServerDraft.AuthChoice,
        keyData: Data?,
        passphrase: String
    ) -> ServerSettingsSaveResult? {
        // Same composition as ServerDetailView.persist().
        guard let result = coordinator.saveSettingsEdit(
            ServerSettingsEdit(
                workingServer: working,
                originalServer: store.server(for: working.id),
                authChoice: authChoice,
                password: "",
                keyData: keyData,
                sshKeyPassphrase: passphrase,
                savedSudoPassword: "",
                shouldClearSavedSudoPassword: false,
                passwordlessSudo: false,
                portText: "\\(working.port)"
            )
        ) else { return nil }
        store.update(result.server)
        return result
    }

    Task { @MainActor in
        do {
            let schema = Schema([
                ServerConfigRecord.self,
                MetricRecordData.self,
                KnownHostKeyRecord.self,
                KnownHostTrustEventRecord.self,
            ])
            let container = try ModelContainer(
                for: schema,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
            )
            let context = container.mainContext
            KnownHostsStore.shared.configure(context: context)
            MetricsStore.shared.setModelContext(context)

            // 1. Delete a key-auth server from the detail screen, then leave it.
            let deleteSecrets = MemorySecureStore()
            let deleteVault = CredentialStore(secureStore: deleteSecrets)
            let deleteCoordinator = ServerSetupCoordinator(credentials: deleteVault)
            let deleteStore = ServerPersistenceStore(credentialVault: deleteVault)
            deleteStore.setModelContext(context)
            let keyID = UUID()
            let keyAuth = try deleteCoordinator.saveAuthCredential(
                serverID: keyID,
                authChoice: .sshKey,
                password: "",
                keyData: Data("PRIVATE KEY".utf8),
                passphrase: "pass"
            )
            let keyServer = makeServer(keyID, auth: keyAuth)
            deleteStore.add(keyServer)
            let loaded = deleteCoordinator.savedCredentialState(for: keyServer)
            deleteStore.delete(keyID, metricsStore: MetricsStore.shared)
            _ = persistLikeDetailView(
                coordinator: deleteCoordinator,
                store: deleteStore,
                working: keyServer,
                authChoice: .sshKey,
                keyData: loaded.keyData,
                passphrase: loaded.keyPassphrase
            )
            let leftoverItems = deleteSecrets.items.keys.sorted().joined(separator: "|")
            let serverResurrected = deleteStore.server(for: keyID) != nil

            // 2. Password server: choose Key, pick nothing, leave.
            let editSecrets = MemorySecureStore()
            let editVault = CredentialStore(secureStore: editSecrets)
            let editCoordinator = ServerSetupCoordinator(credentials: editVault)
            let editStore = ServerPersistenceStore(credentialVault: editVault)
            editStore.setModelContext(context)
            let passwordID = UUID()
            let passwordAuth = try editCoordinator.saveAuthCredential(
                serverID: passwordID,
                authChoice: .password,
                password: "hunter2",
                keyData: nil,
                passphrase: nil
            )
            let passwordServer = makeServer(passwordID, auth: passwordAuth)
            editStore.add(passwordServer)
            let result = persistLikeDetailView(
                coordinator: editCoordinator,
                store: editStore,
                working: passwordServer,
                authChoice: .sshKey,
                keyData: nil,
                passphrase: ""
            )
            let keptAuth = result?.server.authMethod == passwordAuth
            let keptPassword = editVault.readString(id: KeychainID.auth(for: passwordID)) == "hunter2"
            let reportsSavedPassword = result?.hasSavedPassword == true

            print("deleted:leftover=[\\(leftoverItems)],resurrected=\\(serverResurrected)")
            print("halfKey:auth=\\(keptAuth),password=\\(keptPassword),hasSaved=\\(reportsSavedPassword)")
            exit(0)
        } catch {
            print(error)
            exit(1)
        }
    }
    dispatchMain()
    """

    private static func run() throws -> [String] {
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/UI/Screens/Onboarding/ServerSetupCoordinator.swift",
                "Nodex/UI/Screens/Onboarding/ServerDraft.swift",
                "Nodex/Models/Stores/ServerPersistenceStore.swift",
                "Nodex/Models/Stores/HostKeyTrustStore.swift",
                "Nodex/Models/Stores/MetricsStore.swift",
                "Nodex/Models/Stores/CredentialStore.swift",
                "Nodex/Models/Data/PersistentModels.swift",
                "Nodex/Models/Data/MetricRecordData.swift",
                "Nodex/Models/Models.swift",
                "Nodex/Core/Utils/Logging.swift",
            ],
            program: program,
            linkNodexCore: true
        )
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    @Test(.timeLimit(.minutes(5)))
    func detailScreenSaveWritesNothingAfterDeleteAndKeepsPasswordOnHalfFinishedKeySwitch() throws {
        let lines = try Self.run()
        #expect(lines.contains("deleted:leftover=[],resurrected=false"), "\(lines)")
        #expect(lines.contains("halfKey:auth=true,password=true,hasSaved=true"), "\(lines)")
    }
}
