import Foundation
import NodexCore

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

struct ServerSetupCredentialResult {
    let authMethod: AuthMethod
    let authKeychainID: String?
    let sudoKeychainID: String?
}

struct ServerSetupAuthenticationTest {
    let config: HostConfig
    let temporarySecretID: String

    var passphraseSecretID: String {
        KeychainID.passphraseCompanion(for: temporarySecretID)
    }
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
    var authChoice: ServerDraft.AuthChoice
    var password: String
    var keyData: Data?
    var sshKeyPassphrase: String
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
}

/// The editable state of the server detail screen, seeded from the saved server
/// and its stored credentials.
struct ServerDetailFormState {
    var workingServer: HostConfig
    var authChoice: ServerDraft.AuthChoice
    var password: String
    var keyData: Data?
    /// An encrypted key was imported and its passphrase has not been confirmed yet.
    var keyAwaitingPassphrase: Bool
    var sshKeyPassphrase: String
    var savedSudoPassword: String
    var shouldClearSavedSudoPassword: Bool
    var passwordlessSudo: Bool
    var portText: String
    var hasSavedPassword: Bool
    var hasSavedSudoPassword: Bool

    init(
        workingServer: HostConfig,
        authChoice: ServerDraft.AuthChoice,
        password: String = "",
        keyData: Data? = nil,
        keyAwaitingPassphrase: Bool = false,
        sshKeyPassphrase: String = "",
        savedSudoPassword: String = "",
        shouldClearSavedSudoPassword: Bool = false,
        passwordlessSudo: Bool,
        portText: String,
        hasSavedPassword: Bool = false,
        hasSavedSudoPassword: Bool = false
    ) {
        self.workingServer = workingServer
        self.authChoice = authChoice
        self.password = password
        self.keyData = keyData
        self.keyAwaitingPassphrase = keyAwaitingPassphrase
        self.sshKeyPassphrase = sshKeyPassphrase
        self.savedSudoPassword = savedSudoPassword
        self.shouldClearSavedSudoPassword = shouldClearSavedSudoPassword
        self.passwordlessSudo = passwordlessSudo
        self.portText = portText
        self.hasSavedPassword = hasSavedPassword
        self.hasSavedSudoPassword = hasSavedSudoPassword
    }

    /// The state the detail screen opens with for a saved server.
    init(loading server: HostConfig, saved: ServerSavedCredentialState) {
        self.init(
            workingServer: server,
            authChoice: .none,
            passwordlessSudo: server.passwordlessSudo,
            portText: "\(server.port)",
            hasSavedSudoPassword: saved.hasSavedSudoPassword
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
            // Shown so that leaving the screen untouched saves the same passphrase back.
            sshKeyPassphrase = saved.keyPassphrase
        case .none:
            authChoice = .none
        }
    }
}

/// Decides what the server detail screen saves when the user leaves it.
enum ServerDetailLeavePolicy {
    /// The edit to save, or nil to save nothing.
    static func settingsEdit(
        for form: ServerDetailFormState,
        savedServers: [HostConfig],
        isDemoMode: Bool,
        demoServerID: UUID
    ) -> ServerSettingsEdit? {
        // Deleted from this screen: nothing to save, and nothing may be written to the Keychain.
        guard let originalServer = savedServers.first(where: { $0.id == form.workingServer.id }) else {
            return nil
        }
        // The demo server is read-only in demo mode; Exit deletes it with whatever it holds.
        if isDemoMode && form.workingServer.id == demoServerID {
            return nil
        }
        return ServerSettingsEdit(
            workingServer: form.workingServer,
            originalServer: originalServer,
            authChoice: form.authChoice,
            password: form.password,
            // An encrypted key whose passphrase was never given is an unfinished change:
            // save as if no key had been picked, which keeps the saved credential.
            keyData: form.keyAwaitingPassphrase ? nil : form.keyData,
            sshKeyPassphrase: form.sshKeyPassphrase,
            savedSudoPassword: form.savedSudoPassword,
            shouldClearSavedSudoPassword: form.shouldClearSavedSudoPassword,
            passwordlessSudo: form.passwordlessSudo,
            portText: form.portText
        )
    }
}

struct ServerSetupCoordinator {
    private let credentials: any CredentialVault

    init(credentials: any CredentialVault = AppCredentialStore.live) {
        self.credentials = credentials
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
        switch draft.authChoice {
        case .password:
            try credentials.saveString(draft.password, id: tempID)
        case .sshKey:
            guard let data = draft.keyData else { return nil }
            try credentials.saveData(data, id: tempID)
            try credentials.savePassphrase(normalizedPassphrase(draft.sshKeyPassphrase), companionFor: tempID)
        case .none:
            break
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
        deleteSecret(id: test.temporarySecretID)
        deleteSecret(id: test.passphraseSecretID)
    }

    func submit(
        draft rawDraft: ServerDraft,
        testedCapabilities: ServerCapabilities?,
        testPassed: Bool
    ) throws -> ServerSetupResult {
        let draft = normalizedDraft(from: rawDraft)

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
            distro: draft.distro,
            capabilities: testedCapabilities,
            tmuxEnabled: tmuxEnabled,
            tmuxSessionName: draft.tmuxEnabled ? TmuxWorkspacePolicy.defaultSessionName(for: serverID) : nil
        )
        return ServerSetupResult(server: hostConfig, shouldConnect: draft.authChoice != .none && testPassed)
    }

    func saveCredentials(
        serverID: UUID,
        authChoice: ServerDraft.AuthChoice,
        password: String,
        keyData: Data?,
        passphrase: String?,
        sudoPassword: String?
    ) throws -> ServerSetupCredentialResult {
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

    func migrateSecret(from oldID: String, to newID: String) throws -> String {
        try credentials.migrateSecret(from: oldID, to: newID)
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
        let stableAuthID = KeychainID.auth(for: edit.workingServer.id)
        var hasSavedPassword = false
        var hasSavedSudoPassword = credentials.hasSecret(id: edit.workingServer.sudoKeychainID)
        var shouldClearSavedSudoPassword = edit.shouldClearSavedSudoPassword

        let sanitizedPort = ServerInputNormalizer.sanitizedPort(
            from: edit.portText,
            fallback: originalServer.port
        )
        updated.port = sanitizedPort.port

        let normalizedHost = ServerInputNormalizer.host(updated.hostname)
        updated.hostname = normalizedHost.isEmpty
            ? ServerInputNormalizer.host(originalServer.hostname)
            : normalizedHost

        let normalizedUsername = ServerInputNormalizer.username(updated.username)
        updated.username = normalizedUsername.isEmpty
            ? ServerInputNormalizer.username(originalServer.username)
            : normalizedUsername

        updated.displayName = ServerInputNormalizer.displayName(
            updated.displayName,
            fallbackHost: updated.hostname
        )
        updated.groupName = ServerMetadataPolicy.normalizeGroup(updated.groupName)
        updated.tags = ServerMetadataPolicy.parseTags(ServerMetadataPolicy.joinedTags(updated.tags))

        let previousAuthID = authSecretID(in: edit.workingServer.authMethod)
        switch edit.authChoice {
        case .password:
            if !edit.password.isEmpty {
                _ = try? saveAuthCredential(
                    serverID: edit.workingServer.id,
                    authChoice: .password,
                    password: edit.password,
                    keyData: nil,
                    passphrase: nil
                )
                updated.authMethod = .password(keychainID: stableAuthID)
                hasSavedPassword = true
                clearPreviousAuthSecret(previousAuthID, stableID: stableAuthID)
            } else if case .password(let existingID) = edit.workingServer.authMethod {
                let migrated = migrateSecretIfPossible(from: existingID, to: stableAuthID)
                updated.authMethod = .password(keychainID: migrated)
                hasSavedPassword = credentials.hasSecret(id: migrated)
            }
        case .sshKey:
            if let keyData = edit.keyData {
                _ = try? saveAuthCredential(
                    serverID: edit.workingServer.id,
                    authChoice: .sshKey,
                    password: "",
                    keyData: keyData,
                    passphrase: normalizedPassphrase(edit.sshKeyPassphrase)
                )
                updated.authMethod = .keyData(keychainID: stableAuthID)
                clearPreviousAuthSecret(previousAuthID, stableID: stableAuthID)
                hasSavedPassword = false
            } else if case .keyData(let existingID) = edit.workingServer.authMethod {
                let migrated = migrateSecretIfPossible(from: existingID, to: stableAuthID)
                updated.authMethod = .keyData(keychainID: migrated)
            } else if case .keyFile(let existingPath) = edit.workingServer.authMethod {
                let trimmedPath = existingPath.trimmingCharacters(in: .whitespacesAndNewlines)
                if let passphrase = normalizedPassphrase(edit.sshKeyPassphrase) {
                    try? saveString(passphrase, id: KeychainID.authPassphrase(for: edit.workingServer.id))
                } else {
                    deleteSecret(id: KeychainID.authPassphrase(for: edit.workingServer.id))
                }
                updated.authMethod = trimmedPath.isEmpty ? .none : .keyFile(trimmedPath)
            } else if case .password(let existingID) = edit.workingServer.authMethod {
                // Key chosen but no key picked: an unfinished change keeps the saved password.
                let migrated = migrateSecretIfPossible(from: existingID, to: stableAuthID)
                updated.authMethod = .password(keychainID: migrated)
                hasSavedPassword = credentials.hasSecret(id: migrated)
            } else {
                updated.authMethod = .none
            }
        case .none:
            clearAuthSecret(id: previousAuthID)
            deleteSecret(id: KeychainID.passphraseCompanion(for: stableAuthID))
            updated.authMethod = .none
            hasSavedPassword = false
        }

        let stableSudoID = KeychainID.sudo(for: edit.workingServer.id)
        if !edit.savedSudoPassword.isEmpty {
            _ = try? saveSudoPassword(edit.savedSudoPassword, serverID: edit.workingServer.id)
            if let existingID = edit.workingServer.sudoKeychainID, existingID != stableSudoID {
                deleteSecret(id: existingID)
            }
            updated.sudoKeychainID = stableSudoID
            hasSavedSudoPassword = true
            shouldClearSavedSudoPassword = false
        } else if shouldClearSavedSudoPassword {
            if let existingID = edit.workingServer.sudoKeychainID {
                deleteSecret(id: existingID)
            }
            updated.sudoKeychainID = nil
            hasSavedSudoPassword = false
            shouldClearSavedSudoPassword = false
        } else if let existingID = edit.workingServer.sudoKeychainID, existingID != stableSudoID {
            let migrated = migrateSecretIfPossible(from: existingID, to: stableSudoID)
            updated.sudoKeychainID = migrated
            hasSavedSudoPassword = credentials.hasSecret(id: migrated)
        }

        updated.passwordlessSudo = edit.passwordlessSudo
        if edit.passwordlessSudo {
            if let existingID = edit.workingServer.sudoKeychainID {
                deleteSecret(id: existingID)
            }
            updated.sudoKeychainID = nil
            hasSavedSudoPassword = false
        }

        let portText = sanitizedPort.text.isEmpty ? "\(sanitizedPort.port)" : sanitizedPort.text
        return ServerSettingsSaveResult(
            server: updated,
            portText: portText,
            hasSavedPassword: hasSavedPassword,
            hasSavedSudoPassword: hasSavedSudoPassword,
            shouldClearSavedSudoPassword: shouldClearSavedSudoPassword
        )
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

    private func authSecretID(in authMethod: AuthMethod) -> String? {
        switch authMethod {
        case .password(let id), .keyData(let id):
            return id
        case .keyFile, .none:
            return nil
        }
    }

    private func clearPreviousAuthSecret(_ previousID: String?, stableID: String) {
        guard let previousID, previousID != stableID else { return }
        clearAuthSecret(id: previousID)
    }

    private func migrateSecretIfPossible(from oldID: String, to newID: String) -> String {
        do {
            return try migrateSecret(from: oldID, to: newID)
        } catch {
            return oldID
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
