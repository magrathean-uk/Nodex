import Foundation
import Testing

@testable import NodexLogicChecks

/// The server detail screen saves with its Save button. These checks run the real load
/// (ServerDetailFormState), save decision (ServerDetailLeavePolicy and the one auth decision
/// in ServerDetailAuthPolicy), coordinator and store against an in-memory Keychain.
/// The "Screen" actions mirror ServerDetailView's handlers; the view's own handlers and
/// persist() are pinned to the same calls by detailViewUsesTheTestedLoadAndLeaveFunctions.
/// Key validation: the view uses SSHKeyCheck and validatePrivateKeyData (pinned below); the harness cannot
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

    enum KeyProblem { case encryptedKeyUnsupported, wrongPassphrase, invalidFormat }

    /// Stand-in for SSHKeyCheck: nil when the key opens, else what is wrong with it.
    func keyProblem(_ data: Data, _ passphrase: String?) -> KeyProblem? {
        let text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("PLAIN") { return nil }
        if text.hasPrefix("ENC:") {
            if passphrase == nil { return .encryptedKeyUnsupported }
            // The key's KDF reads the passphrase's UTF-8 bytes, not a canonical form.
            return passphrase.map { Data($0.utf8) } == Data(text.dropFirst(4).utf8) ? nil : .wrongPassphrase
        }
        return .invalidFormat
    }
    func keyOpens(_ data: Data, _ passphrase: String?) -> Bool { keyProblem(data, passphrase) == nil }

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
        /// The result of the last save.
        var last: ServerSettingsSaveResult?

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

        /// ServerDetailView.hasUnsavedChanges
        func hasUnsavedChanges(_ screen: Screen) -> Bool {
            ServerDetailLeavePolicy.hasUnsavedChanges(
                in: screen.form, savedServers: store.servers, isDemoMode: false, demoServerID: demoID)
        }

        /// ServerDetailView.persist(); true when something was saved.
        @discardableResult
        func leave(_ screen: Screen, isDemoMode: Bool = false) -> Bool {
            guard let edit = ServerDetailLeavePolicy.settingsEdit(
                for: screen.form,
                savedServers: store.servers,
                isDemoMode: isDemoMode,
                demoServerID: demoID,
                keyOpens: keyOpens,
                readKeyFile: { path in try? Data(contentsOf: URL(fileURLWithPath: path)) }
            ), let attempt = coordinator.saveSettingsEdit(edit),
                // The row is saved through the one credential commit before any old item goes or the sudo
                // item it reads is overwritten; a failed row save keeps the draft.
                let result = coordinator.finishSettingsSave(attempt, rowSaved: store.commitCredentials(attempt.server))
            else { return false }
            last = result
            screen.form.workingServer = result.server
            screen.form.openedServer = result.server
            screen.form.portText = result.portText
            screen.form.hasSavedPassword = result.hasSavedPassword
            screen.form.hasSavedSudoPassword = result.hasSavedSudoPassword
            screen.form.shouldClearSavedSudoPassword = result.shouldClearSavedSudoPassword
            screen.form.storedAuth = ServerDetailStoredAuth(server: result.server, saved: coordinator.savedCredentialState(for: result.server))
            if result.committedAuth {
                screen.form.password = ""
                screen.form.keyPicked = false
                screen.form.passphraseEdited = false
            }
            if !result.problems.contains(.sudoWriteFailed) { screen.form.savedSudoPassword = "" }
            return true
        }

        // The background and toggle writers' saves after their awaits: AppViewModel.updateServerFields with
        // the ID of the server taken before them and the same field changes (pinned by
        // onlyTheDetailScreenCommitSavesAWholeServer), through to ServerPersistenceStore.update(_:_:).

        /// AppViewModel.detectAndUpdateDistro.
        func detected(_ distro: DistroFamily, captured config: HostConfig) {
            store.update(config.id, [.distro(distro)])
        }

        /// AppViewModel.refreshCapabilities.
        func refreshedCapabilities(_ caps: ServerCapabilities, captured config: HostConfig) {
            store.update(config.id, [.capabilities(caps)])
        }

        /// AppViewModel.setTmuxWorkspaceEnabled(true) once tmux works on the server it took before its awaits.
        @discardableResult
        func enableTmux(captured server: HostConfig) -> Bool {
            let session = TmuxWorkspacePolicy.defaultSessionName(for: server.id)
            return store.update(server.id, [.capabilities(ServerCapabilities(kernel: "tmux")), .tmuxEnabled(true), .tmuxSessionName(session)])
        }

        /// AppViewModel.setTmuxWorkspaceEnabled(false).
        func disableTmux(_ id: UUID) { store.update(id, [.tmuxEnabled(false)]) }

        /// SettingsView.monitoringField's setter for the poll interval.
        func setPollInterval(_ id: UUID, _ seconds: Int) { store.update(id, [.pollIntervalSeconds(seconds)]) }

        /// AppViewModel.persistJournalUseRoot.
        func setJournalUseRoot(_ id: UUID, _ value: Bool) { store.update(id, [.journalUseRoot(value)]) }

        /// AppViewModel.commitServerCredentials: the detail screen's commit, the one save that may change
        /// the row's credential references.
        @discardableResult
        func commit(_ server: HostConfig) -> Bool { store.commitCredentials(server) }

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
                form.keyData = form.storedAuth.keyData
                form.keyPicked = false
                form.sshKeyPassphrase = form.storedAuth.keyPassphrase
                form.passphraseEdited = false
            }
        }

        /// ServerDetailView.importKey: checked with a passphrase typed here; an encrypted key is kept
        /// with a prompt for its passphrase; any other problem imports nothing.
        func importKey(_ data: Data) {
            let passphrase = form.sshKeyPassphrase.isEmpty || !form.passphraseEdited ? nil : form.sshKeyPassphrase
            if let problem = keyProblem(data, passphrase), problem != .encryptedKeyUnsupported { return }
            form.keyData = data
            form.keyPicked = true
            if !form.passphraseEdited { form.sshKeyPassphrase = "" }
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
        let url = harnessDirectory.appendingPathComponent("nodex-key-\\(UUID().uuidString)")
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

            // A file that is no private key, for example the .pub file beside it, is not taken for an encrypted key.
            do {
                let env = Env(context: context)
                let id = try passwordServer(env)
                let screen = env.open(id)
                screen.choose(.sshKey)
                screen.importKey(Data("ssh-ed25519 AAAA".utf8))
                print("publicKeyFile:picked=\\(screen.form.keyPicked),loaded=\\(screen.form.keyData != nil)")
                env.leave(screen)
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
                // A new row with its sudo password, added as onboarding adds it (update() keeps references).
                let id = UUID()
                let auth = try env.coordinator.saveAuthCredential(
                    serverID: id, authChoice: .password, password: "hunter2", keyData: nil, passphrase: nil
                )
                var server = makeServer(id, auth: auth)
                server.sudoKeychainID = try env.coordinator.saveSudoPassword("old-sudo", serverID: id)
                env.store.add(server)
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

    /// File-backed SwiftData around a scenario body: open(name, allowsSave:) (a read-only context on the
    /// same file refuses saves), relaunch (a fresh store on a fresh context models the next launch), seed,
    /// legacyKeyServer, keyDraft, alt, slot and describe.
    static let fileStoreHeader = """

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
                ServerConfigRecord.self, SSHKeyRecord.self, MetricRecordData.self, KnownHostKeyRecord.self,
                KnownHostTrustEventRecord.self,
            ])
            func open(_ name: String, allowsSave: Bool = true) throws -> ModelContainer {
                try ModelContainer(for: schema, configurations: [ModelConfiguration(
                    name, schema: schema, url: harnessDirectory.appendingPathComponent(name + ".store"),
                    allowsSave: allowsSave, cloudKitDatabase: .none
                )])
            }
            @MainActor func relaunch(_ container: ModelContainer, _ env: Env) -> ServerPersistenceStore {
                let store = ServerPersistenceStore(credentialVault: env.vault, secretLookup: { env.secrets.status(id: $0) })
                store.setModelContext(ModelContext(container))
                store.load()
                return store
            }
            /// A password server, with a sudo password on sudo-<id> when asked, added as onboarding adds it.
            @MainActor func seed(_ env: Env, sudo: Bool = false) throws -> UUID {
                let id = UUID()
                let auth = try env.coordinator.saveAuthCredential(
                    serverID: id, authChoice: .password, password: "old-password", keyData: nil, passphrase: nil
                )
                var server = makeServer(id, auth: auth)
                if sudo { server.sudoKeychainID = try env.coordinator.saveSudoPassword("old-sudo", serverID: id) }
                env.store.add(server)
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
    """

    static let fileStoreFooter = """
            exit(0)
        } catch {
            print(error)
            exit(1)
        }
    }
    dispatchMain()
    """

    static func fileStoreProgram(_ body: String) -> String {
        fileStoreHeader + "\n" + body + "\n" + fileStoreFooter
    }

    /// Round 4: the row is saved before any Keychain item it stops referencing goes. A file-backed
    /// SwiftData store refuses saves through a read-only context on the same file; a fresh store on a
    /// fresh context models the next launch.
    static let orderScenarios = fileStoreProgram("""
            // Finding 1, edit: the row save fails after the new key was written. The password and the
            // row's reference to it stay, the new items go, and the same leave saves once saves work.
            do {
                let writable = try open("edit")
                let readOnly = try open("edit", allowsSave: false)
                let env = Env(context: writable.mainContext)
                let id = try seed(env)
                let vault = env.secrets.items
                let screen = keyDraft(env, id)
                env.store.setModelContext(readOnly.mainContext)
                let saved = env.leave(screen)
                print("r4f1edit:saved=\\(saved),memory=\\(slot(env.store, id)),durable=\\(describe(relaunch(writable, env), env, id)),sameVault=\\(env.secrets.items == vault)")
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

            // The same load when the row cannot be saved: the row on disk still names the older items, so they stay,
            // nothing new is left behind, and the next launch moves them.
            do {
                let writable = try open("legacyRefused")
                let readOnly = try open("legacyRefused", allowsSave: false)
                let env = Env(context: writable.mainContext)
                let id = try legacyKeyServer(env)
                try env.vault.saveString("old-sudo", id: "legacy-sudo")
                var server = env.store.server(for: id)!
                server.sudoKeychainID = "legacy-sudo"
                env.commit(server)
                let vault = env.secrets.items
                let refused = ServerPersistenceStore(credentialVault: env.vault, secretLookup: { env.secrets.status(id: $0) })
                refused.setModelContext(readOnly.mainContext)
                refused.load()
                print("legacyRefused:sameVault=\\(env.secrets.items == vault),loaded=\\(describe(refused, env, id)),sudo=\\(refused.server(for: id)?.sudoKeychainID ?? "nil")")
                let next = relaunch(writable, env)
                let moved = [KeychainID.auth(for: id), KeychainID.authPassphrase(for: id), KeychainID.sudo(for: id)]
                print("legacyRefused:next=\\(describe(next, env, id)),moved=\\(Set(env.secrets.items.keys) == Set(moved)),sudo=\\(env.vault.readString(id: KeychainID.sudo(for: id)) ?? "nil")")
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
    """)

    static let orderExpected = [
        "r4f1edit:saved=false,memory=stable,durable=slot=stable,auth=password,usable=true,sameVault=true",
        "r4f1editRetry:slot=alternate,auth=key,usable=true,oldPassword=false",
        "r4f1relaunch:loaded=alternate,durable=slot=alternate,auth=key,usable=true",
        "r4f2distro:slot=alternate,auth=password,usable=true,password=new-password,fedora=true",
        "r4f3alternate:loaded=alternate,next=slot=alternate,auth=key,usable=true",
        "r4f3legacy:loaded=legacy-key,stableCopy=false,next=slot=stable,auth=key,usable=true",
        "legacyRefused:sameVault=true,loaded=slot=legacy-key,auth=key,usable=true,sudo=legacy-sudo",
        "legacyRefused:next=slot=stable,auth=key,usable=true,moved=true,sudo=old-sudo",
        "r4m4reconnect:slotMoved=true,samePassword=false,passwordToKey=true",
        "r4m5delete:rowGone=true,leftovers=0",
        "r4m5copyFailure:loaded=slot=legacy-key,auth=key,usable=true,stableCopy=false",
    ]

    /// A key-file passphrase and a sudo password under an older ID: the saved row reads these items, so a refused row
    /// save leaves every item as it was, the next launch still reads them, and a retry writes the change once.
    static let refusedEditScenarios = fileStoreProgram("""
            let keyPath = temp.appendingPathComponent("id_file").path
            /// Only its own passphrase opens the key file, so each edit replaces the file as well.
            func keyFile(_ contents: String) throws { try contents.write(toFile: keyPath, atomically: true, encoding: .utf8) }
            /// What the row reads through its references, and the IDs of all items.
            @MainActor func reads(_ server: HostConfig?, _ env: Env) -> String {
                guard let server else { return "no row" }
                let passphrase = env.vault.readString(id: KeychainID.authPassphrase(for: server.id)) ?? "nil"
                let sudo = server.sudoKeychainID.flatMap { env.vault.readString(id: $0) } ?? "nil"
                return "\\(server.hostname),keyFile=\\(server.authMethod == .keyFile(keyPath)),passphrase=\\(passphrase),sudo=\\(sudo),items=\\(env.secrets.items.count)"
            }
            for (name, edit) in [
                ("replace", { (screen: Screen) in screen.typePassphrase("new-pass") }),
                ("clear", { (screen: Screen) in screen.typePassphrase("") }),
                ("migrate", { (_: Screen) in }),
            ] {
                let writable = try open(name)
                let readOnly = try open(name, allowsSave: false)
                let env = Env(context: writable.mainContext)
                let id = UUID()
                try env.vault.saveString("old-pass", id: KeychainID.authPassphrase(for: id))
                try env.vault.saveString("old-sudo", id: "legacy-sudo")
                var server = makeServer(id, auth: .keyFile(keyPath))
                server.sudoKeychainID = "legacy-sudo"
                env.store.add(server)
                let vault = env.secrets.items

                let screen = env.open(id)
                screen.setHost("changed.example", user: "root")
                edit(screen)
                try keyFile(["replace": "ENC:new-pass", "clear": "PLAIN"][name] ?? "ENC:old-pass")
                env.store.setModelContext(readOnly.mainContext)
                let saved = env.leave(screen)
                print("refused:\\(name):saved=\\(saved),sameVault=\\(env.secrets.items == vault),\\(reads(env.store.server(for: id), env))")

                // The next launch, on a copy of the Keychain, because loading moves the older sudo item itself.
                let next = Env(context: writable.mainContext)
                next.secrets.items = env.secrets.items
                print("refused:\\(name):next:\\(reads(relaunch(writable, next).server(for: id), next))")

                env.store.setModelContext(writable.mainContext)
                let before = env.secrets.saves
                let retried = env.leave(screen)
                let stableSudo = env.store.server(for: id)?.sudoKeychainID == KeychainID.sudo(for: id)
                print("refused:\\(name):retry=\\(retried),problems=\\(env.last?.problems.count ?? -1),writes=\\(env.secrets.saves - before),stableSudo=\\(stableSudo),\\(reads(relaunch(writable, env).server(for: id), env))")
                env.leave(env.open(id))
                print("refused:\\(name):again=\\(env.secrets.saves - before)")
            }

            // The Keychain refuses the new passphrase: that is known before the row is saved, so the edit counts as
            // incomplete and a new address does not connect by itself.
            do {
                let env = Env(context: try open("passphraseRefused").mainContext)
                let id = UUID()
                try env.vault.saveString("old-pass", id: KeychainID.authPassphrase(for: id))
                env.store.add(makeServer(id, auth: .keyFile(keyPath)))
                try keyFile("ENC:new-pass")
                let screen = env.open(id)
                screen.setHost("changed.example", user: "root")
                screen.typePassphrase("new-pass")
                env.secrets.saveBudget = 0
                let edit = ServerDetailLeavePolicy.settingsEdit(
                    for: screen.form, savedServers: env.store.servers, isDemoMode: false, demoServerID: demoID,
                    keyOpens: keyOpens, readKeyFile: { try? Data(contentsOf: URL(fileURLWithPath: $0)) })!
                let attempt = env.coordinator.saveSettingsEdit(edit)!
                print("passphraseRefused:incomplete=\\(attempt.problems.contains(where: \\.keepsEarlierSignIn)),changed=\\(attempt.secretChanged),\\(reads(env.store.server(for: id), env))")
            }

            // Only the last write fails: the old passphrase and the draft stay, and the failure is named.
            do {
                let env = Env(context: try open("passphraseFails").mainContext)
                let id = UUID()
                try env.vault.saveString("old-pass", id: KeychainID.authPassphrase(for: id))
                env.store.add(makeServer(id, auth: .keyFile(keyPath)))
                try keyFile("ENC:new-pass")
                let screen = env.open(id)
                screen.setHost("changed.example", user: "root")
                screen.typePassphrase("new-pass")
                env.secrets.failSaves = [KeychainID.authPassphrase(for: id)]
                env.leave(screen)
                print("passphraseFails:\\(env.last?.problems ?? []),committed=\\(env.last?.committedAuth == true),changed=\\(env.last?.secretChanged == true),unsaved=\\(env.hasUnsavedChanges(screen)),\\(reads(env.store.server(for: id), env))")
                env.secrets.failSaves = []
                env.leave(screen)
                print("passphraseRetry:unsaved=\\(env.hasUnsavedChanges(screen)),\\(reads(env.store.server(for: id), env))")
            }
    """)

    static let refusedEditExpected = ["replace", "clear", "migrate"].flatMap { name -> [String] in
        let old = "box.example,keyFile=true,passphrase=old-pass,sudo=old-sudo,items=2"
        let (writes, passphrase, items) = ["replace": (3, "new-pass", 2), "clear": (1, "nil", 1)][name] ?? (1, "old-pass", 2)
        return [
            "refused:\(name):saved=false,sameVault=true,\(old)",
            "refused:\(name):next:\(old)",
            "refused:\(name):retry=true,problems=0,writes=\(writes),stableSudo=true,"
                + "changed.example,keyFile=true,passphrase=\(passphrase),sudo=old-sudo,items=\(items)",
            "refused:\(name):again=\(writes)",
        ]
    } + [
        "passphraseRefused:incomplete=true,changed=false,box.example,keyFile=true,passphrase=old-pass,sudo=nil,items=1",
        "passphraseFails:[NodexCore.ServerCredentialProblem.credentialWriteFailed],committed=false,changed=false,unsaved=true,"
            + "changed.example,keyFile=true,passphrase=old-pass,sudo=nil,items=1",
        "passphraseRetry:unsaved=false,changed.example,keyFile=true,passphrase=new-pass,sudo=nil,items=1",
    ]

    /// Round-5 review (D30): a row's credential references change only through the detail screen's
    /// commit; every other save keeps them, and a refused save changes no Keychain item and leaves other
    /// stores' pending changes in the shared context.
    static let credentialReferenceScenarios = fileStoreProgram("""
            // (a) Enabling tmux took the server before its SSH awaits; meanwhile the same password was
            // re-entered in Settings, moving it to the other slot. The whole-server save keeps the new reference.
            do {
                let container = try open("tmux")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                let captured = env.store.server(for: id)!
                let screen = env.open(id)
                screen.typePassword("old-password")
                env.leave(screen)
                let saved = env.enableTmux(captured: captured)
                let durable = relaunch(container, env)
                print("d30tmux:saved=\\(saved),\\(describe(durable, env, id)),tmux=\\(durable.server(for: id)?.tmuxEnabled == true),memory=\\(slot(env.store, id))")
            }

            // (a) The same after a switch to a key and a first sudo password: the auth kind and the sudo
            // reference stay too.
            do {
                let container = try open("tmuxKind")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                let captured = env.store.server(for: id)!
                let screen = keyDraft(env, id)
                screen.typeSudo("new-sudo")
                env.leave(screen)
                env.enableTmux(captured: captured)
                let durable = relaunch(container, env)
                let sudo = durable.server(for: id)?.sudoKeychainID.flatMap { env.vault.readString(id: $0) } ?? "nil"
                print("d30tmuxKind:\\(describe(durable, env, id)),sudo=\\(sudo),tmux=\\(durable.server(for: id)?.tmuxEnabled == true)")
            }

            // (b) Review-5 finding 2: the row already reads sudo-<id>; a host change with a replacement sudo
            // password is refused by SwiftData. Memory, disk and the sudo password stay as saved.
            do {
                let writable = try open("sudo")
                let readOnly = try open("sudo", allowsSave: false)
                let env = Env(context: writable.mainContext)
                let id = try seed(env, sudo: true)
                let before = env.store.server(for: id)!
                let sudo = { env.vault.readString(id: KeychainID.sudo(for: id)) ?? "nil" }
                let screen = env.open(id)
                screen.setHost("changed.example", user: "root")
                screen.typeSudo("replacement")
                env.store.setModelContext(readOnly.mainContext)
                let refused = env.leave(screen)
                print("d30sudoRefused:saved=\\(refused),memory=\\(env.store.server(for: id) == before),durable=\\(relaunch(writable, env).server(for: id) == before),sudo=\\(sudo())")
                // Saves work again but the sudo write fails: the row saves, the old password and the draft stay.
                env.store.setModelContext(writable.mainContext)
                env.secrets.failSaves = [KeychainID.sudo(for: id)]
                let rowSaved = env.leave(screen)
                let durable = relaunch(writable, env).server(for: id)
                print("d30sudoWriteFails:saved=\\(rowSaved),host=\\(durable?.hostname ?? "nil"),ref=\\(durable?.sudoKeychainID == KeychainID.sudo(for: id)),sudo=\\(sudo()),draft=\\(screen.form.savedSudoPassword)")
                env.secrets.failSaves = []
                env.leave(screen)
                print("d30sudoRetry:sudo=\\(sudo()),ref=\\(relaunch(writable, env).server(for: id)?.sudoKeychainID == KeychainID.sudo(for: id))")
            }

            // (c) Review-5 medium 4: another store's row deletion is pending in the shared context when a server
            // edit's save is refused. The deletion stays pending, and the server row the context holds for autosave
            // is the saved one.
            do {
                let writable = try open("shared")
                let readOnly = try open("shared", allowsSave: false)
                let env = Env(context: writable.mainContext)
                let id = try seed(env)
                let before = env.store.server(for: id)!
                let keyID = KeychainID.sshKey(for: UUID())
                writable.mainContext.insert(SSHKeyRecord(name: "Library", fingerprint: "test", keychainID: keyID, keyType: "ed25519"))
                try writable.mainContext.save()
                let context = readOnly.mainContext
                env.store.setModelContext(context)
                context.delete(try context.fetch(FetchDescriptor<SSHKeyRecord>()).first!)
                let screen = env.open(id)
                screen.setHost("changed.example", user: "root")
                let saved = env.leave(screen)
                let libraryRows = try context.fetch(FetchDescriptor<SSHKeyRecord>()).count
                let pending = try context.fetch(FetchDescriptor<ServerConfigRecord>()).map { $0.toHostConfig() }
                print("d30library:saved=\\(saved),libraryRows=\\(libraryRows),pendingServer=\\(pending == [before]),memory=\\(env.store.server(for: id) == before)")
            }

            // Pin: only the credential commit changes the row's credential references (the field update
            // cannot name them: onlyTheDetailScreenCommitSavesAWholeServer).
            do {
                let container = try open("pin")
                let env = Env(context: container.mainContext)
                let id = try seed(env, sudo: true)
                var changed = env.store.server(for: id)!
                changed.authMethod = .keyFile("/tmp/nodex-other-key")
                changed.sudoKeychainID = nil
                let committed = env.commit(changed)
                let afterCommit = relaunch(container, env).server(for: id)!
                let commitChanges = afterCommit.authMethod == changed.authMethod && afterCommit.sudoKeychainID == nil
                print("d30pin:committed=\\(committed),commitChanges=\\(commitChanges)")
            }

            // Intended: a new server from onboarding (submit, then addServer's add) references its saved
            // password and sudo password, also after relaunch.
            do {
                let container = try open("onboarding")
                let env = Env(context: container.mainContext)
                var draft = ServerDraft.prefilled()
                draft.host = "new.example"
                draft.username = "root"
                draft.password = "first-password"
                draft.sudoPassword = "first-sudo"
                let result = try env.coordinator.submit(draft: draft, testedCapabilities: nil, testPassed: true)
                env.store.add(result.server)
                let id = result.server.id
                let durable = relaunch(container, env)
                let sudo = durable.server(for: id)?.sudoKeychainID.flatMap { env.vault.readString(id: $0) } ?? "nil"
                print("d30onboarding:\\(describe(durable, env, id)),sudo=\\(sudo)")
            }
    """)

    static let credentialReferenceExpected = [
        "d30tmux:saved=true,slot=alternate,auth=password,usable=true,tmux=true,memory=alternate",
        "d30tmuxKind:slot=alternate,auth=key,usable=true,sudo=new-sudo,tmux=true",
        "d30sudoRefused:saved=false,memory=true,durable=true,sudo=old-sudo",
        "d30sudoWriteFails:saved=true,host=changed.example,ref=true,sudo=old-sudo,draft=replacement",
        "d30sudoRetry:sudo=replacement,ref=true",
        "d30library:saved=false,libraryRows=0,pendingServer=true,memory=true",
        "d30pin:committed=true,commitChanges=true",
        "d30onboarding:slot=stable,auth=password,usable=true,sudo=first-sudo",
    ]

    /// Round-6 review (D31): background and toggle writers change only their own fields, by ID, on the row
    /// as saved when they land, and the detail screen's commit keeps the fields only those writers change.
    static let staleWriterScenarios = fileStoreProgram("""
            /// The row as saved: host, user, the credential it references and that credential's value.
            @MainActor func row(_ store: ServerPersistenceStore, _ env: Env, _ id: UUID) -> String {
                let server = store.server(for: id)
                let password = server?.authMethod.keychainSecretID.flatMap { env.vault.readString(id: $0) } ?? "nil"
                return "host=\\(server?.hostname ?? "nil"),user=\\(server?.username ?? "nil"),\\(describe(store, env, id)),password=\\(password)"
            }
            /// The detail screen opened on the server with its hostname, user and password changed.
            @MainActor func moveScreen(_ env: Env, _ id: UUID) -> Screen {
                let screen = env.open(id)
                screen.setHost("new.example", user: "admin")
                screen.typePassword("new-password")
                return screen
            }

            // (a) Review-6 blocker: enabling tmux took the server before its SSH awaits; meanwhile the
            // hostname, user and password changed in Settings. The tmux write lands after that commit.
            do {
                let container = try open("d31tmux")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                let captured = env.store.server(for: id)!
                env.leave(moveScreen(env, id))
                let saved = env.enableTmux(captured: captured)
                let durable = relaunch(container, env)
                print("d31tmux:saved=\\(saved),\\(row(durable, env, id)),tmux=\\(durable.server(for: id)?.tmuxEnabled == true),memory=\\(env.store.server(for: id) == durable.server(for: id))")
                // Intended: disabling it afterwards saves and changes nothing else.
                env.disableTmux(id)
                let off = relaunch(container, env)
                print("d31tmuxOff:\\(row(off, env, id)),tmux=\\(off.server(for: id)?.tmuxEnabled == true)")
            }

            // (a) The same with the tmux write landing while the detail screen is still open: leaving keeps it.
            do {
                let container = try open("d31tmuxOpen")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                let captured = env.store.server(for: id)!
                let screen = moveScreen(env, id)
                env.enableTmux(captured: captured)
                env.leave(screen)
                let durable = relaunch(container, env)
                print("d31tmuxOpen:\\(row(durable, env, id)),tmux=\\(durable.server(for: id)?.tmuxEnabled == true)")
            }

            // (b) Capability refreshes that took the server before their await: one lands while the detail
            // screen (hostname, user and password changed) is open, a later one after its commit.
            do {
                let container = try open("d31caps")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                let captured = env.store.server(for: id)!
                let first = ServerCapabilities(kernel: "first")
                let screen = moveScreen(env, id)
                env.refreshedCapabilities(first, captured: captured)
                env.leave(screen)
                let keptOnLeave = relaunch(container, env).server(for: id)?.capabilities == first
                env.refreshedCapabilities(ServerCapabilities(kernel: "second"), captured: captured)
                let durable = relaunch(container, env)
                print("d31caps:keptOnLeave=\\(keptOnLeave),\\(row(durable, env, id)),caps=\\(durable.server(for: id)?.capabilities?.kernel ?? "nil")")
            }

            // A field write for a server deleted before it lands is a no-op: the row stays deleted.
            do {
                let container = try open("d31gone")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                let captured = env.store.server(for: id)!
                env.store.delete(id, metricsStore: MetricsStore.shared)
                let saved = env.enableTmux(captured: captured)
                env.detected(.fedora, captured: captured)
                print("d31gone:saved=\\(saved),memory=\\(env.store.server(for: id) == nil),durable=\\(relaunch(container, env).server(for: id) == nil)")
            }

            // Intended: the monitoring and journal settings save their own field and nothing else.
            do {
                let container = try open("d31settings")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                env.setPollInterval(id, 30)
                env.setJournalUseRoot(id, true)
                let durable = relaunch(container, env)
                let saved = durable.server(for: id)
                print("d31settings:\\(row(durable, env, id)),poll=\\(saved?.pollIntervalSeconds ?? 0),journal=\\(saved?.journalUseRoot == true)")
            }
    """)

    static let staleWriterExpected = [
        "d31tmux:saved=true,host=new.example,user=admin,slot=alternate,auth=password,usable=true,password=new-password,tmux=true,memory=true",
        "d31tmuxOff:host=new.example,user=admin,slot=alternate,auth=password,usable=true,password=new-password,tmux=false",
        "d31tmuxOpen:host=new.example,user=admin,slot=alternate,auth=password,usable=true,password=new-password,tmux=true",
        "d31caps:keptOnLeave=true,host=new.example,user=admin,slot=alternate,auth=password,usable=true,password=new-password,caps=second",
        "d31gone:saved=false,memory=true,durable=true",
        "d31settings:host=box.example,user=root,slot=stable,auth=password,usable=true,password=old-password,poll=30,journal=true",
    ]

    /// What a save reports, what counts as unsaved, and which edits touch the sudo password and the distribution.
    static let saveOutcomeScenarios = fileStoreProgram("""
            @MainActor func problems(_ env: Env) -> String {
                (env.last?.problems ?? []).map { "\\($0)" }.joined(separator: "|")
            }

            // An untouched screen has nothing to save, also when distro detection lands while it is open; the save
            // keeps what was detected.
            do {
                let container = try open("unsaved")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                let screen = env.open(id)
                let atOpen = env.hasUnsavedChanges(screen)
                env.detected(.fedora, captured: env.store.server(for: id)!)
                let afterDetection = env.hasUnsavedChanges(screen)
                screen.typePassword("new-password")
                let typed = env.hasUnsavedChanges(screen)
                env.leave(screen)
                let fedora = env.store.server(for: id)?.distro == .fedora
                print("unsaved:open=\\(atOpen),detected=\\(afterDetection),typed=\\(typed),saved=\\(env.hasUnsavedChanges(screen)),fedora=\\(fedora)")
            }

            do {
                let container = try open("usernameBytes")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                var original = env.store.server(for: id)!
                original.username = "caf\\u{E9}"
                let prepared = env.commit(original)
                let screen = env.open(id)
                let replacement = "cafe\\u{301}"
                screen.form.workingServer.username = replacement
                let changed = env.hasUnsavedChanges(screen)
                env.leave(screen)
                let reloaded = relaunch(container, env).server(for: id)?.username
                print("usernameBytes:prepared=\\(prepared),changed=\\(changed),saved=\\(reloaded?.utf8.elementsEqual(replacement.utf8) == true),unsaved=\\(env.hasUnsavedChanges(screen))")
            }

            // Another sign-in method and back is no change for a stored key.
            do {
                let container = try open("toggled")
                let env = Env(context: container.mainContext)
                let id = try legacyKeyServer(env)
                let screen = env.open(id)
                screen.choose(.password)
                let away = env.hasUnsavedChanges(screen)
                screen.choose(.sshKey)
                print("toggled:away=\\(away),back=\\(env.hasUnsavedChanges(screen))")
                // A replacement is not tried with the passphrase of the stored key.
                screen.importKey(Data("ENC:other".utf8))
                print("replacement:picked=\\(screen.form.keyPicked),passphrase=[\\(screen.form.sshKeyPassphrase)]")
            }

            // The rest of the server is saved, and each part that was not is named and stays unsaved.
            do {
                let container = try open("problems")
                let env = Env(context: container.mainContext)
                let id = try seed(env, sudo: true)
                let screen = env.open(id)
                screen.form.workingServer.displayName = "renamed"
                screen.choose(.sshKey)
                env.leave(screen)
                print("noKey:\\(problems(env)),name=\\(env.store.server(for: id)?.displayName ?? "nil"),unsaved=\\(env.hasUnsavedChanges(screen))")
                screen.importKey(Data("ENC:pp".utf8))
                screen.typePassphrase("wrong")
                env.leave(screen)
                print("wrongPassphrase:\\(problems(env)),unsaved=\\(env.hasUnsavedChanges(screen))")
                screen.typePassphrase("pp")
                screen.typeSudo("new-sudo")
                env.secrets.failSaves = [alt(id), KeychainID.sudo(for: id)]
                env.leave(screen)
                print("writesFail:\\(problems(env)),unsaved=\\(env.hasUnsavedChanges(screen))")
                env.secrets.failSaves = []
                env.leave(screen)
                print("writesWork:[\\(problems(env))],unsaved=\\(env.hasUnsavedChanges(screen)),\\(describe(env.store, env, id))")
            }

            // Only another secret reconnects; the same one typed again just moves.
            do {
                let container = try open("secret")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                let screen = env.open(id)
                screen.typePassword("old-password")
                env.leave(screen)
                let same = env.last?.secretChanged == true
                screen.typePassword("new-password")
                env.leave(screen)
                print("secret:same=\\(same),new=\\(env.last?.secretChanged == true),sudo=\\(env.last?.sudoChanged == true)")
            }

            // Passwordless sudo on and off again keeps the saved password; left on, nothing typed stays behind.
            do {
                let container = try open("passwordless")
                let env = Env(context: container.mainContext)
                let id = try seed(env, sudo: true)
                let screen = env.open(id)
                screen.form.passwordlessSudo = true
                let on = env.hasUnsavedChanges(screen)
                screen.form.passwordlessSudo = false
                let off = env.hasUnsavedChanges(screen)
                env.leave(screen)
                print("passwordlessTouched:on=\\(on),off=\\(off),sudo=\\(env.vault.readString(id: KeychainID.sudo(for: id)) ?? "nil"),changed=\\(env.last?.sudoChanged == true)")
                let plainID = try seed(env)
                let plain = env.open(plainID)
                plain.typeSudo("typed-first")
                plain.form.passwordlessSudo = true
                env.leave(plain)
                print("passwordlessOn:item=\\(env.vault.hasSecret(id: KeychainID.sudo(for: plainID))),ref=\\(env.store.server(for: plainID)?.sudoKeychainID != nil),changed=\\(env.last?.sudoChanged == true)")
            }
    """)

    static let saveOutcomeExpected = [
        "unsaved:open=false,detected=false,typed=true,saved=false,fedora=true",
        "usernameBytes:prepared=true,changed=true,saved=true,unsaved=false",
        "toggled:away=true,back=false",
        "replacement:picked=true,passphrase=[]",
        "noKey:keyMissing,name=renamed,unsaved=true",
        "wrongPassphrase:keyDoesNotOpen,unsaved=true",
        "writesFail:credentialWriteFailed|sudoWriteFailed,unsaved=true",
        "writesWork:[],unsaved=false,slot=alternate,auth=key,usable=true",
        "secret:same=false,new=true,sudo=false",
        "passwordlessTouched:on=true,off=false,sudo=old-sudo,changed=false",
        "passwordlessOn:item=false,ref=false,changed=true",
    ]

    static let sourceFiles = [
        "Nodex/UI/Screens/Onboarding/ServerSetupCoordinator.swift",
        "Nodex/UI/Screens/Onboarding/ServerDraft.swift",
    ] + ServerPersistenceOrderTests.sourceFiles

    static let expected = [
        // #14
        "deleted:leftover=[],resurrected=false,saved=false",
        "halfKey:auth=password,item=hunter2,passphrase=nil",
        // Round 1
        "demo:saved=false,host=demo.nodex.app,secrets=0,serversAfterExit=0",
        "lockedKey:auth=password,item=hunter2,passphrase=nil",
        "unlockedKey:auth=key,item=ENC:pp,passphrase=pp",
        "publicKeyFile:picked=false,loaded=false",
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

    @Test(.timeLimit(.minutes(5)))
    func aRefusedEditLeavesTheItemsThatTheSavedRowReads() throws {
        let lines = try Self.run(scenarios: Self.refusedEditScenarios)
        for line in Self.refusedEditExpected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    /// Round-5 review (D30), tests (a), (b), (c) and the runtime pin: see credentialReferenceScenarios.
    @Test(.timeLimit(.minutes(5)))
    func credentialReferencesChangeOnlyThroughTheDetailScreenCommit() throws {
        let lines = try Self.run(scenarios: Self.credentialReferenceScenarios)
        for line in Self.credentialReferenceExpected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func aSaveNamesWhatItDidNotSaveAndOnlyRealEditsCountAsUnsaved() throws {
        let lines = try Self.run(scenarios: Self.saveOutcomeScenarios)
        for line in Self.saveOutcomeExpected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    /// Round-6 review (D31), tests (a) and (b): see staleWriterScenarios.
    @Test(.timeLimit(.minutes(5)))
    func backgroundWritersLandOnTheRowSavedNow() throws {
        let lines = try Self.run(scenarios: Self.staleWriterScenarios)
        for line in Self.staleWriterExpected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    /// D31 pin: no production code saves a whole server except add (new rows only), delete and the detail
    /// screen's commit (pinned above); background and toggle writers name their fields through
    /// updateServerFields, which loads the row by ID when it writes.
    @Test
    func onlyTheDetailScreenCommitSavesAWholeServer() throws {
        let root = SourceHarness.repoFile("Nodex")
        let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects ?? [])
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        var wholeRowSaves: [String] = []
        for url in files {
            for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//") else { continue }
                if code.range(of: #"\bupdateServer\("#, options: .regularExpression) != nil
                    || (code.contains("serverStore.update(") && !code.contains("serverStore.update(id, changes)"))
                {
                    wholeRowSaves.append("\(url.lastPathComponent): \(code)")
                }
            }
        }
        #expect(wholeRowSaves.isEmpty, "\(wholeRowSaves)")

        // The store's entry points that take a whole server.
        let store = Self.section(
            try SourceHarness.text("Nodex/Models/Stores/ServerPersistenceStore.swift"),
            from: "final class ServerPersistenceStore {", to: "\n}\n"
        )
        let signature = try Regex(#"(?m)^    (?:@\w+ )*func (\w+)\(([^)]*)\)"#)
        let wholeServerEntryPoints = store.matches(of: signature)
            .filter { $0.output[2].substring?.contains("HostConfig") == true }
            .compactMap { $0.output[1].substring.map(String.init) }
        #expect(wholeServerEntryPoints.sorted() == ["add", "addFixture", "commitCredentials", "removeUntouchedFixture"], "\(wholeServerEntryPoints)")

        func source(_ path: String) throws -> String {
            try SourceHarness.text(path)
        }
        let helpers = try source("Nodex/App/AppViewModel+Helpers.swift")
        let polling = try source("Nodex/App/AppViewModel+Polling.swift")
        let services = try source("Nodex/App/AppViewModel+Services.swift")
        let writers = [
            Self.section(helpers, from: "func setTmuxWorkspaceEnabled(", to: "func captureTmuxWorkspace("),
            Self.section(polling, from: "func refreshCapabilities()", to: "\n    }\n"),
            Self.section(polling, from: "func detectAndUpdateDistro()", to: "\n    }\n"),
            Self.section(services, from: "func persistJournalUseRoot(", to: "\n    }\n"),
        ]
        for body in writers {
            #expect(body.contains("updateServerFields("), "\(body)")
        }
        let monitoring = try source("Nodex/UI/Screens/Settings/SettingsMonitoringSection.swift")
        #expect(monitoring.contains("settings.updateServerFields("))
        #expect(!monitoring.contains("Binding<HostConfig>"))
        // hostConfig is read-only: its old setter replaced the in-memory row whole.
        let hostConfig = Self.section(try source("Nodex/App/AppViewModel.swift"), from: "var hostConfig: HostConfig {", to: "var hasSudoAccess")
        #expect(!hostConfig.isEmpty && !hostConfig.contains("set {"))
    }

    /// D30 pin: production code names the credential-commit entry points only in the detail screen's
    /// persist() and its pass-throughs; background and toggle writers save through updateServerFields.
    @Test
    func onlyTheDetailScreenLeaveCommitsCredentialReferences() throws {
        let root = SourceHarness.repoFile("Nodex")
        let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects ?? [])
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        var found: [String] = []
        for url in files {
            for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//"),
                    code.contains("commitCredentials(") || code.contains("commitServerCredentials(")
                else { continue }
                found.append("\(url.lastPathComponent): \(code)")
            }
        }
        #expect(found.sorted() == Self.credentialCommitLines.sorted(), "\(found.sorted())")

        let helpers = try SourceHarness.text("Nodex/App/AppViewModel+Helpers.swift")
        let fields = Self.section(helpers, from: "func updateServerFields(", to: "func commitServerCredentials(")
        #expect(fields.contains("serverStore.update(id, changes)"))
        let tmux = Self.section(helpers, from: "func setTmuxWorkspaceEnabled(", to: "func captureTmuxWorkspace(")
        #expect(tmux.contains("updateServerFields(server.id, [.capabilities(caps), .tmuxEnabled(true), .tmuxSessionName(session)])"))
        #expect(!tmux.contains("commitServerCredentials"))
    }

    /// Every production line that names a credential-commit entry point.
    static let credentialCommitLines = [
        "ServerPersistenceStore.swift: func commitCredentials(_ server: HostConfig) -> Bool {",
        "AppViewModel+ServerList.swift: func commitServerCredentials(",
        "AppViewModel+ServerList.swift: let saved = serverStore.commitCredentials(server)",
        "SettingsState.swift: func commitServerCredentials(",
        "SettingsState.swift: let rowSaved = viewModel.commitServerCredentials(attempt.server) {",
        "ServerDetailView.swift: guard let result = settings.commitServerCredentials(attempt, finish: { rowSaved in",
    ]

    /// Round 4: the app code the Env actions mirror (distro detection, the reconnect check, persist()).
    @Test
    func backgroundWritesAndReconnectUseTheSavedRowAndIgnoreKeychainSlots() throws {
        let polling = try SourceHarness.text("Nodex/App/AppViewModel+Polling.swift")
        let capabilities = Self.section(polling, from: "func refreshCapabilities()", to: "\n    }\n")
        #expect(capabilities.contains("updateServerFields(config.id, [.capabilities(caps)])"))
        let distro = Self.section(polling, from: "func detectAndUpdateDistro()", to: "\n    }\n")
        #expect(distro.contains("updateServerFields(config.id, [.distro(detected)])"))
        let helpers = try SourceHarness.text("Nodex/App/AppViewModel+Helpers.swift")
        let didSave = Self.section(helpers, from: "private func didSaveServer(", to: "func deleteServer")
        #expect(didSave.contains("ServerReconnectPolicy.requiresReconnect(from: previous, to: server)"))
        #expect(!didSave.contains("previous.authMethod != server.authMethod"))
        let services = try SourceHarness.text("Nodex/App/AppViewModel+Services.swift")
        #expect(Self.section(services, from: "func persistJournalUseRoot(", to: "\n    }\n").contains("updateServerFields(id, [.journalUseRoot(value)])"))
        let persistBody = Self.section(try Self.viewSource(), from: "private func persist()", to: "private func handlePowerActionTap")
        #expect(persistBody.contains("settings.commitServerCredentials(attempt, finish: { rowSaved in"))
        #expect(persistBody.contains("setup.finishSettingsSave(attempt, rowSaved: rowSaved)"))
        let settings = try SourceHarness.text("Nodex/Models/Stores/SettingsState.swift")
        #expect(settings.contains("viewModel.commitServerCredentials(attempt.server) {"))
        #expect(settings.contains("let finished = finish(true)"))
        #expect(settings.contains("signInIncomplete: finished?.problems.contains(where: \\.keepsEarlierSignIn) ?? true"))
    }

    /// The text between two markers, or "" when either is missing (so every check still runs).
    private static func section(_ text: String, from start: String, to end: String) -> String {
        guard let startRange = text.range(of: start),
            let endRange = text.range(of: end, range: startRange.upperBound..<text.endIndex)
        else { return "" }
        return String(text[startRange.upperBound..<endRange.lowerBound])
    }

    private static func viewSource() throws -> String {
        try SourceHarness.text("Nodex/UI/Screens/Settings/ServerDetailView.swift")
    }

    /// Finding 5: the view gathers inputs and applies the result of the tested functions, with the
    /// store's list as the saved servers and the real key check passed to the leave decision
    /// (not a flag set at import).
    @Test
    func detailViewLeavesThroughTheTestedDecisionWithTheRealKeyCheck() throws {
        let text = try Self.viewSource()
        let initBody = Self.section(text, from: "init(server: HostConfig, settings: SettingsState)", to: "var body: some View")
        #expect(initBody.contains("ServerDetailFormState(loading: server"))
        #expect(initBody.contains("_storedAuth = State(initialValue: form.storedAuth)"))

        let persistBody = Self.section(text, from: "private func persist()", to: "private func handlePowerActionTap")
        #expect(persistBody.contains("ServerDetailLeavePolicy.settingsEdit("))
        #expect(persistBody.contains("savedServers: settings.servers"))
        #expect(persistBody.contains("isDemoMode: settings.isDemoMode"))
        #expect(persistBody.contains("keyPicked: keyPicked"))
        #expect(persistBody.contains("passphraseEdited: passphraseEdited"))
        #expect(persistBody.contains("storedAuth: storedAuth"))
        // The answer of the background check counts only for the same key and passphrase; else the key is opened here.
        #expect(persistBody.contains("if let keyCheck, keyCheck.isFor(data, passphrase: passphrase) { return keyCheck.problem == nil }"))
        #expect(persistBody.contains("return (try? validatePrivateKeyData(data, passphrase: passphrase)) != nil"))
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
        #expect(text.components(separatedBy: "keyPicked = true").count - 1 == 2)
        #expect(text.contains("text: passphraseFieldBinding"))
        #expect(!text.contains("text: $sshKeyPassphrase"))
        let binding = Self.section(text, from: "private var passphraseFieldBinding: Binding<String>", to: "private func normalizedSSHKeyPassphrase")
        #expect(binding.contains("passphraseEdited = true"))
        #expect(binding.contains("ServerDetailAuthPolicy.sameBytes(newValue, sshKeyPassphrase)"))
    }

    /// Both screens keep a file that did not open only when its passphrase is missing, and decide that by the
    /// typed problem: the text for an unsupported file contains the word "unencrypted".
    @Test
    func importScreensKeepOnlyAKeyWhosePassphraseIsMissing() throws {
        let detail = Self.section(try Self.viewSource(), from: "private func importKey(", to: "private func checkEditedPassphrase")
        let onboarding = Self.section(
            try SourceHarness.text("Nodex/UI/Screens/Onboarding/OnboardingView.swift"),
            from: "private func importKeyData(", to: "private func finishAndConnect")
        for body in [detail, onboarding] {
            #expect(body.contains("SSHKeyCheck.run("))
            #expect(body.contains("problem != .encryptedKeyUnsupported"))
            #expect(!body.contains("localizedCaseInsensitiveContains"))
        }
    }

    /// Finding 6 and round 1: every editing card and the favourite toggle are locked for the demo server.
    @Test
    func demoServerDetailIsLockedIncludingFavourite() throws {
        let text = try Self.viewSource()
        #expect(text.components(separatedBy: ".disabled(isDemoServer").count - 1 >= 4)
        #expect(text.range(of: #"Toggle\("Favourite", isOn: favoriteBinding\)\s*\.disabled\(isDemoServer\)"#, options: .regularExpression) != nil)
    }
}
