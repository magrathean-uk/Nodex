import Foundation
import NodexCore
import SwiftUI
import UniformTypeIdentifiers
import os

private struct PendingPowerConfirmation {
    let action: ServerPowerAction
    let pending: PendingPowerAction
}

struct ServerDetailView: View {
    private let settings: SettingsState
    private let setup = ServerSetupCoordinator()
    @Environment(\.dismiss) private var dismiss
    @State private var workingServer: HostConfig
    @State private var authChoice: ServerDraft.AuthChoice
    @State private var password: String = ""
    @State private var keyData: Data?
    /// A key was imported or chosen from the library since the screen opened or Key was selected.
    @State private var keyPicked = false
    @State private var sshKeyPassphrase: String = ""
    /// The user typed in the passphrase field since it was loaded or reset.
    @State private var passphraseEdited = false
    /// The credential as stored when the screen opened or last saved; the leave decision compares against it.
    @State private var storedAuth: ServerDetailStoredAuth
    @State private var keyImportError: String?
    @State private var showingPicker = false
    @State private var showKeyLibraryPicker = false
    @State private var showPowerActionAlert = false
    /// The confirmed action the password sheet will run, with the server ID its confirmation captured.
    @State private var selectedPowerAction: PendingPowerConfirmation?
    @State private var pendingPowerConfirmation: PendingPowerConfirmation?
    @State private var showPowerPaywall = false
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @State private var sudoPassword = ""
    @State private var savedSudoPassword: String = ""  // For persisting to Keychain
    @State private var shouldClearSavedSudoPassword = false
    @State private var powerActionResult: String?
    @State private var isPowerActionInProgress = false
    @State private var portText: String = ""
    @State private var groupText: String = ""
    @State private var tagsText: String = ""
    @State private var showDeleteConfirmation = false
    @State private var showDeleteFailure = false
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
        _groupText = State(initialValue: server.groupName ?? "")
        _tagsText = State(initialValue: ServerMetadataPolicy.joinedTags(server.tags))
        let form = ServerDetailFormState(loading: server, saved: ServerSetupCoordinator().savedCredentialState(for: server))
        _authChoice = State(initialValue: form.authChoice)
        _keyData = State(initialValue: form.keyData)
        _sshKeyPassphrase = State(initialValue: form.sshKeyPassphrase)
        _hasSavedPassword = State(initialValue: form.hasSavedPassword)
        _hasSavedSudoPassword = State(initialValue: form.hasSavedSudoPassword)
        _passwordlessSudo = State(initialValue: form.passwordlessSudo)
        _storedAuth = State(initialValue: form.storedAuth)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(DS.eyebrowFont)
            .tracking(AppTracking.eyebrow)
            .textCase(.uppercase)
            .foregroundStyle(DS.textTertiary)
            .padding(.horizontal, DS.screenPadding)
            .padding(.top, AppSpacing.s)
            .padding(.bottom, AppSpacing.xxs)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        ScreenScaffold {
            if isDemoServer {
                Card {
                    Text("The demo server can't be edited. Exit demo mode to add your own servers.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .padding(.horizontal, DS.rowHorizontalPadding)
                        .padding(.vertical, AppSpacing.s + 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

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
                    CardRow(title: "Group")
                        .overlay(alignment: .trailing) {
                            TextField("", text: $groupText)
                                .textFieldStyle(.plain)
                                .foregroundStyle(DS.textSecondary)
                                .multilineTextAlignment(.trailing)
                                .padding(.trailing, DS.rowHorizontalPadding)
                        }
                    CardDivider()
                    CardRow(title: "Tags")
                        .overlay(alignment: .trailing) {
                            TextField("", text: $tagsText)
                                .textFieldStyle(.plain)
                                .foregroundStyle(DS.textSecondary)
                                .multilineTextAlignment(.trailing)
                                .padding(.trailing, DS.rowHorizontalPadding)
                        }
                    CardDivider()
                    Menu {
                        Picker("Distribution", selection: $workingServer.distro) {
                            ForEach(DistroFamily.allCases) { distro in
                                Text(distro.displayName).tag(distro)
                            }
                        }
                    } label: {
                        CardRow(
                            title: "Distribution",
                            value: workingServer.distro.displayName,
                            accessory: {
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(DS.eyebrowFont)
                                    .foregroundStyle(DS.textSecondary)
                            }
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Distribution")
                    .accessibilityValue(workingServer.distro.displayName)
                }
                .disabled(isDemoServer)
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
                    .padding(.vertical, AppSpacing.s + 2)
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
                        VStack(alignment: .leading, spacing: AppSpacing.xs) {
                            HStack {
                                Image(systemName: keyData != nil ? "checkmark.circle.fill" : "key.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(keyData != nil ? DS.success : DS.textTertiary)
                                Text(keyData != nil ? "Key loaded" : "No key selected")
                                    .font(DS.rowSubtitleFont)
                                    .foregroundStyle(keyData != nil ? DS.textPrimary : DS.textSecondary)
                            }
                            .padding(.horizontal, DS.rowHorizontalPadding)
                            .padding(.top, AppSpacing.m)
                            CardDivider()
                            CardRow(title: "Import Private Key", leadingIcon: "square.and.arrow.down", action: { showingPicker = true })
                            CardDivider()
                            CardRow(title: "Choose from Library", leadingIcon: "key.horizontal", leadingIconColor: DS.textSecondary, action: { showKeyLibraryPicker = true })
                            CardDivider()
                            CardRow(title: "Key Passphrase")
                                .overlay(alignment: .trailing) {
                                    NoAutofillSecureField(
                                        text: passphraseFieldBinding,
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
                                    .padding(.vertical, AppSpacing.s + 2)
                            }
                        }
                        .padding(.bottom, AppSpacing.xs)
                    case .none:
                        Text("Credentials can be added later in settings.")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .padding(.horizontal, DS.rowHorizontalPadding)
                            .padding(.vertical, AppSpacing.s + 2)
                    }
                }
                .disabled(isDemoServer)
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
                            .accessibilityLabel("Passwordless sudo")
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
                .disabled(isDemoServer)
            }

            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                sectionHeader("Connection")
                Card {
                    CardRow(
                        title: "Connected",
                        accessory: {
                            Toggle("", isOn: connectionBinding).labelsHidden()
                                .accessibilityLabel("Connected")
                                .tint(DS.accentPrimary)
                        }
                    )
                    CardDivider()
                    CardRow(title: "Status", value: statusText)
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: statusText)
                    CardDivider()
                    CardRow(
                        title: "Favorite",
                        accessory: {
                            Toggle("", isOn: favoriteBinding)
                                .labelsHidden()
                                .accessibilityLabel("Favorite")
                                .disabled(isDemoServer)
                                .tint(DS.accentPrimary)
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
                                .padding(.vertical, AppSpacing.s)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    } else {
                        Text("Connect to this server to use power actions.")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .padding(.horizontal, DS.rowHorizontalPadding)
                            .padding(.vertical, AppSpacing.s + 2)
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
                if settings.deleteServer(workingServer.id) {
                    dismiss()
                } else {
                    showDeleteFailure = true
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will remove the server and all its saved credentials. This cannot be undone.")
        }
        .alert("Server not deleted", isPresented: $showDeleteFailure) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The change could not be saved, so \(workingServer.displayName) and its settings are unchanged. Try again.")
        }
        .onDisappear {
            persist()
        }
        .confirmationDialog(
            pendingPowerConfirmation?.pending.confirmation.title ?? "",
            isPresented: Binding(
                get: { pendingPowerConfirmation != nil },
                set: { if !$0 { pendingPowerConfirmation = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingPowerConfirmation
        ) { pending in
            Button(pending.pending.confirmation.confirmLabel, role: .destructive) {
                confirmPowerAction(pending)
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(pending.pending.confirmation.message)
        }
        .onChange(of: settings.powerTargetID) { _, activeID in
            if let open = pendingPowerConfirmation, !open.pending.isCurrent(shownServerID: activeID) {
                pendingPowerConfirmation = nil
            }
            // The password sheet closes the same way: its action never runs on the server that became active.
            if let open = selectedPowerAction, !open.pending.isCurrent(shownServerID: activeID) {
                showPowerActionAlert = false
                selectedPowerAction = nil
                sudoPassword = ""
            }
        }
        .sheet(isPresented: $showPowerPaywall) {
            PaywallView(onSubscribed: { showPowerPaywall = false })
                .environmentObject(subscriptionManager)
        }
        .sheet(isPresented: $showPowerActionAlert) {
            PasswordPromptSheet(
                title: selectedPowerAction?.action.displayName ?? "Confirm Action",
                message:
                    "Are you sure you want to \(selectedPowerAction?.action.displayName.lowercased() ?? "perform this action")? This action cannot be undone.",
                confirmTitle: selectedPowerAction?.action.displayName ?? "Execute",
                confirmRole: .destructive,
                password: $sudoPassword,
                onConfirm: { password in
                    sudoPassword = password
                    if let confirmed = selectedPowerAction {
                        performPowerAction(confirmed, sudoPassword: password)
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
                keyPicked = false
                sshKeyPassphrase = ""
                passphraseEdited = false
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
                                keyPicked = true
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
                                    keyPicked = true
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
                    keyPicked = true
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
                    Task { [serverID = workingServer.id] in await settings.connect(releasingHoldFor: serverID) }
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

    /// The passphrase field; typing marks the passphrase as edited.
    private var passphraseFieldBinding: Binding<String> {
        Binding<String>(
            get: { sshKeyPassphrase },
            set: { newValue in
                if !ServerDetailAuthPolicy.sameBytes(newValue, sshKeyPassphrase) {
                    passphraseEdited = true
                }
                sshKeyPassphrase = newValue
            }
        )
    }

    private func normalizedSSHKeyPassphrase() -> String? {
        sshKeyPassphrase.isEmpty ? nil : sshKeyPassphrase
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
        workingServer.groupName = ServerMetadataPolicy.normalizeGroup(groupText)
        workingServer.tags = ServerMetadataPolicy.parseTags(tagsText)
        // The view only gathers inputs: ServerDetailLeavePolicy decides what is saved (nothing
        // after a delete or for the demo server in demo mode) and ServerDetailAuthPolicy makes
        // the one auth decision, re-validating any key with the passphrase in the field now.
        guard let edit = ServerDetailLeavePolicy.settingsEdit(
            for: ServerDetailFormState(
                workingServer: workingServer,
                authChoice: authChoice,
                password: password,
                keyData: keyData,
                keyPicked: keyPicked,
                sshKeyPassphrase: sshKeyPassphrase,
                passphraseEdited: passphraseEdited,
                savedSudoPassword: savedSudoPassword,
                shouldClearSavedSudoPassword: shouldClearSavedSudoPassword,
                passwordlessSudo: passwordlessSudo,
                portText: portText,
                storedAuth: storedAuth
            ),
            savedServers: settings.servers,
            isDemoMode: settings.isDemoMode,
            demoServerID: settings.demoServerID,
            keyOpens: { data, passphrase in (try? validatePrivateKeyData(data, passphrase: passphrase)) != nil },
            readKeyFile: { path in try? Data(contentsOf: URL(fileURLWithPath: path)) }
        ), let attempt = setup.saveSettingsEdit(edit),
            // The one credential commit: the row is saved before any Keychain item it stops referencing
            // goes and before the sudo item it reads is overwritten; a failed row save removes only the
            // items written for it and keeps the draft, so the next leave retries.
            let result = setup.finishSettingsSave(attempt, rowSaved: settings.commitServerCredentials(attempt.server))
        else { return }

        portText = result.portText
        hasSavedPassword = result.hasSavedPassword
        hasSavedSudoPassword = result.hasSavedSudoPassword
        shouldClearSavedSudoPassword = result.shouldClearSavedSudoPassword
        workingServer = result.server
        groupText = result.server.groupName ?? ""
        tagsText = ServerMetadataPolicy.joinedTags(result.server.tags)
        storedAuth = ServerDetailStoredAuth(server: result.server, saved: setup.savedCredentialState(for: result.server))
        if result.committedAuth {
            keyPicked = false
            passphraseEdited = false
            keyImportError = nil
        }
    }

    /// A tap checks the entitlement, then only asks. Nothing runs, and the saved sudo password is not read,
    /// until the user confirms. The dialog names the saved profile the command runs on, not unsaved form edits.
    private func handlePowerActionTap(_ action: ServerPowerAction) {
        switch ActionConfirmationPolicy.powerRoute(
            entitled: settings.canRunServerPowerActions, action: action.rawValue, savedServer: settings.powerTargetName)
        {
        case .paywall:
            showPowerPaywall = true
        case .confirm(let confirmation):
            pendingPowerConfirmation = PendingPowerConfirmation(
                action: action,
                pending: PendingPowerAction(
                    serverID: settings.powerTargetID, action: action.rawValue, confirmation: confirmation))
        case .run:
            break
        }
    }

    /// Confirming re-checks the server the prompt named and the entitlement before the saved sudo password is
    /// read or the password sheet opens. A saved password skips only the password entry.
    private func confirmPowerAction(_ confirmed: PendingPowerConfirmation) {
        switch confirmed.pending.confirmOutcome(
            activeServerID: settings.powerTargetID, entitled: settings.canRunServerPowerActions)
        {
        case .dismiss:
            pendingPowerConfirmation = nil
            return
        case .paywall:
            showPowerPaywall = true
            return
        case .proceed:
            break
        }
        selectedPowerAction = confirmed
        Task {
            if let saved = await settings.getSudoPassword() {
                performPowerAction(confirmed, sudoPassword: saved, allowPromptOnFailure: true)
            } else {
                await MainActor.run {
                    showPowerActionAlert = true
                }
            }
        }
    }

    private func performPowerAction(
        _ confirmed: PendingPowerConfirmation,
        sudoPassword: String,
        allowPromptOnFailure: Bool = false
    ) {
        isPowerActionInProgress = true
        powerActionResult = nil

        Task {
            let result = await settings.serverPowerAction(
                confirmed.action, expectedServerID: confirmed.pending.serverID, sudoPassword: sudoPassword)

            await MainActor.run {
                var shouldClearSelection = true
                switch result {
                case .success(let message):
                    powerActionResult = "✓ \(message)"
                case .failure(let error):
                    powerActionResult = "✗ \(error)"
                    let shouldPrompt =
                        allowPromptOnFailure && shouldPromptForSudo(error)
                        && confirmed.pending.isCurrent(shownServerID: settings.powerTargetID)
                    if shouldPrompt {
                        self.sudoPassword = ""
                        showPowerActionAlert = true
                        selectedPowerAction = confirmed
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
