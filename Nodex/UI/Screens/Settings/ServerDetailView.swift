import Foundation
import SwiftUI
import UniformTypeIdentifiers
import os

struct ServerDetailView: View {
    private let settings: SettingsState
    @Environment(\.dismiss) private var dismiss
    @State private var workingServer: HostConfig
    @State private var authChoice: ServerDraft.AuthChoice
    @State private var password: String = ""
    @State private var keyData: Data?
    @State private var sshKeyPassphrase: String = ""
    @State private var keyImportError: String?
    @State private var showingPicker = false
    @State private var showKeyLibraryPicker = false
    @State private var showPowerActionAlert = false
    @State private var selectedPowerAction: ServerPowerAction?
    @State private var sudoPassword = ""
    @State private var savedSudoPassword: String = ""  // For persisting to Keychain
    @State private var shouldClearSavedSudoPassword = false
    @State private var powerActionResult: String?
    @State private var isPowerActionInProgress = false
    @State private var portText: String = ""
    @State private var showDeleteConfirmation = false
    @State private var hasSavedPassword: Bool
    @State private var hasSavedSudoPassword: Bool
    @State private var passwordlessSudo: Bool

    private enum Field: Hashable { case port }
    @FocusState private var focusedField: Field?

    private var isDemoServer: Bool {
        settings.isDemoMode && workingServer.id == settings.demoServerID
    }

    init(server: HostConfig, settings: SettingsState) {
        self.settings = settings
        _workingServer = State(initialValue: server)
        _portText = State(initialValue: "\(server.port)")
        var initialHasSavedPassword = false
        var initialHasSavedSudoPassword = false

        switch server.authMethod {
        case .password(let id):
            _authChoice = State(initialValue: .password)
            initialHasSavedPassword = KeychainHelper.read(id: id) != nil
        case .keyData(let id):
            _authChoice = State(initialValue: .sshKey)
            if let data = KeychainHelper.read(id: id) {
                _keyData = State(initialValue: data)
                _sshKeyPassphrase = State(
                    initialValue: KeychainHelper.readString(
                        id: KeychainID.passphraseCompanion(for: id)
                    ) ?? ""
                )
            }
        case .keyFile:
            _authChoice = State(initialValue: .sshKey)
            _keyData = State(initialValue: nil)
        case .none:
            _authChoice = State(initialValue: .none)
        }

        if let sudoID = server.sudoKeychainID, KeychainHelper.read(id: sudoID) != nil {
            initialHasSavedSudoPassword = true
        }

        _hasSavedPassword = State(initialValue: initialHasSavedPassword)
        _hasSavedSudoPassword = State(initialValue: initialHasSavedSudoPassword)
        _passwordlessSudo = State(initialValue: server.passwordlessSudo)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(DS.textTertiary)
            .tracking(0.5)
            .padding(.horizontal, DS.screenPadding)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        ScreenScaffold {
            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                sectionHeader("Host")
                Card {
                    CardRow(
                        title: "Display name",
                        action: nil
                    )
                    .overlay(alignment: .trailing) {
                        TextField("", text: $workingServer.displayName)
                            .textFieldStyle(.plain)
                            .foregroundStyle(DS.textSecondary)
                            .multilineTextAlignment(.trailing)
                            .padding(.trailing, DS.rowHorizontalPadding)
                    }
                    CardDivider()
                    CardRow(title: "Host")
                        .overlay(alignment: .trailing) {
                            TextField("", text: $workingServer.hostname)
#if os(iOS)
                                .textInputAutocapitalization(.never)
#endif
                                .textContentType(.none)
                                .textFieldStyle(.plain)
                                .foregroundStyle(DS.textSecondary)
                                .multilineTextAlignment(.trailing)
                                .padding(.trailing, DS.rowHorizontalPadding)
                                .onChange(of: workingServer.hostname) { oldValue, newValue in
                                    let normalizedHost = ServerInputNormalizer.host(newValue)
                                    if normalizedHost != newValue {
                                        workingServer.hostname = normalizedHost
                                    }
                                    let previousHost = ServerInputNormalizer.host(oldValue)
                                    if workingServer.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                        || workingServer.displayName == oldValue
                                        || workingServer.displayName == previousHost
                                    {
                                        workingServer.displayName = normalizedHost
                                    }
                                }
                        }
                    CardDivider()
                    CardRow(title: "Port")
                        .overlay(alignment: .trailing) {
                            TextField("", text: $portText)
                                .focused($focusedField, equals: .port)
                                .keyboardType(.numberPad)
                                .textContentType(.none)
                                .textFieldStyle(.plain)
                                .foregroundStyle(DS.textSecondary)
                                .multilineTextAlignment(.trailing)
                                .padding(.trailing, DS.rowHorizontalPadding)
                                .onChange(of: portText) { _, newValue in
                                    let sanitized = ServerInputNormalizer.sanitizedPort(
                                        from: newValue,
                                        fallback: workingServer.port
                                    )
                                    workingServer.port = sanitized.port
                                    if portText != sanitized.text {
                                        portText = sanitized.text
                                    }
                                }
                        }
                    CardDivider()
                    CardRow(
                        title: "Distribution",
                        value: workingServer.distro.displayName,
                        accessory: {
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(DS.textSecondary)
                        }
                    )
                    .overlay {
                        Picker("", selection: $workingServer.distro) {
                            ForEach(DistroFamily.allCases) { distro in
                                Text(distro.displayName).tag(distro)
                            }
                        }
                        .pickerStyle(.menu)
                        .opacity(0.02)
                    }
                }
            }

            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                sectionHeader("Authentication")
                Card {
                    CardRow(title: "Username")
                        .overlay(alignment: .trailing) {
                            Group {
#if os(iOS)
                            NoAutofillTextField(
                                text: $workingServer.username,
                                placeholder: "",
                                keyboardType: .asciiCapable
                            )
#else
                            NoAutofillTextField(
                                text: $workingServer.username,
                                placeholder: ""
                            )
#endif
                            }
                            .multilineTextAlignment(.trailing)
                            .padding(.trailing, DS.rowHorizontalPadding)
                            .onChange(of: workingServer.username) { _, newValue in
                                let normalized = ServerInputNormalizer.username(newValue)
                                if normalized != newValue {
                                    workingServer.username = normalized
                                }
                            }
                        }
                    CardDivider()
                    DSSegmentedControl(
                        selection: $authChoice,
                        options: ServerDraft.AuthChoice.allCases,
                        label: {
                            switch $0 {
                            case .password: return "Password"
                            case .sshKey: return "Key"
                            case .none: return "Later"
                            }
                        }
                    )
                    .padding(.horizontal, DS.rowHorizontalPadding)
                    .padding(.vertical, 10)
                    CardDivider()
                    switch authChoice {
                    case .password:
                        CardRow(title: "Password")
                            .overlay(alignment: .trailing) {
                                NoAutofillSecureField(
                                    text: $password,
                                    placeholder: hasSavedPassword ? "Unchanged" : "Required"
                                )
                                .multilineTextAlignment(.trailing)
                                .padding(.trailing, DS.rowHorizontalPadding)
                            }
                    case .sshKey:
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: keyData != nil ? "checkmark.circle.fill" : "key.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(keyData != nil ? DS.success : DS.textTertiary)
                                Text(keyData != nil ? "Key loaded" : "No key selected")
                                    .font(DS.rowSubtitleFont)
                                    .foregroundStyle(keyData != nil ? DS.textPrimary : DS.textSecondary)
                            }
                            .padding(.horizontal, DS.rowHorizontalPadding)
                            .padding(.top, 12)
                            CardDivider()
                            CardRow(title: "Import Private Key", leadingIcon: "square.and.arrow.down", action: { showingPicker = true })
                            CardDivider()
                            CardRow(title: "Choose from Library", leadingIcon: "key.horizontal", leadingIconColor: DS.textSecondary, action: { showKeyLibraryPicker = true })
                            CardDivider()
                            CardRow(title: "Key Passphrase")
                                .overlay(alignment: .trailing) {
                                    NoAutofillSecureField(
                                        text: $sshKeyPassphrase,
                                        placeholder: "Only for encrypted keys"
                                    )
                                    .multilineTextAlignment(.trailing)
                                    .padding(.trailing, DS.rowHorizontalPadding)
                                }
                            if let keyImportError {
                                CardDivider()
                                Text(keyImportError)
                                    .font(DS.rowSubtitleFont)
                                    .foregroundStyle(DS.destructive)
                                    .padding(.horizontal, DS.rowHorizontalPadding)
                                    .padding(.vertical, 10)
                            }
                        }
                        .padding(.bottom, 4)
                    case .none:
                        Text("Credentials can be added later in settings.")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .padding(.horizontal, DS.rowHorizontalPadding)
                            .padding(.vertical, 10)
                    }
                }
            }

            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                sectionHeader("Sudo Password")
                Card {
                    CardRow(title: "Passwordless sudo") {
                        // trailing toggle
                    }
                    .overlay(alignment: .trailing) {
                        Toggle("", isOn: $passwordlessSudo)
                            .labelsHidden()
                            .padding(.trailing, DS.rowHorizontalPadding)
                            .onChange(of: passwordlessSudo) { _, enabled in
                                if enabled {
                                    savedSudoPassword = ""
                                    shouldClearSavedSudoPassword = true
                                    hasSavedSudoPassword = false
                                }
                            }
                    }
                    if !passwordlessSudo {
                        CardDivider()
                        CardRow(title: "Password")
                            .overlay(alignment: .trailing) {
                                NoAutofillSecureField(
                                    text: $savedSudoPassword,
                                    placeholder: hasSavedSudoPassword ? "Saved" : "Optional"
                                )
                                .multilineTextAlignment(.trailing)
                                .padding(.trailing, DS.rowHorizontalPadding)
                            }
                    }
                    if hasSavedSudoPassword && !passwordlessSudo {
                        CardDivider()
                        CardRow(
                            title: "Clear saved password",
                            leadingIcon: "trash",
                            leadingIconColor: DS.destructive,
                            action: {
                                shouldClearSavedSudoPassword = true
                                savedSudoPassword = ""
                                hasSavedSudoPassword = false
                            }
                        )
                    }
                }
            }

            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                sectionHeader("Connection")
                Card {
                    CardRow(
                        title: "Connected",
                        accessory: {
                            Toggle("", isOn: connectionBinding).labelsHidden()
                                .tint(Color(white: 0.45))
                        }
                    )
                    CardDivider()
                    CardRow(title: "Status", value: statusText)
                    CardDivider()
                    CardRow(
                        title: "Favorite",
                        accessory: {
                            Toggle("", isOn: favoriteBinding)
                                .labelsHidden()
                                .tint(Color(white: 0.45))
                        }
                    )
                    if workingServer.id != settings.selectedServerID {
                        CardDivider()
                        CardRow(
                            title: "Mark as active",
                            action: {
                                settings.selectServer(workingServer.id)
                                if settings.autoConnect {
                                    Task { await settings.connect() }
                                }
                            })
                    }
                }
            }

            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                sectionHeader("Power Actions")
                Card {
                    if settings.selectedServerID == workingServer.id
                        && settings.connectionState == .connected
                    {
                        VStack(spacing: 0) {
                            ForEach(ServerPowerAction.allCases, id: \.self) { action in
                                CardRow(
                                    title: action.displayName,
                                    leadingIcon: action.icon,
                                    leadingIconColor: powerActionIconColor(action),
                                    action: {
                                        handlePowerActionTap(action)
                                    }
                                )
                                .foregroundStyle(
                                    action.isDestructive ? DS.destructive : DS.textPrimary
                                )
                                .disabled(isPowerActionInProgress)
                                if action != ServerPowerAction.allCases.last {
                                    CardDivider()
                                }
                            }
                        }
                        if let result = powerActionResult {
                            Text(result)
                                .font(DS.rowSubtitleFont)
                                .foregroundStyle(
                                    result.hasPrefix("✓") ? DS.success : DS.destructive
                                )
                                .padding(.horizontal, DS.rowHorizontalPadding)
                                .padding(.vertical, 8)
                        }
                    } else {
                        Text("Connect to this server to use power actions.")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .padding(.horizontal, DS.rowHorizontalPadding)
                            .padding(.vertical, 10)
                    }
                }
            }

            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                Card {
                    if isDemoServer {
                        CardRow(
                            title: "Delete Server",
                            subtitle: "Disabled in demo mode."
                        )
                    } else {
                        CardRow(
                            title: "Delete Server",
                            subtitle: "This removes the server and all its saved credentials.",
                            leadingIcon: "trash.fill",
                            leadingIconColor: DS.destructive,
                            action: { showDeleteConfirmation = true }
                        )
                        .foregroundStyle(DS.destructive)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                        .stroke(DS.destructive.opacity(0.3), lineWidth: 1)
                )
            }
        }
        .navigationTitle(workingServer.displayName)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    focusedField = nil
                }
            }
        }
        .alert("Delete \(workingServer.displayName)?", isPresented: $showDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                settings.deleteServer(workingServer.id)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will remove the server and all its saved credentials. This cannot be undone.")
        }
        .onDisappear {
            persist()
        }
        .sheet(isPresented: $showPowerActionAlert) {
            PasswordPromptSheet(
                title: selectedPowerAction?.displayName ?? "Confirm Action",
                message:
                    "Are you sure you want to \(selectedPowerAction?.displayName.lowercased() ?? "perform this action")? This action cannot be undone.",
                confirmTitle: selectedPowerAction?.displayName ?? "Execute",
                confirmRole: .destructive,
                password: $sudoPassword,
                onConfirm: { password in
                    sudoPassword = password
                    if let action = selectedPowerAction {
                        performPowerAction(action, sudoPassword: password)
                    }
                },
                onCancel: {
                    selectedPowerAction = nil
                }
            )
            .presentationDetents([.height(300)])
        }
        .onChange(of: authChoice) { old, newValue in
            if newValue == .password { password = "" }
            if newValue == .sshKey {
                keyData = nil
                sshKeyPassphrase = ""
                keyImportError = nil
            }
        }
        .fileImporter(
            isPresented: $showingPicker, allowedContentTypes: [.data, .item, .text],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task {
                    do {
                        let data = try await Task.detached {
                            let accessGranted = url.startAccessingSecurityScopedResource()
                            defer {
                                if accessGranted { url.stopAccessingSecurityScopedResource() }
                            }
                            return try Data(contentsOf: url)
                        }.value
                        let passphrase = normalizedSSHKeyPassphrase()
                        do {
                            try validatePrivateKeyData(data, passphrase: passphrase)
                            await MainActor.run {
                                keyData = data
                                if passphrase == nil {
                                    sshKeyPassphrase = ""
                                }
                                keyImportError = nil
                            }
                        } catch let sshError as SSHError {
                            let message = sshError.localizedDescription
                            if message.localizedCaseInsensitiveContains("encrypted") {
                                await MainActor.run {
                                    keyData = data
                                    keyImportError = "Encrypted private key imported. Enter its passphrase to save it."
                                }
                            } else {
                                throw sshError
                            }
                        }
                    } catch {
                        Logger.ui.error("Key import failed: \(error.localizedDescription)")
                    }
                }
            case .failure(let error):
                Logger.ui.error("Key import failed: \(error.localizedDescription)")
            }
        }
        .sheet(isPresented: $showKeyLibraryPicker) {
            KeyLibraryPickerSheet { record in
                if let data = SSHKeyStore.shared.keyData(for: record) {
                    keyData = data
                    sshKeyPassphrase = SSHKeyStore.shared.passphrase(for: record) ?? ""
                    keyImportError = nil
                }
                showKeyLibraryPicker = false
            }
        }
    }

    private var connectionBinding: Binding<Bool> {
        Binding<Bool>(
            get: {
                settings.selectedServerID == workingServer.id
                    && settings.connectionState == .connected
            },
            set: { newValue in
                if newValue {
                    settings.selectServer(workingServer.id)
                    Task { await settings.connect() }
                } else {
                    settings.disconnect()
                }
            }
        )
    }

    private var favoriteBinding: Binding<Bool> {
        Binding<Bool>(
            get: {
                settings.isFavoriteServer(workingServer.id)
            },
            set: { newValue in
                let isFavorite = settings.isFavoriteServer(workingServer.id)
                if isFavorite != newValue {
                    settings.toggleFavoriteServer(workingServer.id)
                }
            }
        )
    }

    private func normalizedSSHKeyPassphrase() -> String? {
        let trimmed = sshKeyPassphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var statusText: String {
        if settings.selectedServerID != workingServer.id {
            return "Inactive"
        }
        switch settings.connectionState {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .disconnected: return "Disconnected"
        case .error(let msg): return msg
        }
    }

    private func persist() {
        let originalServer = settings.servers.first(where: { $0.id == workingServer.id }) ?? workingServer
        var updated = workingServer
        let sanitizedPort = ServerInputNormalizer.sanitizedPort(from: portText, fallback: originalServer.port)
        updated.port = sanitizedPort.port
        portText = sanitizedPort.text.isEmpty ? "\(sanitizedPort.port)" : sanitizedPort.text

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

        let stableAuthID = KeychainID.auth(for: workingServer.id)
        let previousAuthID: String? = {
            switch workingServer.authMethod {
            case .password(let id), .keyData(let id):
                return id
            case .keyFile, .none:
                return nil
            }
        }()

        func migrateKeychainIDIfNeeded(from oldID: String, to newID: String) -> String {
            guard oldID != newID else { return oldID }
            guard let data = KeychainHelper.read(id: oldID) else { return oldID }
            do {
                try KeychainHelper.save(id: newID, data: data)
                let oldPassphraseID = KeychainID.passphraseCompanion(for: oldID)
                let newPassphraseID = KeychainID.passphraseCompanion(for: newID)
                if let passphraseData = KeychainHelper.read(id: oldPassphraseID) {
                    try? KeychainHelper.save(id: newPassphraseID, data: passphraseData)
                    KeychainHelper.delete(id: oldPassphraseID)
                }
                KeychainHelper.delete(id: oldID)
                return newID
            } catch {
                return oldID
            }
        }

        switch authChoice {
        case .password:
            if !password.isEmpty {
                try? KeychainHelper.save(id: stableAuthID, data: Data(password.utf8))
                KeychainHelper.delete(id: KeychainID.passphraseCompanion(for: stableAuthID))
                updated.authMethod = .password(keychainID: stableAuthID)
                hasSavedPassword = true
                if let previousAuthID, previousAuthID != stableAuthID {
                    KeychainHelper.delete(id: previousAuthID)
                    KeychainHelper.delete(id: KeychainID.passphraseCompanion(for: previousAuthID))
                }
            } else if case .password(let existingID) = workingServer.authMethod {
                let migrated = migrateKeychainIDIfNeeded(from: existingID, to: stableAuthID)
                if migrated != existingID {
                    updated.authMethod = .password(keychainID: migrated)
                }
            }
        case .sshKey:
            if let keyData {
                try? KeychainHelper.save(id: stableAuthID, data: keyData)
                if let passphrase = normalizedSSHKeyPassphrase() {
                    try? KeychainHelper.save(
                        id: KeychainID.passphraseCompanion(for: stableAuthID),
                        string: passphrase
                    )
                } else {
                    KeychainHelper.delete(id: KeychainID.passphraseCompanion(for: stableAuthID))
                }
                updated.authMethod = .keyData(keychainID: stableAuthID)
                if let previousAuthID, previousAuthID != stableAuthID {
                    KeychainHelper.delete(id: previousAuthID)
                    KeychainHelper.delete(id: KeychainID.passphraseCompanion(for: previousAuthID))
                }
            } else if case .keyData(let existingID) = workingServer.authMethod {
                let migrated = migrateKeychainIDIfNeeded(from: existingID, to: stableAuthID)
                if migrated != existingID {
                    updated.authMethod = .keyData(keychainID: migrated)
                }
            } else if case .keyFile(let existingPath) = workingServer.authMethod {
                let trimmedPath = existingPath.trimmingCharacters(in: .whitespacesAndNewlines)
                if let passphrase = normalizedSSHKeyPassphrase() {
                    try? KeychainHelper.save(
                        id: KeychainID.authPassphrase(for: workingServer.id),
                        string: passphrase
                    )
                } else {
                    KeychainHelper.delete(id: KeychainID.authPassphrase(for: workingServer.id))
                }
                updated.authMethod = trimmedPath.isEmpty ? .none : .keyFile(trimmedPath)
            } else {
                if let previousAuthID {
                    KeychainHelper.delete(id: previousAuthID)
                    KeychainHelper.delete(id: KeychainID.passphraseCompanion(for: previousAuthID))
                }
                updated.authMethod = .none
            }
            hasSavedPassword = false
        case .none:
            if let previousAuthID {
                KeychainHelper.delete(id: previousAuthID)
                KeychainHelper.delete(id: KeychainID.passphraseCompanion(for: previousAuthID))
            }
            KeychainHelper.delete(id: KeychainID.passphraseCompanion(for: stableAuthID))
            updated.authMethod = .none
            hasSavedPassword = false
        }

        // Save sudo password if provided
        let stableSudoID = KeychainID.sudo(for: workingServer.id)
        if !savedSudoPassword.isEmpty {
            try? KeychainHelper.save(id: stableSudoID, data: Data(savedSudoPassword.utf8))
            if let existingID = workingServer.sudoKeychainID, existingID != stableSudoID {
                KeychainHelper.delete(id: existingID)
            }
            updated.sudoKeychainID = stableSudoID
            hasSavedSudoPassword = true
            shouldClearSavedSudoPassword = false
        } else if shouldClearSavedSudoPassword {
            if let existingID = workingServer.sudoKeychainID {
                KeychainHelper.delete(id: existingID)
            }
            updated.sudoKeychainID = nil
            hasSavedSudoPassword = false
            shouldClearSavedSudoPassword = false
        } else if let existingID = workingServer.sudoKeychainID, existingID != stableSudoID {
            let migrated = migrateKeychainIDIfNeeded(from: existingID, to: stableSudoID)
            if migrated != existingID {
                updated.sudoKeychainID = migrated
            }
        }

        updated.passwordlessSudo = passwordlessSudo
        if passwordlessSudo {
            if let existingID = workingServer.sudoKeychainID {
                KeychainHelper.delete(id: existingID)
            }
            updated.sudoKeychainID = nil
        }

        settings.updateServer(updated)
    }

    private func handlePowerActionTap(_ action: ServerPowerAction) {
        selectedPowerAction = action
        Task {
            if let saved = await settings.getSudoPassword() {
                performPowerAction(action, sudoPassword: saved, allowPromptOnFailure: true)
            } else {
                await MainActor.run {
                    showPowerActionAlert = true
                }
            }
        }
    }

    private func performPowerAction(
        _ action: ServerPowerAction,
        sudoPassword: String,
        allowPromptOnFailure: Bool = false
    ) {
        isPowerActionInProgress = true
        powerActionResult = nil

        Task {
            let result = await settings.serverPowerAction(action, sudoPassword: sudoPassword)

            await MainActor.run {
                var shouldClearSelection = true
                switch result {
                case .success(let message):
                    powerActionResult = "✓ \(message)"
                case .failure(let error):
                    powerActionResult = "✗ \(error)"
                    let shouldPrompt = allowPromptOnFailure && shouldPromptForSudo(error)
                    if shouldPrompt {
                        self.sudoPassword = ""
                        showPowerActionAlert = true
                        selectedPowerAction = action
                        shouldClearSelection = false
                    }
                }
                isPowerActionInProgress = false
                self.sudoPassword = ""
                if shouldClearSelection {
                    selectedPowerAction = nil
                }
            }
        }
    }

    private func powerActionIconColor(_ action: ServerPowerAction) -> Color {
        switch action {
        case .reboot: return DS.warning.opacity(0.8)
        case .shutdown: return DS.destructive.opacity(0.7)
        case .poweroff: return DS.destructive
        }
    }

    private func shouldPromptForSudo(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("sudo")
            || lower.contains("permission")
            || lower.contains("password")
            || lower.contains("authentication")
    }

}
