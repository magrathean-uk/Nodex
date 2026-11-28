import Foundation
import Testing

@testable import NodexLogicChecks

/// The server detail screen saves when it disappears. These checks run the real
/// load (ServerDetailFormState), save-on-leave decision (ServerDetailLeavePolicy),
/// coordinator and store against an in-memory Keychain.
/// Issue #14: nothing is written once the server has been deleted, and an unfinished
/// auth change (Key with no key picked, or an encrypted key whose passphrase was never
/// given) keeps the saved credential. Visiting an imported key-file server keeps its
/// passphrase. Issue #15: the demo server's screen saves nothing in demo mode, so Exit
/// deletes only the fixture.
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

    let demoID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    @MainActor
    final class Env {
        let secrets = MemorySecureStore()
        let vault: CredentialStore<MemorySecureStore>
        let coordinator: ServerSetupCoordinator
        let store: ServerPersistenceStore

        init(context: ModelContext) {
            vault = CredentialStore(secureStore: secrets)
            coordinator = ServerSetupCoordinator(credentials: vault)
            store = ServerPersistenceStore(credentialVault: vault)
            store.setModelContext(context)
        }

        /// What ServerDetailView.init loads.
        func open(_ id: UUID) -> ServerDetailFormState {
            let server = store.server(for: id)!
            return ServerDetailFormState(loading: server, saved: coordinator.savedCredentialState(for: server))
        }

        /// What ServerDetailView.persist() does on disappear.
        @discardableResult
        func leave(_ form: ServerDetailFormState, isDemoMode: Bool = false) -> ServerSettingsSaveResult? {
            guard let edit = ServerDetailLeavePolicy.settingsEdit(
                for: form,
                savedServers: store.servers,
                isDemoMode: isDemoMode,
                demoServerID: demoID
            ), let result = coordinator.saveSettingsEdit(edit) else { return nil }
            store.update(result.server)
            return result
        }

        var itemKeys: String { secrets.items.keys.sorted().joined(separator: "|") }
    }

    @MainActor
    func makeServer(_ id: UUID, auth: AuthMethod, host: String = "box.example") -> HostConfig {
        HostConfig(
            id: id,
            displayName: "box",
            hostname: host,
            port: 22,
            username: "root",
            authMethod: auth,
            pollIntervalSeconds: 5,
            alertLookbackMinutes: 60
        )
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
            do {
                let env = Env(context: context)
                let id = UUID()
                let auth = try env.coordinator.saveAuthCredential(
                    serverID: id, authChoice: .sshKey, password: "",
                    keyData: Data("PRIVATE KEY".utf8), passphrase: "pass"
                )
                env.store.add(makeServer(id, auth: auth))
                let form = env.open(id)
                env.store.delete(id, metricsStore: MetricsStore.shared)
                let saved = env.leave(form) != nil
                print("deleted:leftover=[\\(env.itemKeys)],resurrected=\\(env.store.server(for: id) != nil),saved=\\(saved)")
            }

            // 2. Password server: choose Key, pick nothing, leave.
            do {
                let env = Env(context: context)
                let id = UUID()
                let auth = try env.coordinator.saveAuthCredential(
                    serverID: id, authChoice: .password, password: "hunter2", keyData: nil, passphrase: nil
                )
                env.store.add(makeServer(id, auth: auth))
                var form = env.open(id)
                form.authChoice = .sshKey
                let result = env.leave(form)
                let keptAuth = env.store.server(for: id)?.authMethod == auth
                let keptPassword = env.vault.readString(id: KeychainID.auth(for: id)) == "hunter2"
                print("halfKey:auth=\\(keptAuth),password=\\(keptPassword),hasSaved=\\(result?.hasSavedPassword == true)")
            }

            // 3. Demo mode: type a real host and password into the demo server, leave, then Exit.
            do {
                let env = Env(context: context)
                env.store.add(makeServer(demoID, auth: .none, host: "demo.nodex.app"))
                var form = env.open(demoID)
                form.workingServer.hostname = "real.example"
                form.workingServer.username = "admin"
                form.authChoice = .password
                form.password = "real-secret"
                let saved = env.leave(form, isDemoMode: true) != nil
                let hostAfterLeave = env.store.server(for: demoID)?.hostname ?? "nil"
                let secretsAfterLeave = env.secrets.items.count
                env.store.delete(demoID, metricsStore: MetricsStore.shared)  // disableDemoMode
                print("demo:saved=\\(saved),host=\\(hostAfterLeave),secrets=\\(secretsAfterLeave),serversAfterExit=\\(env.store.servers.count)")
            }

            // 4. Password server: choose Key, import an encrypted key, leave before giving its passphrase.
            do {
                let env = Env(context: context)
                let id = UUID()
                let auth = try env.coordinator.saveAuthCredential(
                    serverID: id, authChoice: .password, password: "hunter2", keyData: nil, passphrase: nil
                )
                env.store.add(makeServer(id, auth: auth))
                var form = env.open(id)
                form.authChoice = .sshKey
                form.keyData = Data("ENCRYPTED KEY".utf8)
                form.keyAwaitingPassphrase = true
                let result = env.leave(form)
                let keptAuth = env.store.server(for: id)?.authMethod == auth
                let keptPassword = env.vault.readString(id: KeychainID.auth(for: id)) == "hunter2"
                print("lockedKey:auth=\\(keptAuth),password=\\(keptPassword),hasSaved=\\(result?.hasSavedPassword == true)")

                // The passphrase given and confirmed: the key replaces the password.
                form.sshKeyPassphrase = "pp"
                form.keyAwaitingPassphrase = false
                env.leave(form)
                let isKey = env.store.server(for: id)?.authMethod == .keyData(keychainID: KeychainID.auth(for: id))
                let key = env.vault.readData(id: KeychainID.auth(for: id)) == Data("ENCRYPTED KEY".utf8)
                let passphrase = env.vault.readString(id: KeychainID.authPassphrase(for: id)) ?? "nil"
                print("unlockedKey:keyAuth=\\(isKey),key=\\(key),passphrase=\\(passphrase)")
            }

            // 5. Imported key-file server with a saved passphrase: open and leave twice untouched.
            do {
                let env = Env(context: context)
                let id = UUID()
                env.store.add(makeServer(id, auth: .keyFile("~/.ssh/id_ed25519")))
                var form = env.open(id)
                form.sshKeyPassphrase = "file-pass"
                env.leave(form)
                env.leave(env.open(id))
                env.leave(env.open(id))
                let kept = env.vault.readString(id: KeychainID.authPassphrase(for: id)) ?? "nil"
                var cleared = env.open(id)
                cleared.sshKeyPassphrase = ""
                env.leave(cleared)
                let afterClear = env.vault.readString(id: KeychainID.authPassphrase(for: id)) ?? "nil"
                print("keyFile:kept=\\(kept),afterExplicitClear=\\(afterClear),auth=\\(env.store.server(for: id)?.authMethod == .keyFile("~/.ssh/id_ed25519"))")
            }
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
    func detailScreenLeaveSavesOnlyCompleteChanges() throws {
        let lines = try Self.run()
        // #14: nothing written after delete; Key with no key picked keeps the password.
        #expect(lines.contains("deleted:leftover=[],resurrected=false,saved=false"), "\(lines)")
        #expect(lines.contains("halfKey:auth=true,password=true,hasSaved=true"), "\(lines)")
        // Review finding 1: demo server edits are not saved, so Exit removes only the fixture.
        #expect(lines.contains("demo:saved=false,host=demo.nodex.app,secrets=0,serversAfterExit=0"), "\(lines)")
        // Review finding 2: a locked key does not replace the password until its passphrase is given.
        #expect(lines.contains("lockedKey:auth=true,password=true,hasSaved=true"), "\(lines)")
        #expect(lines.contains("unlockedKey:keyAuth=true,key=true,passphrase=pp"), "\(lines)")
        // Review finding 3: visiting a key-file server keeps its passphrase; clearing it deletes it.
        #expect(lines.contains("keyFile:kept=file-pass,afterExplicitClear=nil,auth=true"), "\(lines)")
    }

    /// The view must use the tested load and leave functions, with the store's list
    /// (not its own copy) as the saved servers, and lock the demo server's fields.
    @Test
    func detailViewUsesTheTestedLoadAndLeaveFunctions() throws {
        let text = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Screens/Settings/ServerDetailView.swift"),
            encoding: .utf8
        )
        let initStart = try #require(text.range(of: "init(server: HostConfig, settings: SettingsState)"))
        let initEnd = try #require(text.range(of: "private func sectionHeader", range: initStart.upperBound..<text.endIndex))
        let initBody = String(text[initStart.upperBound..<initEnd.lowerBound])
        #expect(initBody.contains("ServerDetailFormState(loading: server"))

        let persistStart = try #require(text.range(of: "private func persist()"))
        let persistEnd = try #require(text.range(of: "private func handlePowerActionTap", range: persistStart.upperBound..<text.endIndex))
        let persistBody = String(text[persistStart.upperBound..<persistEnd.lowerBound])
        #expect(persistBody.contains("ServerDetailLeavePolicy.settingsEdit("))
        #expect(persistBody.contains("savedServers: settings.servers"))
        #expect(persistBody.contains("isDemoMode: settings.isDemoMode"))
        #expect(persistBody.contains("setup.saveSettingsEdit(edit)"))
        #expect(!persistBody.contains("?? workingServer"))
        #expect(!persistBody.contains("ServerSettingsEdit("))

        #expect(text.components(separatedBy: ".disabled(isDemoServer)").count - 1 >= 3)
    }
}
