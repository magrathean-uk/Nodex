import Foundation
import Testing

@testable import NodexLogicChecks

/// The server detail screen saves when it disappears. These checks run the real load
/// (ServerDetailFormState), leave decision (ServerDetailLeavePolicy and the one auth decision
/// in ServerDetailAuthPolicy), coordinator and store against an in-memory Keychain.
/// The "Screen" actions mirror ServerDetailView's handlers; the view's own handlers and
/// persist() are pinned to the same calls by detailViewUsesTheTestedLoadAndLeaveFunctions.
/// Key validation: the view passes validatePrivateKeyData (pinned below); the harness cannot
/// link NIOSSH, so a stand-in with the same outcomes is passed here: "PLAIN" keys open with
/// any passphrase, "ENC:<p>" keys only with <p>.
struct ServerDetailPersistenceTests {
    static let prelude = """
    import Darwin
    import Foundation
    import NodexCore
    import Security
    import SwiftData

    final class MemorySecureStore: SecureStoreAdapter, @unchecked Sendable {
        var items: [String: Data] = [:]
        /// Reads of these fail as on a locked device; deletes still work.
        var locked: Set<String> = []
        /// Writes to these fail.
        var failSaves: Set<String> = []
        /// Saves that may still succeed before every later save fails (nil: no limit).
        var saveBudget: Int?
        /// Save attempts so far.
        var saves = 0
        struct WriteFailed: Error {}
        func save(id: String, data: Data) throws {
            saves += 1
            if failSaves.contains(id) { throw WriteFailed() }
            if let budget = saveBudget {
                guard budget > 0 else { throw WriteFailed() }
                saveBudget = budget - 1
            }
            items[id] = data
        }
        func read(id: String) -> Data? { locked.contains(id) ? nil : items[id] }
        func delete(id: String) { items.removeValue(forKey: id) }
        func deleteAll() { items.removeAll() }
        func status(id: String) -> OSStatus {
            if locked.contains(id) { return errSecInteractionNotAllowed }
            return items[id] == nil ? errSecItemNotFound : errSecSuccess
        }
        func presence(id: String) -> SecureItemPresence {
            switch status(id: id) {
            case errSecSuccess: return .present
            case errSecItemNotFound: return .absent
            default: return .unknown
            }
        }
    }

    enum TmuxWorkspacePolicy {
        static func defaultSessionName(for serverID: UUID) -> String {
            TmuxWorkspacePolicyLogic.defaultSessionName(for: serverID)
        }
    }

    /// Stand-in for validatePrivateKeyData: nil when the key opens, else its error message.
    func keyError(_ data: Data, _ passphrase: String?) -> String? {
        let text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("PLAIN") { return nil }
        if text.hasPrefix("ENC:") {
            if passphrase == nil { return "This private key is encrypted. Enter its passphrase and try again." }
            // The key's KDF reads the passphrase's UTF-8 bytes, not a canonical form.
            return passphrase.map { Data($0.utf8) } == Data(text.dropFirst(4).utf8) ? nil : "Incorrect passphrase."
        }
        return "Unsupported private key format."
    }
    func keyOpens(_ data: Data, _ passphrase: String?) -> Bool { keyError(data, passphrase) == nil }

    let demoID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    """

    /// What this commit's ServerDetailView does.
    static let actions = """
    // BEGIN ACTIONS
    @MainActor
    final class Env {
        let secrets = MemorySecureStore()
        let vault: CredentialStore<MemorySecureStore>
        let coordinator: ServerSetupCoordinator
        let store: ServerPersistenceStore

        init(context: ModelContext) {
            vault = CredentialStore(secureStore: secrets)
            let secrets = self.secrets
            coordinator = ServerSetupCoordinator(credentials: vault, secretStatus: { secrets.status(id: $0) })
            store = ServerPersistenceStore(credentialVault: vault, secretLookup: { secrets.status(id: $0) })
            store.setModelContext(context)
        }

        /// ServerDetailView.init
        func open(_ id: UUID) -> Screen {
            let server = store.server(for: id)!
            return Screen(form: ServerDetailFormState(loading: server, saved: coordinator.savedCredentialState(for: server)))
        }

        /// ServerDetailView.persist() on disappear; true when something was saved.
        @discardableResult
        func leave(_ screen: Screen, isDemoMode: Bool = false) -> Bool {
            guard let edit = ServerDetailLeavePolicy.settingsEdit(
                for: screen.form,
                savedServers: store.servers,
                isDemoMode: isDemoMode,
                demoServerID: demoID,
                keyOpens: keyOpens,
                readKeyFile: { path in try? Data(contentsOf: URL(fileURLWithPath: path)) }
            ), let result = coordinator.saveSettingsEdit(edit) else { return false }
            // The row is saved before any old item goes; a failed row save keeps the draft.
            guard coordinator.finishSettingsSave(result, rowSaved: store.update(result.server)) else { return false }
            screen.form.workingServer = result.server
            screen.form.hasSavedPassword = result.hasSavedPassword
            screen.form.hasSavedSudoPassword = result.hasSavedSudoPassword
            screen.form.shouldClearSavedSudoPassword = result.shouldClearSavedSudoPassword
            screen.form.storedAuth = ServerDetailStoredAuth(server: result.server, saved: coordinator.savedCredentialState(for: result.server))
            if result.committedAuth {
                screen.form.keyPicked = false
                screen.form.passphraseEdited = false
            }
            return true
        }

        /// AppViewModel.detectAndUpdateDistro after its SSH await: the distro only, onto the row as saved now.
        func detected(_ distro: DistroFamily, captured config: HostConfig) {
            guard var current = store.servers.first(where: { $0.id == config.id }), current.distro != distro else { return }
            current.distro = distro
            store.update(current)
        }

        /// AppViewModel.updateServer's reconnect check.
        func requiresReconnect(_ previous: HostConfig, _ next: HostConfig) -> Bool {
            ServerReconnectPolicy.requiresReconnect(from: previous, to: next)
        }

        /// AppViewModel.enableDemoMode / disableDemoMode store calls.
        func startDemo(_ fixture: HostConfig) -> Bool { store.addFixture(fixture) }
        func exitDemo(_ fixture: HostConfig) { store.removeUntouchedFixture(fixture, metricsStore: MetricsStore.shared) }
    }

    /// ServerDetailView's handlers.
    @MainActor
    final class Screen {
        var form: ServerDetailFormState
        init(form: ServerDetailFormState) { self.form = form }

        /// .onChange(of: authChoice): runs only when the choice changes.
        func choose(_ choice: ServerDraft.AuthChoice) {
            guard choice != form.authChoice else { return }
            form.authChoice = choice
            if choice == .password { form.password = "" }
            if choice == .sshKey {
                form.keyData = nil
                form.keyPicked = false
                form.sshKeyPassphrase = ""
                form.passphraseEdited = false
            }
        }

        /// .fileImporter: validated with the passphrase in the field; an encrypted key is kept
        /// with a prompt for its passphrase; any other failure imports nothing.
        func importKey(_ data: Data) {
            let passphrase = form.sshKeyPassphrase.isEmpty ? nil : form.sshKeyPassphrase
            guard let error = keyError(data, passphrase) else {
                form.keyData = data
                form.keyPicked = true
                return
            }
            if error.localizedCaseInsensitiveContains("encrypted") {
                form.keyData = data
                form.keyPicked = true
            }
        }

        /// passphraseFieldBinding
        func typePassphrase(_ text: String) {
            if !ServerDetailAuthPolicy.sameBytes(text, form.sshKeyPassphrase) { form.passphraseEdited = true }
            form.sshKeyPassphrase = text
        }

        /// The "Clear saved password" row of the sudo card.
        func clearSavedSudo() {
            form.shouldClearSavedSudoPassword = true
            form.savedSudoPassword = ""
            form.hasSavedSudoPassword = false
        }

        func typeSudo(_ text: String) { form.savedSudoPassword = text }

        func typePassword(_ text: String) { form.password = text }
        func setHost(_ host: String, user: String) {
            form.workingServer.hostname = host
            form.workingServer.username = user
        }
    }
    // END ACTIONS
    """

    static let scenarios = """

    @MainActor
    func makeServer(_ id: UUID, auth: AuthMethod, host: String = "box.example") -> HostConfig {
        HostConfig(
            id: id, displayName: "box", hostname: host, port: 22, username: "root",
            authMethod: auth, pollIntervalSeconds: 5, alertLookbackMinutes: 60
        )
    }

    func tempKeyFile(_ contents: String) -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nodex-key-\\(UUID().uuidString)")
        try? Data(contents.utf8).write(to: url)
        return url.path
    }

    func authName(_ method: AuthMethod?) -> String {
        switch method {
        case .password?: return "password"
        case .keyData?: return "key"
        case .keyFile?: return "keyFile"
        case AuthMethod.none?: return "none"
        case nil: return "missing"
        }
    }

    Task { @MainActor in
        do {
            let schema = Schema([
                ServerConfigRecord.self, MetricRecordData.self, KnownHostKeyRecord.self, KnownHostTrustEventRecord.self,
            ])
            let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
            let context = container.mainContext
            KnownHostsStore.shared.configure(context: context)
            MetricsStore.shared.setModelContext(context)

            @MainActor func passwordServer(_ env: Env) throws -> UUID {
                let id = UUID()
                let auth = try env.coordinator.saveAuthCredential(
                    serverID: id, authChoice: .password, password: "hunter2", keyData: nil, passphrase: nil
                )
                env.store.add(makeServer(id, auth: auth))
                return id
            }
            @MainActor func keyFileServer(_ env: Env, path: String, passphrase: String) throws -> UUID {
                let id = UUID()
                env.store.add(makeServer(id, auth: .keyFile(path)))
                try env.vault.saveString(passphrase, id: KeychainID.authPassphrase(for: id))
                return id
            }
            /// The row's auth method and the items it points at (a key-file row's passphrase is
            /// the companion of the stable auth ID).
            @MainActor func state(_ env: Env, _ id: UUID) -> String {
                let method = env.store.server(for: id)?.authMethod
                let liveID = method?.keychainSecretID ?? KeychainID.auth(for: id)
                let item = env.secrets.items[liveID].map { String(decoding: $0, as: UTF8.self) } ?? "nil"
                let passphrase = env.vault.readString(id: KeychainID.passphraseCompanion(for: liveID)) ?? "nil"
                return "auth=\\(authName(method)),item=\\(item),passphrase=\\(passphrase)"
            }
            @MainActor func sudoState(_ env: Env, _ id: UUID) -> String {
                let ref = env.store.server(for: id)?.sudoKeychainID
                let item = env.vault.readString(id: KeychainID.sudo(for: id)) ?? "nil"
                return "sudo=\\(item),ref=\\(ref != nil)"
            }

            // #14: delete a key server from the detail screen, then leave it.
            do {
                let env = Env(context: context)
                let id = UUID()
                let auth = try env.coordinator.saveAuthCredential(
                    serverID: id, authChoice: .sshKey, password: "", keyData: Data("PLAIN KEY".utf8), passphrase: "pass"
                )
                env.store.add(makeServer(id, auth: auth))
                let screen = env.open(id)
                env.store.delete(id, metricsStore: MetricsStore.shared)
                let saved = env.leave(screen)
                let leftover = env.secrets.items.keys.sorted().joined(separator: "|")
                print("deleted:leftover=[\\(leftover)],resurrected=\\(env.store.server(for: id) != nil),saved=\\(saved)")
            }

            // #14: password server, choose Key, pick nothing, leave.
            do {
                let env = Env(context: context)
                let id = try passwordServer(env)
                let screen = env.open(id)
                screen.choose(.sshKey)
                env.leave(screen)
                print("halfKey:\\(state(env, id))")
            }

            // Round 1, finding 1: demo mode, type a real host and password into the demo server, leave, Exit.
            do {
                let env = Env(context: context)
                let demo = makeServer(demoID, auth: .none, host: "demo.nodex.app")
                _ = env.startDemo(demo)
                let screen = env.open(demoID)
                screen.setHost("real.example", user: "admin")
                screen.choose(.password)
                screen.typePassword("real-secret")
                let saved = env.leave(screen, isDemoMode: true)
                let host = env.store.server(for: demoID)?.hostname ?? "nil"
                let secrets = env.secrets.items.count
                env.exitDemo(demo)
                print("demo:saved=\\(saved),host=\\(host),secrets=\\(secrets),serversAfterExit=\\(env.store.servers.count)")
            }

            // Round 1, finding 2: password server, Key, import an encrypted key, leave without its passphrase;
            // come back, type the right passphrase, leave.
            do {
                let env = Env(context: context)
                let id = try passwordServer(env)
                let screen = env.open(id)
                screen.choose(.sshKey)
                screen.importKey(Data("ENC:pp".utf8))
                env.leave(screen)
                print("lockedKey:\\(state(env, id))")
                screen.typePassphrase("pp")
                env.leave(screen)
                print("unlockedKey:\\(state(env, id))")
            }

            // Round 1, finding 3: imported key-file server. Untouched visits keep the passphrase;
            // a valid edit saves; a wrong or cleared one keeps the stored passphrase.
            do {
                let env = Env(context: context)
                let path = tempKeyFile("ENC:file-pass")
                let id = try keyFileServer(env, path: path, passphrase: "old-pass")
                let screen = env.open(id)
                screen.typePassphrase("file-pass")
                env.leave(screen)
                env.leave(env.open(id))
                env.leave(env.open(id))
                let kept = env.vault.readString(id: KeychainID.authPassphrase(for: id)) ?? "nil"
                let wrong = env.open(id)
                wrong.typePassphrase("nope")
                env.leave(wrong)
                let afterWrong = env.vault.readString(id: KeychainID.authPassphrase(for: id)) ?? "nil"
                let cleared = env.open(id)
                cleared.typePassphrase("")
                env.leave(cleared)
                let afterClear = env.vault.readString(id: KeychainID.authPassphrase(for: id)) ?? "nil"
                let isKeyFile = env.store.server(for: id)?.authMethod == .keyFile(path)
                print("keyFile:kept=\\(kept),afterWrong=\\(afterWrong),afterClear=\\(afterClear),auth=\\(isKeyFile)")

                // Unencrypted key file: clearing the passphrase is valid and saves.
                let plainPath = tempKeyFile("PLAIN KEY")
                let plainID = try keyFileServer(env, path: plainPath, passphrase: "stale")
                let plain = env.open(plainID)
                plain.typePassphrase("")
                env.leave(plain)
                print("keyFilePlain:afterClear=\\(env.vault.readString(id: KeychainID.authPassphrase(for: plainID)) ?? "nil")")

                // Key file the app cannot read: no passphrase edit can be checked, so none saves.
                let missingID = try keyFileServer(env, path: "/nonexistent/id_ed25519", passphrase: "old-pass")
                let missing = env.open(missingID)
                missing.typePassphrase("new-pass")
                env.leave(missing)
                print("keyFileMissing:kept=\\(env.vault.readString(id: KeychainID.authPassphrase(for: missingID)) ?? "nil")")
            }

            // Round 2, finding 1, case a: key-file server; Password, back to Key, import an encrypted
            // replacement, type a wrong passphrase, leave.
            do {
                let env = Env(context: context)
                let id = try keyFileServer(env, path: tempKeyFile("ENC:file-pass"), passphrase: "file-pass")
                let screen = env.open(id)
                screen.choose(.password)
                screen.choose(.sshKey)
                screen.importKey(Data("ENC:new-pass".utf8))
                screen.typePassphrase("wrong")
                env.leave(screen)
                print("r2f1a:\\(state(env, id))")
            }

            // Round 2, finding 1, case b: Password, back to Key, leave without importing.
            do {
                let env = Env(context: context)
                let id = try keyFileServer(env, path: tempKeyFile("ENC:file-pass"), passphrase: "file-pass")
                let screen = env.open(id)
                screen.choose(.password)
                screen.choose(.sshKey)
                env.leave(screen)
                print("r2f1b:\\(state(env, id))")
            }

            // Round 2, findings 2 and 5: password server; Key; right passphrase; import (opens at import);
            // then clear or change the passphrase before leaving. Leave must re-check the key.
            do {
                let env = Env(context: context)
                let id = try passwordServer(env)
                let screen = env.open(id)
                screen.choose(.sshKey)
                screen.typePassphrase("pp")
                screen.importKey(Data("ENC:pp".utf8))
                screen.typePassphrase("")
                env.leave(screen)
                print("r2f2cleared:\\(state(env, id))")

                let changedID = try passwordServer(env)
                let changed = env.open(changedID)
                changed.choose(.sshKey)
                changed.typePassphrase("pp")
                changed.importKey(Data("ENC:pp".utf8))
                changed.typePassphrase("other")
                env.leave(changed)
                print("r2f2changed:\\(state(env, changedID))")
            }

            // Intended changes still save.
            do {
                let env = Env(context: context)
                // Password to an unencrypted key.
                let toKey = try passwordServer(env)
                let a = env.open(toKey)
                a.choose(.sshKey)
                a.importKey(Data("PLAIN KEY".utf8))
                env.leave(a)
                print("passwordToKey:\\(state(env, toKey))")

                // Key to password.
                let keyID = UUID()
                let keyAuth = try env.coordinator.saveAuthCredential(
                    serverID: keyID, authChoice: .sshKey, password: "", keyData: Data("ENC:kp".utf8), passphrase: "kp"
                )
                env.store.add(makeServer(keyID, auth: keyAuth))
                let b = env.open(keyID)
                b.choose(.password)
                b.typePassword("new-password")
                let bSaved = env.leave(b)
                print("keyToPassword:\\(state(env, keyID)),hasSaved=\\(b.form.hasSavedPassword && bSaved)")

                // A stored key with a wrong saved passphrase: a valid new passphrase saves, a wrong one does not.
                let fixID = UUID()
                let fixAuth = try env.coordinator.saveAuthCredential(
                    serverID: fixID, authChoice: .sshKey, password: "", keyData: Data("ENC:right".utf8), passphrase: "stale"
                )
                env.store.add(makeServer(fixID, auth: fixAuth))
                let c = env.open(fixID)
                c.typePassphrase("still-wrong")
                env.leave(c)
                let afterWrong = env.vault.readString(id: KeychainID.authPassphrase(for: fixID)) ?? "nil"
                c.typePassphrase("right")
                env.leave(c)
                print("keyPassphrase:afterWrong=\\(afterWrong),\\(state(env, fixID))")

                // Library or import replaces a key: both written together.
                let replaceID = UUID()
                let replaceAuth = try env.coordinator.saveAuthCredential(
                    serverID: replaceID, authChoice: .sshKey, password: "", keyData: Data("ENC:kp".utf8), passphrase: "kp"
                )
                env.store.add(makeServer(replaceID, auth: replaceAuth))
                let d = env.open(replaceID)
                d.typePassphrase("np")
                d.importKey(Data("ENC:np".utf8))
                env.leave(d)
                print("keyReplace:\\(state(env, replaceID))")

                // Later clears the credential.
                let laterID = try passwordServer(env)
                let e = env.open(laterID)
                e.choose(.none)
                env.leave(e)
                print("later:\\(state(env, laterID))")
            }

            // Atomic commit: the key's passphrase cannot be written, so the password stays.
            do {
                let env = Env(context: context)
                let id = try passwordServer(env)
                // Whichever companion item the commit writes.
                env.secrets.failSaves = [
                    KeychainID.authPassphrase(for: id),
                    KeychainID.passphraseCompanion(for: ServerSetupCoordinator.alternateAuthID(for: id)),
                ]
                let screen = env.open(id)
                screen.choose(.sshKey)
                screen.typePassphrase("pp")
                screen.importKey(Data("ENC:pp".utf8))
                env.leave(screen)
                print("atomic:\\(state(env, id))")
            }

            // Round 3, finding 1: the key write succeeds, its passphrase write and every later
            // write (the old rollback) fail. The password must stay exactly as stored.
            do {
                let env = Env(context: context)
                let id = try passwordServer(env)
                let screen = env.open(id)
                screen.choose(.sshKey)
                screen.typePassphrase("pp")
                screen.importKey(Data("ENC:pp".utf8))
                env.secrets.saveBudget = 1
                env.leave(screen)
                env.secrets.saveBudget = nil
                let keys = { env.secrets.items.keys.filter { $0.contains(id.uuidString) }.count }
                print("r3f1rollback:\\(state(env, id)),keys=\\(keys())")
                // The same change saves once writes work.
                env.leave(screen)
                print("r3f1retry:\\(state(env, id)),keys=\\(keys())")
                // Relaunch: both auth slots are canonical, so loading leaves the row where it is.
                let relaunched = ServerPersistenceStore(credentialVault: env.vault, secretLookup: { env.secrets.status(id: $0) })
                relaunched.setModelContext(context)
                relaunched.load()
                let reloaded = relaunched.server(for: id)?.authMethod
                let liveID = reloaded?.keychainSecretID ?? ""
                print("r3f1relaunch:auth=\\(authName(reloaded)),alternate=\\(liveID == ServerSetupCoordinator.alternateAuthID(for: id)),item=\\(env.vault.readString(id: liveID) ?? "nil"),passphrase=\\(env.vault.readString(id: KeychainID.passphraseCompanion(for: liveID)) ?? "nil"),keys=\\(keys())")
            }

            // Round 3, finding 1: replacing a stored encrypted key, same partial failure.
            do {
                let env = Env(context: context)
                let id = UUID()
                let auth = try env.coordinator.saveAuthCredential(
                    serverID: id, authChoice: .sshKey, password: "", keyData: Data("ENC:kp".utf8), passphrase: "kp"
                )
                env.store.add(makeServer(id, auth: auth))
                let screen = env.open(id)
                screen.typePassphrase("np")
                screen.importKey(Data("ENC:np".utf8))
                env.secrets.saveBudget = 1
                env.leave(screen)
                print("r3f1keyReplace:\\(state(env, id))")
            }

            // Round 3, finding 1: the stored password cannot be read (locked device); nothing is written.
            do {
                let env = Env(context: context)
                let id = try passwordServer(env)
                let screen = env.open(id)
                screen.choose(.sshKey)
                screen.typePassphrase("pp")
                screen.importKey(Data("ENC:pp".utf8))
                env.secrets.locked = [KeychainID.auth(for: id)]
                env.secrets.saveBudget = 1
                let before = env.secrets.saves
                env.leave(screen)
                print("r3f1snapshot:\\(state(env, id)),writes=\\(env.secrets.saves - before)")
            }

            // Round 3, finding 2: Clear saved password, type a replacement whose write fails, leave.
            do {
                let env = Env(context: context)
                let id = try passwordServer(env)
                var server = env.store.server(for: id)!
                server.sudoKeychainID = try env.coordinator.saveSudoPassword("old-sudo", serverID: id)
                env.store.update(server)
                let screen = env.open(id)
                screen.clearSavedSudo()
                screen.typeSudo("new-sudo")
                env.secrets.failSaves = [KeychainID.sudo(for: id)]
                env.leave(screen)
                print("r3f2failed:\\(sudoState(env, id))")
                env.secrets.failSaves = []
                env.leave(screen)
                print("r3f2retry:\\(sudoState(env, id))")
                let cleared = env.open(id)
                cleared.clearSavedSudo()
                env.leave(cleared)
                print("r3f2clear:\\(sudoState(env, id))")
            }

            // Round 3, finding 3: the stored passphrase is canonically equal to the right one but
            // has different bytes; pasting the right bytes must save them.
            do {
                let env = Env(context: context)
                let id = UUID()
                let decomposed = "e\\u{301}"
                let precomposed = "\\u{e9}"
                let auth = try env.coordinator.saveAuthCredential(
                    serverID: id, authChoice: .sshKey, password: "", keyData: Data("ENC:\\(decomposed)".utf8),
                    passphrase: precomposed
                )
                env.store.add(makeServer(id, auth: auth))
                let screen = env.open(id)
                screen.typePassphrase(decomposed)
                env.leave(screen)
                let liveID = env.store.server(for: id)?.authMethod.keychainSecretID ?? ""
                let stored = env.secrets.items[KeychainID.passphraseCompanion(for: liveID)]
                let name = stored == Data(decomposed.utf8) ? "decomposed" : stored == Data(precomposed.utf8) ? "precomposed" : "other"
                print("r3f3:passphrase=\\(name),auth=\\(authName(env.store.server(for: id)?.authMethod))")
            }
            exit(0)
        } catch {
            print(error)
            exit(1)
        }
    }
    dispatchMain()
    """

    /// Round 4: the row is saved before any Keychain item it stops referencing goes. A file-backed
    /// SwiftData store refuses saves through a read-only context on the same file; a fresh store on a
    /// fresh context models the next launch.
    static let orderScenarios = """

    @MainActor
    func makeServer(_ id: UUID, auth: AuthMethod) -> HostConfig {
        HostConfig(
            id: id, displayName: "box", hostname: "box.example", port: 22, username: "root",
            authMethod: auth, pollIntervalSeconds: 5, alertLookbackMinutes: 60
        )
    }

    Task { @MainActor in
        do {
            let schema = Schema([
                ServerConfigRecord.self, MetricRecordData.self, KnownHostKeyRecord.self, KnownHostTrustEventRecord.self,
            ])
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("nodex-order-\\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temp) }
            func open(_ name: String, allowsSave: Bool = true) throws -> ModelContainer {
                try ModelContainer(for: schema, configurations: [ModelConfiguration(
                    name, schema: schema, url: temp.appendingPathComponent(name + ".store"),
                    allowsSave: allowsSave, cloudKitDatabase: .none
                )])
            }
            @MainActor func relaunch(_ container: ModelContainer, _ env: Env) -> ServerPersistenceStore {
                let store = ServerPersistenceStore(credentialVault: env.vault, secretLookup: { env.secrets.status(id: $0) })
                store.setModelContext(ModelContext(container))
                store.load()
                return store
            }
            @MainActor func seed(_ env: Env) throws -> UUID {
                let id = UUID()
                let auth = try env.coordinator.saveAuthCredential(
                    serverID: id, authChoice: .password, password: "old-password", keyData: nil, passphrase: nil
                )
                env.store.add(makeServer(id, auth: auth))
                return id
            }
            @MainActor func legacyKeyServer(_ env: Env) throws -> UUID {
                let id = UUID()
                try env.vault.saveData(Data("ENC:pp".utf8), id: "legacy-key")
                try env.vault.saveString("pp", id: KeychainID.passphraseCompanion(for: "legacy-key"))
                env.store.add(makeServer(id, auth: .keyData(keychainID: "legacy-key")))
                return id
            }
            /// Choose Key, type its passphrase, import the encrypted key.
            @MainActor func keyDraft(_ env: Env, _ id: UUID) -> Screen {
                let screen = env.open(id)
                screen.choose(.sshKey)
                screen.typePassphrase("pp")
                screen.importKey(Data("ENC:pp".utf8))
                return screen
            }
            @MainActor func alt(_ id: UUID) -> String { ServerSetupCoordinator.alternateAuthID(for: id) }
            @MainActor func slot(_ store: ServerPersistenceStore, _ id: UUID) -> String {
                guard let liveID = store.server(for: id)?.authMethod.keychainSecretID else { return "missing" }
                if liveID == KeychainID.auth(for: id) { return "stable" }
                return liveID == alt(id) ? "alternate" : liveID
            }
            /// The row's slot and kind, and whether its credential exists (and a key opens).
            @MainActor func describe(_ store: ServerPersistenceStore, _ env: Env, _ id: UUID) -> String {
                let method = store.server(for: id)?.authMethod
                var kind = "other"
                var usable = false
                if case .password(let liveID)? = method {
                    kind = "password"
                    usable = env.vault.readData(id: liveID) != nil
                } else if case .keyData(let liveID)? = method {
                    kind = "key"
                    usable = env.vault.readData(id: liveID).map {
                        keyOpens($0, env.vault.readString(id: KeychainID.passphraseCompanion(for: liveID)))
                    } ?? false
                }
                return "slot=\\(slot(store, id)),auth=\\(kind),usable=\\(usable)"
            }

            // Finding 1, edit: the row save fails after the new key was written. The password and the
            // row's reference to it stay, the new items go, and the same leave saves once saves work.
            do {
                let writable = try open("edit")
                let readOnly = try open("edit", allowsSave: false)
                let env = Env(context: writable.mainContext)
                let id = try seed(env)
                let screen = keyDraft(env, id)
                env.store.setModelContext(readOnly.mainContext)
                let saved = env.leave(screen)
                print("r4f1edit:saved=\\(saved),memory=\\(slot(env.store, id)),durable=\\(describe(relaunch(writable, env), env, id)),staged=\\(env.vault.hasSecret(id: alt(id)))")
                env.store.setModelContext(writable.mainContext)
                env.leave(screen)
                print("r4f1editRetry:\\(describe(relaunch(writable, env), env, id)),oldPassword=\\(env.vault.hasSecret(id: KeychainID.auth(for: id)))")
            }

            // Finding 1, relaunch: loading cannot save. Both auth slots are canonical, so loading moves
            // nothing and the saved row keeps a usable credential.
            do {
                let writable = try open("relaunch")
                let readOnly = try open("relaunch", allowsSave: false)
                let env = Env(context: writable.mainContext)
                let id = try seed(env)
                env.leave(keyDraft(env, id))
                let refused = ServerPersistenceStore(credentialVault: env.vault, secretLookup: { env.secrets.status(id: $0) })
                refused.setModelContext(readOnly.mainContext)
                refused.load()
                print("r4f1relaunch:loaded=\\(slot(refused, id)),durable=\\(describe(relaunch(writable, env), env, id))")
            }

            // Finding 2: distro detection that started before a password change from Settings ends after it.
            do {
                let container = try open("distro")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                let captured = env.store.server(for: id)!
                let screen = env.open(id)
                screen.typePassword("new-password")
                env.leave(screen)
                env.detected(.fedora, captured: captured)
                let durable = relaunch(container, env)
                let password = durable.server(for: id)?.authMethod.keychainSecretID.flatMap { env.vault.readString(id: $0) } ?? "nil"
                print("r4f2distro:\\(describe(durable, env, id)),password=\\(password),fedora=\\(durable.server(for: id)?.distro == .fedora)")
            }

            // Finding 3: the alternate slot's passphrase cannot be read while loading (locked device).
            do {
                let container = try open("companion")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                env.leave(keyDraft(env, id))
                env.secrets.locked = [KeychainID.passphraseCompanion(for: alt(id))]
                let locked = relaunch(container, env)
                env.secrets.locked = []
                print("r4f3alternate:loaded=\\(slot(locked, id)),next=\\(describe(relaunch(container, env), env, id))")
            }

            // Finding 3, an older ID loading still migrates: an unreadable passphrase aborts the move.
            do {
                let container = try open("legacy")
                let env = Env(context: container.mainContext)
                let id = try legacyKeyServer(env)
                env.secrets.locked = [KeychainID.passphraseCompanion(for: "legacy-key")]
                let locked = relaunch(container, env)
                env.secrets.locked = []
                print("r4f3legacy:loaded=\\(slot(locked, id)),stableCopy=\\(env.vault.hasSecret(id: KeychainID.auth(for: id))),next=\\(describe(relaunch(container, env), env, id))")
            }

            // Medium 4: re-entering the same password only moves its slot, which is not a connection
            // change; a real auth-kind change still is.
            do {
                let container = try open("reconnect")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                let before = env.store.server(for: id)!
                let same = env.open(id)
                same.typePassword("old-password")
                env.leave(same)
                let moved = env.store.server(for: id)!
                env.leave(keyDraft(env, id))
                let key = env.store.server(for: id)!
                print("r4m4reconnect:slotMoved=\\(moved.authMethod != before.authMethod),samePassword=\\(env.requiresReconnect(before, moved)),passwordToKey=\\(env.requiresReconnect(moved, key))")
            }

            // Medium 5: deleting the server removes both auth slots whatever the row references.
            do {
                let container = try open("delete")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                env.leave(keyDraft(env, id))
                // A failed cleanup's leftover in the slot the row does not reference.
                try env.vault.saveString("stray", id: KeychainID.auth(for: id))
                try env.vault.saveString("stray", id: KeychainID.authPassphrase(for: id))
                env.store.delete(id, metricsStore: MetricsStore.shared)
                print("r4m5delete:rowGone=\\(env.store.server(for: id) == nil),leftovers=\\(env.secrets.items.keys.filter { $0.contains(id.uuidString) }.count)")
            }

            // Medium 5: a failed passphrase copy while loading leaves no staged key behind.
            do {
                let container = try open("copyFailure")
                let env = Env(context: container.mainContext)
                let id = try legacyKeyServer(env)
                env.secrets.failSaves = [KeychainID.authPassphrase(for: id)]
                let loaded = relaunch(container, env)
                print("r4m5copyFailure:loaded=\\(describe(loaded, env, id)),stableCopy=\\(env.vault.hasSecret(id: KeychainID.auth(for: id)))")
            }
            exit(0)
        } catch {
            print(error)
            exit(1)
        }
    }
    dispatchMain()
    """

    static let orderExpected = [
        "r4f1edit:saved=false,memory=stable,durable=slot=stable,auth=password,usable=true,staged=false",
        "r4f1editRetry:slot=alternate,auth=key,usable=true,oldPassword=false",
        "r4f1relaunch:loaded=alternate,durable=slot=alternate,auth=key,usable=true",
        "r4f2distro:slot=alternate,auth=password,usable=true,password=new-password,fedora=true",
        "r4f3alternate:loaded=alternate,next=slot=alternate,auth=key,usable=true",
        "r4f3legacy:loaded=legacy-key,stableCopy=false,next=slot=stable,auth=key,usable=true",
        "r4m4reconnect:slotMoved=true,samePassword=false,passwordToKey=true",
        "r4m5delete:rowGone=true,leftovers=0",
        "r4m5copyFailure:loaded=slot=legacy-key,auth=key,usable=true,stableCopy=false",
    ]

    static let sourceFiles = [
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
    ]

    static let expected = [
        // #14
        "deleted:leftover=[],resurrected=false,saved=false",
        "halfKey:auth=password,item=hunter2,passphrase=nil",
        // Round 1
        "demo:saved=false,host=demo.nodex.app,secrets=0,serversAfterExit=0",
        "lockedKey:auth=password,item=hunter2,passphrase=nil",
        "unlockedKey:auth=key,item=ENC:pp,passphrase=pp",
        "keyFile:kept=file-pass,afterWrong=file-pass,afterClear=file-pass,auth=true",
        "keyFilePlain:afterClear=nil",
        "keyFileMissing:kept=old-pass",
        // Round 2
        "r2f1a:auth=keyFile,item=nil,passphrase=file-pass",
        "r2f1b:auth=keyFile,item=nil,passphrase=file-pass",
        "r2f2cleared:auth=password,item=hunter2,passphrase=nil",
        "r2f2changed:auth=password,item=hunter2,passphrase=nil",
        // Intended changes
        "passwordToKey:auth=key,item=PLAIN KEY,passphrase=nil",
        "keyToPassword:auth=password,item=new-password,passphrase=nil,hasSaved=true",
        "keyPassphrase:afterWrong=stale,auth=key,item=ENC:right,passphrase=right",
        "keyReplace:auth=key,item=ENC:np,passphrase=np",
        "later:auth=none,item=nil,passphrase=nil",
        "atomic:auth=password,item=hunter2,passphrase=nil",
        // Round 3
        "r3f1rollback:auth=password,item=hunter2,passphrase=nil,keys=1",
        "r3f1retry:auth=key,item=ENC:pp,passphrase=pp,keys=2",
        "r3f1relaunch:auth=key,alternate=true,item=ENC:pp,passphrase=pp,keys=2",
        "r3f1keyReplace:auth=key,item=ENC:kp,passphrase=kp",
        "r3f1snapshot:auth=password,item=hunter2,passphrase=nil,writes=0",
        "r3f2failed:sudo=old-sudo,ref=true",
        "r3f2retry:sudo=new-sudo,ref=true",
        "r3f2clear:sudo=nil,ref=false",
        "r3f3:passphrase=decomposed,auth=key",
    ]

    static func run(
        actions: String = ServerDetailPersistenceTests.actions,
        scenarios: String = ServerDetailPersistenceTests.scenarios
    ) throws -> [String] {
        let output = try SourceHarness.run(
            sourceFiles: sourceFiles,
            program: prelude + actions + scenarios,
            linkNodexCore: true
        )
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    @Test(.timeLimit(.minutes(5)))
    func detailScreenLeaveCommitsWholeValidatedCredentialsOrKeepsTheStoredOne() throws {
        let lines = try Self.run()
        for line in Self.expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func rowSavesBeforeOldItemsGoAndBackgroundWritesKeepTheSavedCredential() throws {
        let lines = try Self.run(scenarios: Self.orderScenarios)
        for line in Self.orderExpected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    /// Round 4: the app code the Env actions mirror (distro detection, the reconnect check, persist()).
    @Test
    func backgroundWritesAndReconnectUseTheSavedRowAndIgnoreKeychainSlots() throws {
        let polling = try String(contentsOf: SourceHarness.repoFile("Nodex/App/AppViewModel+Polling.swift"), encoding: .utf8)
        for name in ["func refreshCapabilities()", "func detectAndUpdateDistro()"] {
            let body = Self.section(polling, from: name, to: "\n    }\n")
            #expect(body.contains("servers.first(where: { $0.id == config.id })"), "\(name)")
            #expect(!body.contains("var updated = config"), "\(name)")
        }
        let helpers = try String(contentsOf: SourceHarness.repoFile("Nodex/App/AppViewModel+Helpers.swift"), encoding: .utf8)
        let update = Self.section(helpers, from: "func updateServer(_ server: HostConfig)", to: "func deleteServer")
        #expect(update.contains("ServerReconnectPolicy.requiresReconnect(from: previous, to: server)"))
        #expect(!update.contains("previous.authMethod != server.authMethod"))
        let persistBody = Self.section(try Self.viewSource(), from: "private func persist()", to: "private func handlePowerActionTap")
        #expect(persistBody.contains("setup.finishSettingsSave(result, rowSaved: settings.updateServer(result.server))"))
    }

    /// The text between two markers, or "" when either is missing (so every check still runs).
    private static func section(_ text: String, from start: String, to end: String) -> String {
        guard let startRange = text.range(of: start),
            let endRange = text.range(of: end, range: startRange.upperBound..<text.endIndex)
        else { return "" }
        return String(text[startRange.upperBound..<endRange.lowerBound])
    }

    private static func viewSource() throws -> String {
        try String(contentsOf: SourceHarness.repoFile("Nodex/UI/Screens/Settings/ServerDetailView.swift"), encoding: .utf8)
    }

    /// Finding 5: the view gathers inputs and applies the result of the tested functions, with the
    /// store's list as the saved servers and the real key check passed to the leave decision
    /// (not a flag set at import).
    @Test
    func detailViewLeavesThroughTheTestedDecisionWithTheRealKeyCheck() throws {
        let text = try Self.viewSource()
        let initBody = Self.section(text, from: "init(server: HostConfig, settings: SettingsState)", to: "private func sectionHeader")
        #expect(initBody.contains("ServerDetailFormState(loading: server"))
        #expect(initBody.contains("_storedAuth = State(initialValue: form.storedAuth)"))

        let persistBody = Self.section(text, from: "private func persist()", to: "private func handlePowerActionTap")
        #expect(persistBody.contains("ServerDetailLeavePolicy.settingsEdit("))
        #expect(persistBody.contains("savedServers: settings.servers"))
        #expect(persistBody.contains("isDemoMode: settings.isDemoMode"))
        #expect(persistBody.contains("keyPicked: keyPicked"))
        #expect(persistBody.contains("passphraseEdited: passphraseEdited"))
        #expect(persistBody.contains("storedAuth: storedAuth"))
        #expect(persistBody.contains("keyOpens: { data, passphrase in (try? validatePrivateKeyData(data, passphrase: passphrase)) != nil }"))
        #expect(persistBody.contains("readKeyFile: { path in try? Data(contentsOf: URL(fileURLWithPath: path)) }"))
        #expect(persistBody.contains("setup.saveSettingsEdit(edit)"))
        #expect(persistBody.contains("storedAuth = ServerDetailStoredAuth(server: result.server"))
        #expect(!persistBody.contains("?? workingServer"))
        #expect(!persistBody.contains("ServerSettingsEdit("))
        #expect(!text.contains("keyAwaitingPassphrase"))
    }

    /// Findings 1 and 2: the handlers the Screen actions mirror set the inputs the decision reads.
    @Test
    func detailViewHandlersSetTheDecisionInputs() throws {
        let text = try Self.viewSource()
        let onChange = Self.section(text, from: ".onChange(of: authChoice)", to: ".fileImporter(")
        #expect(onChange.contains("keyPicked = false"))
        #expect(onChange.contains("passphraseEdited = false"))
        #expect(text.components(separatedBy: "keyPicked = true").count - 1 == 3)
        #expect(text.contains("text: passphraseFieldBinding"))
        #expect(!text.contains("text: $sshKeyPassphrase"))
        let binding = Self.section(text, from: "private var passphraseFieldBinding: Binding<String>", to: "private func normalizedSSHKeyPassphrase")
        #expect(binding.contains("passphraseEdited = true"))
        #expect(binding.contains("ServerDetailAuthPolicy.sameBytes(newValue, sshKeyPassphrase)"))
    }

    /// Finding 6 and round 1: every editing card and the favourite toggle are locked for the demo server.
    @Test
    func demoServerDetailIsLockedIncludingFavourite() throws {
        let text = try Self.viewSource()
        #expect(text.components(separatedBy: ".disabled(isDemoServer)").count - 1 >= 4)
        #expect(text.range(of: #"accessibilityLabel\("Favorite"\)\s*\.disabled\(isDemoServer\)"#, options: .regularExpression) != nil)
    }
}
