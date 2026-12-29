import CryptoKit
import Foundation
import NodexCore
import Security

struct ServerSetupResult {
    let server: HostConfig
    let shouldConnect: Bool
}

struct ServerAddFlowDecision {
    let shouldConnect: Bool
    let shouldOpenSettings: Bool
}

enum ServerAddFlowPolicy {
    static func decision(
        for result: ServerSetupResult,
        autoConnect: Bool,
        connectionIssue: String?,
        isDemoMode: Bool
    ) -> ServerAddFlowDecision {
        ServerAddFlowDecision(
            shouldConnect: (result.shouldConnect || autoConnect) && connectionIssue == nil,
            shouldOpenSettings: connectionIssue != nil && !isDemoMode
        )
    }
}

/// Whether saving `next` over `previous` must reconnect the selected server. Auth compares by kind
/// and key-file path, never by Keychain item ID: a commit that only moves the credential to its other
/// slot is not a connection change, so it neither reconnects nor clears a manual disconnect.
enum ServerReconnectPolicy {
    static func requiresReconnect(from previous: HostConfig, to next: HostConfig) -> Bool {
        previous.hostname != next.hostname || previous.port != next.port || previous.username != next.username
            || authSource(previous.authMethod) != authSource(next.authMethod)
    }

    private static func authSource(_ method: AuthMethod) -> String {
        switch method {
        case .password: return "password"
        case .keyData: return "key"
        case .keyFile(let path): return "keyFile:\(path)"
        case .none: return "none"
        }
    }
}

/// The connection a test of the onboarding draft ran against: host, port, user and the credential
/// (a digest, so no second copy of the secret is held). Capabilities tested for one identity are saved
/// only with a server of that same identity (issue #26 item 27).
struct ServerSetupTestIdentity: Equatable {
    let host: String
    let port: Int
    /// The username as SSH sends it: UTF-8 bytes, so a canonically equivalent spelling is a different user.
    let username: Data
    let authChoice: ServerDraft.AuthChoice
    let credentialDigest: Data

    init(draft: ServerDraft) {
        host = draft.normalizedHost
        port = ServerInputNormalizer.clampedPort(draft.port)
        username = Data(draft.normalizedUsername.utf8)
        authChoice = draft.authChoice
        switch draft.authChoice {
        case .password: credentialDigest = Data(SHA256.hash(data: Data(draft.password.utf8)))
        case .sshKey:
            // Length-prefixed, so a byte moved between the key and the passphrase changes the digest.
            let key = draft.keyData ?? Data()
            var hasher = SHA256()
            hasher.update(data: withUnsafeBytes(of: UInt64(key.count).bigEndian) { Data($0) })
            hasher.update(data: key)
            hasher.update(data: Data(draft.sshKeyPassphrase.utf8))
            credentialDigest = Data(hasher.finalize())
        case .none: credentialDigest = Data()
        }
    }
}

extension ServerSetupCoordinator {
    /// Whether a test that started on `started` may still apply its result: the draft must be the same
    /// connection now. Otherwise the result is dropped, as if the test had not run (issue #26 item 27).
    func testStillCurrent(_ started: ServerSetupTestIdentity, for draft: ServerDraft) -> Bool {
        started == ServerSetupTestIdentity(draft: draft)
    }
}

/// What a passed connection test read ahead for the first screen. It belongs to the one server that was saved from
/// that test: another profile with the same address, even one whose user name differs only by case, never gets it.
/// A class, because the readings can arrive after the setup has closed and its view state is gone.
@MainActor
final class ServerSetupPrefetch<Readings> {
    /// Nil until they arrive, which can be after the server was saved.
    var readings: Readings?
    private let tested: ServerSetupTestIdentity
    private var saved: HostConfig?

    init(testedFor tested: ServerSetupTestIdentity) {
        self.tested = tested
    }

    /// Call once `server` is saved from `draft`.
    func serverSaved(_ server: HostConfig, from draft: ServerDraft) {
        saved = tested == ServerSetupTestIdentity(draft: draft) ? server : nil
    }

    /// The readings, when they are there and `selected` is the saved server with the connection it was saved with.
    func readings(for selected: HostConfig?) -> Readings? {
        guard let saved, let selected, selected.id == saved.id,
            selected.hostname.utf8.elementsEqual(saved.hostname.utf8), selected.port == saved.port,
            selected.username.utf8.elementsEqual(saved.username.utf8), selected.authMethod == saved.authMethod
        else { return nil }
        return readings
    }
}

struct ServerSetupCredentialResult {
    let authMethod: AuthMethod
    let authKeychainID: String?
    let sudoKeychainID: String?
}

struct ServerSetupAuthenticationTest {
    let config: HostConfig
    let temporarySecretID: String
}

struct ServerSavedCredentialState {
    let hasSavedPassword: Bool
    let hasSavedSudoPassword: Bool
    let keyData: Data?
    let keyPassphrase: String
}

struct ServerSettingsEdit {
    var workingServer: HostConfig
    /// The server as currently saved; nil once it has been deleted, in which case
    /// the edit is discarded and nothing is written to the Keychain.
    var originalServer: HostConfig?
    /// The one auth decision for this save (see ServerDetailAuthPolicy).
    var auth: ServerDetailAuthDecision
    var savedSudoPassword: String
    var shouldClearSavedSudoPassword: Bool
    var passwordlessSudo: Bool
    var portText: String
}

struct ServerSettingsSaveResult {
    var server: HostConfig
    var portText: String
    var hasSavedPassword: Bool
    var hasSavedSudoPassword: Bool
    var shouldClearSavedSudoPassword: Bool
    /// True when the auth decision was a commit that reached the Keychain, or will once the row is saved.
    var committedAuth: Bool
    /// True when that commit holds another secret than the stored one, not the same one in the other slot.
    var secretChanged = false
    /// The sudo password was cleared or replaced, or is no longer needed, so a copy kept for the session is stale.
    var sudoChanged = false
    /// The parts of the edit that were not saved, while the row and everything else were.
    var problems: [ServerCredentialProblem] = []
    /// Items `server` no longer references: deleted only after it is saved (finishSettingsSave).
    var retiredItemIDs: [String] = []
    /// Items written for `server` alone: deleted instead if it cannot be saved.
    var newItemIDs: [String] = []
    /// A replacement sudo password for the sudo item the saved row already reads: written over it only
    /// after `server` is saved (finishSettingsSave), so a refused row save leaves the old password.
    var sudoOverwrite: String?
    /// A replacement passphrase for the key file the server uses. The saved row reads this item too, so it is
    /// written in the same way.
    var keyFilePassphraseOverwrite: String?
}

/// The auth credential as stored when the detail screen opened (or after its last save).
struct ServerDetailStoredAuth: Equatable {
    var method: AuthMethod
    var keyData: Data?
    var keyPassphrase: String

    init(method: AuthMethod, keyData: Data? = nil, keyPassphrase: String = "") {
        self.method = method
        self.keyData = keyData
        self.keyPassphrase = keyPassphrase
    }

    init(server: HostConfig, saved: ServerSavedCredentialState) {
        self.init(method: server.authMethod, keyData: saved.keyData, keyPassphrase: saved.keyPassphrase)
    }
}

/// A complete credential the detail screen may write.
enum ServerDetailCredential: Equatable {
    case password(String)
    /// A private key and the passphrase it opens with, written together.
    case key(Data, passphrase: String?)
    /// A new passphrase for the key file the server already uses.
    case keyFilePassphrase(path: String, passphrase: String?)
    /// "Later": the user chose to keep no credential.
    case none
}

enum ServerDetailAuthDecision: Equatable {
    /// The draft matches what is stored: write nothing.
    case unchanged
    /// The draft is complete and was validated for this save.
    case commit(ServerDetailCredential)
    /// The draft is incomplete or invalid: keep the stored key, password and passphrase exactly, and say why.
    case keepPrevious(ServerCredentialProblem)
}

/// Decides, when the detail screen saves, what happens to the stored auth credential.
/// Pure: the caller passes the key check and key-file reader. Credentials commit whole or not at all.
enum ServerDetailAuthPolicy {
    static func decision(
        for form: ServerDetailFormState,
        keyOpens: (Data, String?) -> Bool,
        readKeyFile: (String) -> Data?
    ) -> ServerDetailAuthDecision {
        let stored = form.storedAuth
        let passphrase: String? = form.sshKeyPassphrase.isEmpty ? nil : form.sshKeyPassphrase
        let passphraseChanged = form.passphraseEdited && !sameBytes(form.sshKeyPassphrase, stored.keyPassphrase)

        switch form.authChoice {
        case .none:
            return stored.method == .none ? .unchanged : .commit(.none)

        case .password:
            if !form.password.isEmpty {
                return .commit(.password(form.password))
            }
            if case .password = stored.method { return .unchanged }
            return .keepPrevious(.passwordMissing)

        case .sshKey:
            // A key imported or picked on this screen: commit it only if it opens with the
            // passphrase in the field now, and write both together.
            if form.keyPicked, let key = form.keyData {
                if case .keyData = stored.method, key == stored.keyData, sameBytes(form.sshKeyPassphrase, stored.keyPassphrase) {
                    return .unchanged
                }
                return keyOpens(key, passphrase)
                    ? .commit(.key(key, passphrase: passphrase)) : .keepPrevious(.keyDoesNotOpen)
            }
            switch stored.method {
            case .keyData:
                // The stored key, still shown: only a passphrase edit can change it.
                guard form.keyData == stored.keyData else { return .keepPrevious(.keyMissing) }
                guard passphraseChanged else { return .unchanged }
                guard let key = form.keyData else { return .keepPrevious(.keyMissing) }
                return keyOpens(key, passphrase)
                    ? .commit(.key(key, passphrase: passphrase)) : .keepPrevious(.keyDoesNotOpen)
            case .keyFile(let path):
                guard form.keyData == nil else { return .keepPrevious(.keyMissing) }
                guard passphraseChanged else { return .unchanged }
                guard let fileData = readKeyFile(path) else { return .keepPrevious(.keyFileUnreadable) }
                guard keyOpens(fileData, passphrase) else { return .keepPrevious(.keyDoesNotOpen) }
                return .commit(.keyFilePassphrase(path: path, passphrase: passphrase))
            case .password, .none:
                // Key chosen but no key picked.
                return .keepPrevious(.keyMissing)
            }
        }
    }

    /// Whether the sign-in part of the form differs from what is stored. Opens no key, so a screen can ask
    /// this while the user types.
    static func hasDraft(in form: ServerDetailFormState) -> Bool {
        let stored = form.storedAuth
        switch (form.authChoice, stored.method) {
        case (.none, .none):
            return false
        case (.password, .password):
            return !form.password.isEmpty
        case (.sshKey, .keyData), (.sshKey, .keyFile):
            return form.keyData != stored.keyData || !sameBytes(form.sshKeyPassphrase, stored.keyPassphrase)
        default:
            return true
        }
    }

    /// Secrets compare as the UTF-8 bytes the Keychain stores and the key's KDF reads: Swift
    /// String equality treats canonically equal text (precomposed "é" and "e" plus an accent) as equal.
    static func sameBytes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }
}

/// The editable state of the server detail screen, seeded from the saved server
/// and its stored credentials.
struct ServerDetailFormState {
    var workingServer: HostConfig
    /// The server as it was when the screen opened or last saved; the draft is compared with it, not with the row
    /// as saved now, which other writers change too.
    var openedServer: HostConfig
    var authChoice: ServerDraft.AuthChoice
    var password: String
    var keyData: Data?
    /// A key was imported or chosen from the library on this screen since it opened
    /// or since Key was last selected.
    var keyPicked: Bool
    var sshKeyPassphrase: String
    /// The user typed in the passphrase field since it was loaded or reset.
    var passphraseEdited: Bool
    var savedSudoPassword: String
    var shouldClearSavedSudoPassword: Bool
    var passwordlessSudo: Bool
    var portText: String
    var hasSavedPassword: Bool
    var hasSavedSudoPassword: Bool
    var storedAuth: ServerDetailStoredAuth

    init(
        workingServer: HostConfig,
        openedServer: HostConfig,
        authChoice: ServerDraft.AuthChoice,
        password: String = "",
        keyData: Data? = nil,
        keyPicked: Bool = false,
        sshKeyPassphrase: String = "",
        passphraseEdited: Bool = false,
        savedSudoPassword: String = "",
        shouldClearSavedSudoPassword: Bool = false,
        passwordlessSudo: Bool,
        portText: String,
        hasSavedPassword: Bool = false,
        hasSavedSudoPassword: Bool = false,
        storedAuth: ServerDetailStoredAuth
    ) {
        self.workingServer = workingServer
        self.openedServer = openedServer
        self.authChoice = authChoice
        self.password = password
        self.keyData = keyData
        self.keyPicked = keyPicked
        self.sshKeyPassphrase = sshKeyPassphrase
        self.passphraseEdited = passphraseEdited
        self.savedSudoPassword = savedSudoPassword
        self.shouldClearSavedSudoPassword = shouldClearSavedSudoPassword
        self.passwordlessSudo = passwordlessSudo
        self.portText = portText
        self.hasSavedPassword = hasSavedPassword
        self.hasSavedSudoPassword = hasSavedSudoPassword
        self.storedAuth = storedAuth
    }

    /// The state the detail screen opens with for a saved server.
    init(loading server: HostConfig, saved: ServerSavedCredentialState) {
        self.init(
            workingServer: server,
            openedServer: server,
            authChoice: .none,
            passwordlessSudo: server.passwordlessSudo,
            portText: "\(server.port)",
            hasSavedSudoPassword: saved.hasSavedSudoPassword,
            storedAuth: ServerDetailStoredAuth(server: server, saved: saved)
        )
        switch server.authMethod {
        case .password:
            authChoice = .password
            hasSavedPassword = saved.hasSavedPassword
        case .keyData:
            authChoice = .sshKey
            if let data = saved.keyData {
                keyData = data
                sshKeyPassphrase = saved.keyPassphrase
            }
        case .keyFile:
            authChoice = .sshKey
            sshKeyPassphrase = saved.keyPassphrase
        case .none:
            authChoice = .none
        }
    }
}

/// Decides what the server detail screen saves, and whether there is anything to save.
enum ServerDetailLeavePolicy {
    /// Whether the form holds changes that a save would write. Never for a deleted server or the demo server.
    static func hasUnsavedChanges(
        in form: ServerDetailFormState, savedServers: [HostConfig], isDemoMode: Bool, demoServerID: UUID
    ) -> Bool {
        let edited = form.workingServer
        let opened = form.openedServer
        guard savedServers.contains(where: { $0.id == edited.id }), !(isDemoMode && edited.id == demoServerID) else {
            return false
        }
        let editedTexts = [edited.displayName, edited.hostname, form.portText, edited.username]
        let openedTexts = [opened.displayName, opened.hostname, "\(opened.port)", opened.username]
        if editedTexts != openedTexts || normalizedTags(edited) != normalizedTags(opened) { return true }
        let editedGroup = ServerMetadataPolicy.normalizeGroup(edited.groupName)
        if editedGroup != ServerMetadataPolicy.normalizeGroup(opened.groupName) { return true }
        if form.passwordlessSudo != opened.passwordlessSudo { return true }
        if !form.passwordlessSudo, !form.savedSudoPassword.isEmpty || form.shouldClearSavedSudoPassword { return true }
        return ServerDetailAuthPolicy.hasDraft(in: form)
    }

    private static func normalizedTags(_ server: HostConfig) -> [String] {
        ServerMetadataPolicy.parseTags(ServerMetadataPolicy.joinedTags(server.tags))
    }

    /// The edit to save, or nil to save nothing.
    static func settingsEdit(
        for form: ServerDetailFormState,
        savedServers: [HostConfig],
        isDemoMode: Bool,
        demoServerID: UUID,
        keyOpens: (Data, String?) -> Bool,
        readKeyFile: (String) -> Data?
    ) -> ServerSettingsEdit? {
        // Deleted from this screen: nothing to save, and nothing may be written to the Keychain.
        guard let originalServer = savedServers.first(where: { $0.id == form.workingServer.id }) else {
            return nil
        }
        // The demo server is read-only in demo mode; Exit deletes it while it is still the fixture.
        if isDemoMode && form.workingServer.id == demoServerID {
            return nil
        }
        return ServerSettingsEdit(
            workingServer: form.workingServer,
            originalServer: originalServer,
            auth: ServerDetailAuthPolicy.decision(for: form, keyOpens: keyOpens, readKeyFile: readKeyFile),
            savedSudoPassword: form.savedSudoPassword,
            shouldClearSavedSudoPassword: form.shouldClearSavedSudoPassword,
            passwordlessSudo: form.passwordlessSudo,
            portText: form.portText
        )
    }
}

/// The Keychain IDs of connection tests that have not been cleaned up yet, never a secret. iOS can end the app
/// during a test, for example behind the trust prompt; nothing else knows these IDs, so the next launch reads
/// them here.
private enum PendingTestSecrets {
    private static let key = "com.nodex.pendingTestSecretIDs"

    static var ids: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    static func add(_ id: String) {
        UserDefaults.standard.set(ids + [id], forKey: key)
    }

    static func remove(_ id: String) {
        UserDefaults.standard.set(ids.filter { $0 != id }, forKey: key)
    }
}

struct ServerSetupCoordinator {
    private let credentials: any CredentialVault
    /// The Keychain's read status for one item (KeychainHelper.lookupStatus in the app).
    private let secretStatus: @Sendable (String) -> OSStatus

    init(
        credentials: any CredentialVault = AppCredentialStore.live,
        secretStatus: @escaping @Sendable (String) -> OSStatus = { KeychainHelper.lookupStatus(id: $0) }
    ) {
        self.credentials = credentials
        self.secretStatus = secretStatus
    }

    func validationIssue(for draft: ServerDraft, requireCredentials: Bool) -> String? {
        let host = draft.normalizedHost
        if host.isEmpty {
            return "Enter a host before continuing."
        }

        let username = draft.normalizedUsername
        if username.isEmpty {
            return "Enter an SSH username before continuing."
        }

        if requireCredentials {
            switch draft.authChoice {
            case .password where draft.password.isEmpty:
                return "Enter a password before testing the connection."
            case .sshKey where draft.keyData == nil:
                return "Select a private key before testing the connection."
            default:
                break
            }
        }

        return nil
    }

    func normalizedDraft(from draft: ServerDraft) -> ServerDraft {
        var copy = draft
        copy.normalizeConnectionFields()
        return copy
    }

    func prepareAuthenticationTest(from draft: ServerDraft) throws -> ServerSetupAuthenticationTest? {
        guard validationIssue(for: draft, requireCredentials: true) == nil else { return nil }

        let tempID = UUID().uuidString
        // Noted before the first write, so no interruption leaves a secret that nothing knows about.
        PendingTestSecrets.add(tempID)
        do {
            switch draft.authChoice {
            case .password:
                try credentials.saveString(draft.password, id: tempID)
            case .sshKey:
                guard let data = draft.keyData else {
                    throw ServerSetupError.validation("Select a private key before testing the connection.")
                }
                try credentials.saveData(data, id: tempID)
                try credentials.savePassphrase(normalizedPassphrase(draft.sshKeyPassphrase), companionFor: tempID)
            case .none:
                break
            }
        } catch {
            deleteTestSecrets(id: tempID)
            throw error
        }

        let config = HostConfig(
            id: UUID(),
            displayName: draft.normalizedServerName,
            hostname: draft.normalizedHost,
            port: ServerInputNormalizer.clampedPort(draft.port),
            username: draft.normalizedUsername,
            authMethod: authMethod(for: draft.authChoice, secretID: tempID),
            pollIntervalSeconds: 10,
            alertLookbackMinutes: 60,
            distro: draft.distro
        )
        return ServerSetupAuthenticationTest(config: config, temporarySecretID: tempID)
    }

    func clearTemporaryCredentials(_ test: ServerSetupAuthenticationTest?) {
        guard let test else { return }
        deleteTestSecrets(id: test.temporarySecretID)
    }

    /// Call at launch: removes the credentials of a connection test that the app did not live to clean up.
    func removeInterruptedTestCredentials() {
        for id in PendingTestSecrets.ids {
            deleteTestSecrets(id: id)
        }
    }

    /// The ID stays noted until both items are known to be gone.
    private func deleteTestSecrets(id: String) {
        clearAuthSecret(id: id)
        let items = [id, KeychainID.passphraseCompanion(for: id)]
        if items.allSatisfy({ secretStatus($0) == errSecItemNotFound }) {
            PendingTestSecrets.remove(id)
        }
    }

    /// Removes the credentials `submit` wrote for a server whose row could not be saved.
    func discardCredentials(of server: HostConfig) {
        credentials.clearServerSecrets(
            serverID: server.id,
            authSecretID: server.authMethod.keychainSecretID,
            sudoSecretID: server.sudoKeychainID
        )
    }

    func submit(
        draft rawDraft: ServerDraft,
        testedCapabilities rawCapabilities: ServerCapabilities?,
        testedFor testedIdentity: ServerSetupTestIdentity? = nil,
        testPassed: Bool
    ) throws -> ServerSetupResult {
        let draft = normalizedDraft(from: rawDraft)
        // A result tested against another host, port, user or credential says nothing about this server.
        let isTested = testedIdentity == ServerSetupTestIdentity(draft: draft)
        let testedCapabilities = isTested ? rawCapabilities : nil

        if let issue = validationIssue(for: draft, requireCredentials: false) {
            throw ServerSetupError.validation(issue)
        }

        if draft.authChoice == .password && draft.password.isEmpty {
            throw ServerSetupError.validation(
                "Test the connection first, or choose “Later” to save the server without credentials."
            )
        }

        if draft.authChoice == .sshKey && draft.keyData == nil {
            throw ServerSetupError.validation("Select a private key before continuing.")
        }

        let serverID = UUID()
        let credentialResult = try saveCredentials(
            serverID: serverID,
            authChoice: draft.authChoice,
            password: draft.password,
            keyData: draft.keyData,
            passphrase: normalizedPassphrase(draft.sshKeyPassphrase),
            sudoPassword: draft.sudoPassword
        )

        let tmuxEnabled = draft.tmuxEnabled && (testedCapabilities?.tmuxWorks ?? true)
        let hostConfig = HostConfig(
            id: serverID,
            displayName: draft.normalizedServerName,
            hostname: draft.normalizedHost,
            port: ServerInputNormalizer.clampedPort(draft.port),
            username: draft.normalizedUsername,
            authMethod: credentialResult.authMethod,
            sudoKeychainID: credentialResult.sudoKeychainID,
            passwordlessSudo: testedCapabilities?.passwordlessSudo ?? false,
            pollIntervalSeconds: 10,
            alertLookbackMinutes: 60,
            distro: isTested ? draft.distro : ServerDraft.prefilled().distro,
            capabilities: testedCapabilities,
            tmuxEnabled: tmuxEnabled,
            tmuxSessionName: draft.tmuxEnabled ? TmuxWorkspacePolicy.defaultSessionName(for: serverID) : nil
        )
        return ServerSetupResult(server: hostConfig, shouldConnect: draft.authChoice != .none && testPassed && isTested)
    }

    /// For a new server: either every credential is stored, or none is left behind.
    func saveCredentials(
        serverID: UUID,
        authChoice: ServerDraft.AuthChoice,
        password: String,
        keyData: Data?,
        passphrase: String?,
        sudoPassword: String?
    ) throws -> ServerSetupCredentialResult {
        do {
            let authMethod = try saveAuthCredential(
                serverID: serverID,
                authChoice: authChoice,
                password: password,
                keyData: keyData,
                passphrase: passphrase
            )
            let sudoID = try saveSudoPassword(sudoPassword, serverID: serverID)
            return ServerSetupCredentialResult(
                authMethod: authMethod,
                authKeychainID: authMethod.keychainSecretID,
                sudoKeychainID: sudoID
            )
        } catch {
            credentials.clearServerSecrets(serverID: serverID, authSecretID: nil, sudoSecretID: nil)
            throw error
        }
    }

    @discardableResult
    func saveAuthCredential(
        serverID: UUID,
        authChoice: ServerDraft.AuthChoice,
        password: String,
        keyData: Data?,
        passphrase: String?
    ) throws -> AuthMethod {
        switch authChoice {
        case .password:
            let id = try credentials.saveAuthPassword(password, serverID: serverID)
            return .password(keychainID: id)
        case .sshKey:
            guard let keyData else { return .none }
            let id = try credentials.saveAuthKeyData(
                keyData,
                passphrase: passphrase,
                serverID: serverID
            )
            return .keyData(keychainID: id)
        case .none:
            return .none
        }
    }

    func saveSudoPassword(_ password: String?, serverID: UUID) throws -> String? {
        try credentials.saveSudoPassword(password, serverID: serverID)
    }

    func saveString(_ value: String, id: String) throws {
        try credentials.saveString(value, id: id)
    }

    func deleteSecret(id: String?) {
        guard let id else { return }
        credentials.deleteSecret(id: id)
    }

    func clearAuthSecret(id: String?) {
        credentials.clearAuthSecret(id: id)
    }

    func savedCredentialState(for server: HostConfig) -> ServerSavedCredentialState {
        var hasSavedPassword = false
        var keyData: Data?
        var keyPassphrase = ""

        switch server.authMethod {
        case .password(let id):
            hasSavedPassword = credentials.hasSecret(id: id)
        case .keyData(let id):
            keyData = credentials.readData(id: id)
            keyPassphrase = credentials.readString(id: KeychainID.passphraseCompanion(for: id)) ?? ""
        case .keyFile:
            keyPassphrase = credentials.readString(id: KeychainID.authPassphrase(for: server.id)) ?? ""
        case .none:
            break
        }

        return ServerSavedCredentialState(
            hasSavedPassword: hasSavedPassword,
            hasSavedSudoPassword: credentials.hasSecret(id: server.sudoKeychainID),
            keyData: keyData,
            keyPassphrase: keyPassphrase
        )
    }

    /// Saves an edit from the server detail screen. Returns nil, writing nothing,
    /// when the server is no longer saved (for example it was deleted from that screen).
    func saveSettingsEdit(_ edit: ServerSettingsEdit) -> ServerSettingsSaveResult? {
        guard let originalServer = edit.originalServer else { return nil }
        var updated = edit.workingServer
        var hasSavedPassword = false
        // Sudo, like auth, starts from the reference the saved row records.
        let storedSudoID = originalServer.sudoKeychainID
        var hasSavedSudoPassword = credentials.hasSecret(id: storedSudoID)
        var shouldClearSavedSudoPassword = edit.shouldClearSavedSudoPassword
        var sudoOverwrite: String?

        // The screen splits "admin@example.com:2222" when the host field loses focus; saving before that
        // must not lose the port and the name.
        let typedAddress = ServerInputNormalizer.connectionComponents(from: updated.hostname)
        let sanitizedPort = ServerInputNormalizer.sanitizedPort(
            from: typedAddress.port.map { "\($0)" } ?? edit.portText,
            fallback: originalServer.port
        )
        updated.port = sanitizedPort.port

        let normalizedHost = typedAddress.host
        updated.hostname = normalizedHost.isEmpty
            ? ServerInputNormalizer.host(originalServer.hostname)
            : normalizedHost

        let normalizedUsername = ServerInputNormalizer.username(typedAddress.username ?? updated.username)
        updated.username = normalizedUsername.isEmpty
            ? ServerInputNormalizer.username(originalServer.username)
            : normalizedUsername

        updated.displayName = ServerInputNormalizer.displayName(
            updated.displayName,
            fallbackHost: updated.hostname
        )
        updated.groupName = ServerMetadataPolicy.normalizeGroup(updated.groupName)
        updated.tags = ServerMetadataPolicy.parseTags(ServerMetadataPolicy.joinedTags(updated.tags))

        // One auth decision, applied whole: anything but a commit that reached the Keychain
        // keeps the stored auth method and its secrets exactly as they were.
        let holdsNewSecret = changesSecret(edit.auth, of: originalServer)
        let auth = applyAuthDecision(edit.auth, to: originalServer)
        var problems: [ServerCredentialProblem] = []
        switch edit.auth {
        case .unchanged: break
        case .keepPrevious(let problem): problems.append(problem)
        case .commit: if !auth.committed { problems.append(.credentialWriteFailed) }
        }
        updated.authMethod = auth.method
        var retiredItemIDs = auth.retiredItemIDs
        var newItemIDs = auth.newItemIDs
        if case .password(let id) = updated.authMethod {
            hasSavedPassword = credentials.hasSecret(id: id)
        }

        let stableSudoID = KeychainID.sudo(for: originalServer.id)
        updated.sudoKeychainID = storedSudoID
        if edit.passwordlessSudo {
            // No password is needed: the stored one goes, and one typed before the switch was turned on is not kept.
            if let storedSudoID {
                retiredItemIDs.append(storedSudoID)
            }
            updated.sudoKeychainID = nil
            hasSavedSudoPassword = false
            shouldClearSavedSudoPassword = false
        } else if !edit.savedSudoPassword.isEmpty {
            // A replacement. If its write fails the old password and its reference stay; a pending
            // "Clear saved password" applies only when the field is left empty, never as a fallback.
            if storedSudoID == stableSudoID {
                // The saved row reads this item: it is overwritten only after the row is saved.
                sudoOverwrite = edit.savedSudoPassword
            } else if (try? saveSudoPassword(edit.savedSudoPassword, serverID: originalServer.id)) != nil {
                newItemIDs.append(stableSudoID)
                if let storedSudoID {
                    retiredItemIDs.append(storedSudoID)
                }
                updated.sudoKeychainID = stableSudoID
                hasSavedSudoPassword = true
                shouldClearSavedSudoPassword = false
            } else {
                problems.append(.sudoWriteFailed)
            }
        } else if shouldClearSavedSudoPassword {
            if let storedSudoID {
                retiredItemIDs.append(storedSudoID)
            }
            updated.sudoKeychainID = nil
            hasSavedSudoPassword = false
            shouldClearSavedSudoPassword = false
        } else if let storedSudoID, storedSudoID != stableSudoID,
            let stored = credentials.readData(id: storedSudoID),
            (try? credentials.saveData(stored, id: stableSudoID)) != nil {
            // Copied, not moved: the saved row reads the old item until the row is saved.
            newItemIDs.append(stableSudoID)
            retiredItemIDs.append(storedSudoID)
            updated.sudoKeychainID = stableSudoID
            hasSavedSudoPassword = true
        }

        updated.passwordlessSudo = edit.passwordlessSudo

        let portText = sanitizedPort.text.isEmpty ? "\(sanitizedPort.port)" : sanitizedPort.text
        return ServerSettingsSaveResult(
            server: updated,
            portText: portText,
            hasSavedPassword: hasSavedPassword,
            hasSavedSudoPassword: hasSavedSudoPassword,
            shouldClearSavedSudoPassword: shouldClearSavedSudoPassword,
            committedAuth: auth.committed,
            secretChanged: auth.committed && holdsNewSecret,
            sudoChanged: edit.passwordlessSudo != originalServer.passwordlessSudo
                || !edit.savedSudoPassword.isEmpty || edit.shouldClearSavedSudoPassword,
            problems: problems,
            retiredItemIDs: retiredItemIDs,
            newItemIDs: newItemIDs,
            sudoOverwrite: sudoOverwrite,
            keyFilePassphraseOverwrite: auth.keyFilePassphrase
        )
    }

    /// Call after saving a settings result's server. When the row could not be saved, deletes only the
    /// items written for it and returns nil: the old credentials stay exactly as the saved row records
    /// them and the draft stays for a retry. Otherwise deletes the items the saved row no longer
    /// references, then writes a pending sudo password and key-file passphrase over the items the row
    /// reads, and returns the result to show; a write that fails keeps the old secret and its draft.
    @discardableResult
    func finishSettingsSave(_ result: ServerSettingsSaveResult, rowSaved: Bool) -> ServerSettingsSaveResult? {
        guard rowSaved else {
            for id in result.newItemIDs { deleteSecret(id: id) }
            return nil
        }
        for id in result.retiredItemIDs { deleteSecret(id: id) }
        var finished = result
        finished.sudoOverwrite = nil
        finished.keyFilePassphraseOverwrite = nil
        if let passphrase = result.keyFilePassphraseOverwrite {
            if (try? credentials.saveString(passphrase, id: KeychainID.authPassphrase(for: result.server.id))) == nil {
                finished.committedAuth = false
                finished.problems.append(.credentialWriteFailed)
            }
            deleteSecret(id: trialPassphraseID(for: result.server.id))
        }
        if let password = result.sudoOverwrite {
            if (try? saveSudoPassword(password, serverID: result.server.id)) != nil {
                finished.hasSavedSudoPassword = true
                finished.shouldClearSavedSudoPassword = false
            } else {
                finished.problems.append(.sudoWriteFailed)
            }
        }
        return finished
    }

    /// Whether a commit brings another secret than the one stored. The same password typed again only moves to the
    /// other Keychain slot; a key is committed only when it or its passphrase differs from the stored one.
    private func changesSecret(_ decision: ServerDetailAuthDecision, of server: HostConfig) -> Bool {
        switch decision {
        case .unchanged, .keepPrevious:
            return false
        case .commit(.password(let password)):
            guard case .password(let id) = server.authMethod else { return true }
            return credentials.readData(id: id) != Data(password.utf8)
        case .commit:
            return true
        }
    }

    /// One auth decision applied to the Keychain: the auth method to save, whether a commit reached
    /// the Keychain, the items it wrote and the old items to delete once the row stops referencing them.
    /// A new key-file passphrase waits here: the saved row reads its one item (finishSettingsSave writes it).
    private struct AuthOutcome {
        var method: AuthMethod
        var committed = false
        var newItemIDs: [String] = []
        var retiredItemIDs: [String] = []
        var keyFilePassphrase: String?
    }

    /// Applies one auth decision for `server`. A failed commit changes nothing; no item the saved
    /// row references is deleted here.
    private func applyAuthDecision(_ decision: ServerDetailAuthDecision, to server: HostConfig) -> AuthOutcome {
        let keyFilePassphraseID = KeychainID.authPassphrase(for: server.id)
        let kept = AuthOutcome(method: server.authMethod)

        switch decision {
        case .unchanged, .keepPrevious:
            return kept
        case .commit(.password(let password)):
            return commitAuthSecret(Data(password.utf8), passphrase: nil, replacing: server) { .password(keychainID: $0) } ?? kept
        case .commit(.key(let keyData, let passphrase)):
            return commitAuthSecret(keyData, passphrase: passphrase.map { Data($0.utf8) }, replacing: server) {
                .keyData(keychainID: $0)
            } ?? kept
        case .commit(.keyFilePassphrase(let path, let passphrase)):
            // One item, which the saved row reads: replaced or deleted only after the row is saved.
            guard allStatusesKnown([keyFilePassphraseID]) else { return kept }
            guard let passphrase else {
                return AuthOutcome(method: .keyFile(path), committed: true, retiredItemIDs: [keyFilePassphraseID])
            }
            // Written to an unused item first. A Keychain that refuses it is known before the row is saved, so a new
            // address does not connect by itself with the old passphrase (D147).
            let trialID = trialPassphraseID(for: server.id)
            guard (try? credentials.saveString(passphrase, id: trialID)) != nil else { return kept }
            return AuthOutcome(
                method: .keyFile(path), committed: true, newItemIDs: [trialID], keyFilePassphrase: passphrase)
        case .commit(.none):
            return AuthOutcome(method: .none, committed: true, retiredItemIDs: authItemIDs(of: server) + [keyFilePassphraseID])
        }
    }

    /// Writes a new auth secret and its passphrase companion to items the server's current
    /// credential does not use, so no failed write or rollback can touch the credential the row
    /// still records. After every write succeeded, returns the new method with the old credential's
    /// items to retire once the row is saved; nil, with nothing changed, otherwise.
    /// Nothing is written unless every item involved reads as present or not found (a locked
    /// device answers neither).
    private func commitAuthSecret(
        _ secret: Data, passphrase: Data?, replacing server: HostConfig, as method: (String) -> AuthMethod
    ) -> AuthOutcome? {
        let stableID = KeychainID.auth(for: server.id)
        let oldItems = authItemIDs(of: server)
        let targetID = oldItems.contains(stableID) || oldItems.contains(KeychainID.passphraseCompanion(for: stableID))
            ? Self.alternateAuthID(for: server.id)
            : stableID
        let targetPassphraseID = KeychainID.passphraseCompanion(for: targetID)
        guard allStatusesKnown([targetID, targetPassphraseID] + oldItems) else { return nil }
        do {
            try credentials.saveData(secret, id: targetID)
            if let passphrase {
                try credentials.saveData(passphrase, id: targetPassphraseID)
            } else {
                deleteSecret(id: targetPassphraseID)
            }
        } catch {
            clearAuthSecret(id: targetID)
            return nil
        }
        return AuthOutcome(
            method: method(targetID), committed: true, newItemIDs: [targetID, targetPassphraseID],
            retiredItemIDs: oldItems.filter { $0 != targetID && $0 != targetPassphraseID }
        )
    }

    /// The second auth slot a server alternates to when its stable one is in use. Loading leaves a
    /// row on either slot where it is (ServerPersistenceStore.normalizeKeychainIDsIfNeeded).
    static func alternateAuthID(for serverID: UUID) -> String {
        CredentialIdentifiers.alternateAuth(for: serverID)
    }

    /// The passphrase of the slot that a server with a key file never uses.
    private func trialPassphraseID(for serverID: UUID) -> String {
        KeychainID.passphraseCompanion(for: Self.alternateAuthID(for: serverID))
    }

    /// The Keychain items the server's current auth credential reads.
    private func authItemIDs(of server: HostConfig) -> [String] {
        switch server.authMethod {
        case .password(let id), .keyData(let id):
            return [id, KeychainID.passphraseCompanion(for: id)]
        case .keyFile:
            return [KeychainID.authPassphrase(for: server.id)]
        case .none:
            return []
        }
    }

    private func allStatusesKnown(_ ids: [String]) -> Bool {
        ids.allSatisfy { [errSecSuccess, errSecItemNotFound].contains(secretStatus($0)) }
    }

    private func normalizedPassphrase(_ raw: String) -> String? {
        raw.isEmpty ? nil : raw
    }

    private func authMethod(for authChoice: ServerDraft.AuthChoice, secretID: String) -> AuthMethod {
        switch authChoice {
        case .password:
            return .password(keychainID: secretID)
        case .sshKey:
            return .keyData(keychainID: secretID)
        case .none:
            return .none
        }
    }
}

enum ServerSetupError: LocalizedError {
    case validation(String)

    var errorDescription: String? {
        switch self {
        case .validation(let message):
            return message
        }
    }
}
