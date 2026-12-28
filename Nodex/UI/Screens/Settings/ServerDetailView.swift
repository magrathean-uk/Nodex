import Foundation
import NodexCore
import SwiftUI
import UniformTypeIdentifiers
import os

private struct PowerActionResult {
    let text: String
    let color: Color
}

private struct PendingPowerConfirmation {
    let action: ServerPowerAction
    let pending: PendingPowerAction
}

struct ServerDetailView: View {
    private let settings: SettingsState
    private let setup = ServerSetupCoordinator()
    @Environment(\.dismiss) private var dismiss
    @State private var workingServer: HostConfig
    /// The server as loaded when the screen opened or last saved; what is on screen is compared with it.
    @State private var openedServer: HostConfig
    @State private var authChoice: ServerDraft.AuthChoice
    @State private var password: String = ""
    @State private var keyData: Data?
    /// A key was imported or chosen from the library since the screen opened or Key was selected.
    @State private var keyPicked = false
    @State private var sshKeyPassphrase: String = ""
    /// The user typed in the passphrase field since it was loaded or reset.
    @State private var passphraseEdited = false
    /// The credential as stored when the screen opened or last saved; the save decision compares against it.
    @State private var storedAuth: ServerDetailStoredAuth
    @State private var keyImportError: String?
    /// The last key and passphrase checked off the main thread; saving uses the answer.
    @State private var keyCheck: SSHKeyCheck?
    @State private var isCheckingKey = false
    @State private var showingPicker = false
    @State private var showKeyLibraryPicker = false
    @State private var showPowerActionAlert = false
    /// The confirmed action the password sheet will run, with the server ID its confirmation captured.
    @State private var selectedPowerAction: PendingPowerConfirmation?
    @State private var pendingPowerConfirmation: PendingPowerConfirmation?
    @State private var savedSudoPassword: String = ""  // For persisting to Keychain
    @State private var shouldClearSavedSudoPassword = false
    @State private var powerActionResult: PowerActionResult?
    /// Why the sheet asks for a sudo password although one was saved or entered before.
    @State private var powerPromptNotice: String?
    @State private var isPowerActionInProgress = false
    @State private var portText: String = ""
    @State private var groupText: String = ""
    @State private var tagsText: String = ""
    @State private var showDeleteConfirmation = false
    @State private var showDeleteFailure = false
    @State private var saveStatus = ServerEditSaveStatus.idle
    @State private var showSaveProblem = false
    @State private var showDiscardConfirmation = false
    @State private var showCredentialDeletion = false
    /// The user chose to discard the draft, and the screen is closing.
    @State private var isDiscarded = false
    @State private var hasSavedPassword: Bool
    @State private var hasSavedSudoPassword: Bool
    @State private var passwordlessSudo: Bool

    private enum Field: Hashable { case host, port }
    @FocusState private var focusedField: Field?

    private var isDemoServer: Bool {
        settings.isDemoMode && workingServer.id == settings.demoServerID
    }

    init(server: HostConfig, settings: SettingsState) {
        self.settings = settings
        _workingServer = State(initialValue: server)
        _openedServer = State(initialValue: server)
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

    var body: some View {
        screen
            // While there is something to save, Cancel and Save take the place of the back button.
            .navigationBarBackButtonHidden(hasUnsavedChanges)
            .toolbar { editToolbar }
            .onAppear {
                if settings.serverEditNotice != nil { settings.serverEditNotice = nil }
            }
            // Nothing is saved here: another tab hides the screen too, and a half-typed password or host must not
            // replace the working one. The draft is still there on return; if the screen was closed, Settings says so.
            .onDisappear {
                if hasUnsavedChanges {
                    settings.serverEditNotice = ServerEditSaveStatus.leftUnsavedNotice(
                        serverName: openedServer.displayName)
                }
            }
            .alert("Changes not saved", isPresented: $showSaveProblem) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveStatus.message(serverName: openedServer.displayName) ?? "")
            }
            .alert("Delete the saved \(storedCredentialName)?", isPresented: $showCredentialDeletion) {
                Button("Save and Delete", role: .destructive) { persist() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Nodex deletes the \(storedCredentialName) for \(openedServer.displayName) from this device. It cannot connect to the server until you add a password or key again.")
            }
    }

    @ToolbarContentBuilder
    private var editToolbar: some ToolbarContent {
        if hasUnsavedChanges {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { showDiscardConfirmation = true }
                    .accessibilityIdentifier("serverDetail.cancel")
                    .confirmationDialog(
                        "Discard your changes?", isPresented: $showDiscardConfirmation, titleVisibility: .visible
                    ) {
                        Button("Discard Changes", role: .destructive) {
                            isDiscarded = true
                            dismiss()
                        }
                        Button("Keep Editing", role: .cancel) {}
                    }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    // A key that is still being checked would be left out.
                    .disabled(isCheckingKey)
                    .accessibilityIdentifier("serverDetail.save")
            }
        }
    }

    /// The outcome of the last save, until the next edit makes a success out of date.
    @ViewBuilder
    private var saveStatusCard: some View {
        if saveStatus.isProblem == hasUnsavedChanges,
            let message = saveStatus.message(serverName: openedServer.displayName)
        {
            Card {
                Label(message, systemImage: saveStatus.isProblem ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(saveStatus.isProblem ? DS.destructive : DS.success)
                if saveStatus.showsRetry {
                    Button("Retry") { save() }
                        .buttonStyle(.borderedProminent)
                        .disabled(isCheckingKey)
                }
            }
        }
    }

    private var screen: some View {
        ScreenScaffold {
            saveStatusCard
            Card(
                title: "Host",
                footer: isDemoServer ? "The demo server can't be edited. Exit demo mode to add your own servers." : nil
            ) {
                LabeledContent("Display name") {
                    TextField("", text: $workingServer.displayName)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Host") {
                    hostField
                }
                LabeledContent("Port") {
                    TextField("", text: $portText)
                        .focused($focusedField, equals: .port)
                        .keyboardType(.numberPad)
                        .textContentType(.none)
                        .textFieldStyle(.plain)
                        .foregroundStyle(DS.textSecondary)
                        .multilineTextAlignment(.trailing)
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
                LabeledContent("Group") {
                    TextField("", text: $groupText)
                        .textFieldStyle(.plain)
                        .foregroundStyle(DS.textSecondary)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Tags") {
                    TextField("", text: $tagsText)
                        .textFieldStyle(.plain)
                        .foregroundStyle(DS.textSecondary)
                        .multilineTextAlignment(.trailing)
                }
            }
            .disabled(isDemoServer)

            Card(title: "Authentication") {
                LabeledContent("Username") {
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
                    .onChange(of: workingServer.username) { _, newValue in
                        let normalized = ServerInputNormalizer.username(newValue)
                        if normalized != newValue {
                            workingServer.username = normalized
                        }
                    }
                }
                DSSegmentedControl(
                    selection: $authChoice,
                    options: ServerDraft.AuthChoice.allCases,
                    label: {
                        switch $0 {
                        case .password: return "Password"
                        case .sshKey: return "Key"
                        case .none: return storedAuth.method == .none ? "Later" : "None"
                        }
                    }
                )
                switch authChoice {
                case .password:
                    LabeledContent("Password") {
                        NoAutofillSecureField(
                            text: $password,
                            placeholder: hasSavedPassword ? "Unchanged" : "Required"
                        )
                        .multilineTextAlignment(.trailing)
                    }
                case .sshKey:
                    Label {
                        Text(keyStatusText)
                            .foregroundStyle(keyData != nil ? DS.textPrimary : DS.textSecondary)
                    } icon: {
                        Image(systemName: keyData != nil ? "checkmark.circle.fill" : "key.fill")
                            .foregroundStyle(keyData != nil ? DS.success : DS.textTertiary)
                    }
                    CardRow(title: "Import Private Key", leadingIcon: "square.and.arrow.down", leadingIconColor: DS.accentPrimary, action: { showingPicker = true })
                    CardRow(title: "Choose from Library", leadingIcon: "key.horizontal", leadingIconColor: DS.accentPrimary, action: { showKeyLibraryPicker = true })
                    LabeledContent("Key Passphrase") {
                        NoAutofillSecureField(
                            text: passphraseFieldBinding,
                            placeholder: "Only for encrypted keys"
                        )
                        .multilineTextAlignment(.trailing)
                    }
                    .task(id: sshKeyPassphrase) { await checkEditedPassphrase() }
                    if let keyImportError {
                        Text(keyImportError)
                            .font(.subheadline)
                            .foregroundStyle(DS.destructive)
                    }
                case .none:
                    Text(
                        storedAuth.method == .none
                            ? "Credentials can be added later in settings."
                            : "Saving deletes the saved \(storedCredentialName) from this device."
                    )
                    .font(.subheadline)
                    .foregroundStyle(DS.textSecondary)
                }
            }
            .disabled(isDemoServer || isCheckingKey)

            Card(title: "Sudo Password") {
                Toggle("Passwordless sudo", isOn: $passwordlessSudo)
                if !passwordlessSudo {
                    LabeledContent("Password") {
                        NoAutofillSecureField(
                            text: $savedSudoPassword,
                            placeholder: hasSavedSudoPassword ? "Saved" : "Optional"
                        )
                        .multilineTextAlignment(.trailing)
                    }
                }
                if hasSavedSudoPassword && !passwordlessSudo {
                    CardRow(
                        title: "Clear saved password",
                        leadingIcon: "trash",
                        leadingIconColor: DS.destructive,
                        role: .destructive,
                        action: {
                            shouldClearSavedSudoPassword = true
                            savedSudoPassword = ""
                            hasSavedSudoPassword = false
                        }
                    )
                }
            }
            .disabled(isDemoServer)

            Card(title: "Connection") {
                Toggle("Connected", isOn: connectionBinding)
                CardRow(title: "Status", value: statusText)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: statusText)
                Toggle("Favourite", isOn: favoriteBinding)
                    .disabled(isDemoServer)
                if workingServer.id != settings.selectedServerID {
                    CardRow(
                        title: "Mark as active",
                        action: {
                            if settings.autoConnect, !saveBeforeConnecting() { return }
                            settings.selectServer(workingServer.id)
                            if settings.autoConnect {
                                Task { await settings.connect() }
                            }
                        })
                }
            }

            Card(title: "Alerts") {
                BackgroundAlertsToggle(serverID: workingServer.id)
            }

            Card(title: "Power Actions") {
                if settings.selectedServerID == workingServer.id
                    && settings.connectionState == .connected
                {
                    ForEach(ServerPowerAction.allCases, id: \.self) { action in
                        CardRow(
                            title: action.displayName,
                            leadingIcon: action.icon,
                            leadingIconColor: powerActionIconColor(action),
                            role: action.isDestructive ? .destructive : nil,
                            action: {
                                handlePowerActionTap(action)
                            }
                        )
                        .disabled(isPowerActionInProgress || runningAction != nil)
                    }
                    if let runningAction { RunningActionRow(running: runningAction) }
                } else {
                    Text("Connect to this server to use power actions.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                }
                // Outside the connected branch: a reboot or shutdown that worked ends the connection.
                if let result = powerActionResult {
                    Text(result.text)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(result.color)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }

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
                        role: .destructive,
                        action: { showDeleteConfirmation = true }
                    )
                }
            }
        }
        .navigationTitle(workingServer.displayName)
        .toolbarTitleDisplayMode(.inline)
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
            }
        }
        .sheet(isPresented: $showPowerActionAlert) {
            PasswordPromptSheet(
                title: selectedPowerAction?.action.displayName ?? "Confirm Action",
                message: powerPromptMessage,
                confirmTitle: selectedPowerAction?.action.displayName ?? "Execute",
                confirmRole: .destructive,
                onConfirm: { password in
                    if let confirmed = selectedPowerAction {
                        performPowerAction(confirmed, sudoPassword: password, passwordIsTyped: true)
                    }
                },
                onCancel: {
                    selectedPowerAction = nil
                }
            )
            .presentationDetents([.medium])
        }
        .onChange(of: authChoice) { old, newValue in
            if newValue == .password { password = "" }
            if newValue == .sshKey {
                // Back to the stored key, if there is one, so trying another method changes nothing by itself.
                keyData = storedAuth.keyData
                keyPicked = false
                sshKeyPassphrase = storedAuth.keyPassphrase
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
                // From here on, so no second file, method or passphrase can change what the check answers.
                isCheckingKey = true
                Task {
                    defer { isCheckingKey = false }
                    do {
                        let data = try await Task.detached {
                            let accessGranted = url.startAccessingSecurityScopedResource()
                            defer {
                                if accessGranted { url.stopAccessingSecurityScopedResource() }
                            }
                            return try PrivateKeyFileReader.read(from: url)
                        }.value
                        await importKey(data)
                    } catch {
                        reportKeyImportFailure(error)
                    }
                }
            case .failure(let error):
                reportKeyImportFailure(error)
            }
        }
        .sheet(isPresented: $showKeyLibraryPicker) {
            KeyLibraryPickerSheet { data, passphrase in
                keyData = data
                keyPicked = true
                sshKeyPassphrase = passphrase
                keyImportError = nil
                showKeyLibraryPicker = false
            }
        }
    }

    private var hostField: some View {
        TextField("", text: $workingServer.hostname)
            .focused($focusedField, equals: .host)
#if os(iOS)
            .textInputAutocapitalization(.never)
#endif
            .textContentType(.none)
            .textFieldStyle(.plain)
            .foregroundStyle(DS.textSecondary)
            .multilineTextAlignment(.trailing)
            .onChange(of: workingServer.hostname) { oldValue, newValue in
                // The text stays as typed until the field is left, or "2001:" would lose its colon.
                let normalizedHost = ServerInputNormalizer.host(newValue)
                let previousHost = ServerInputNormalizer.host(oldValue)
                if workingServer.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || workingServer.displayName == oldValue
                    || workingServer.displayName == previousHost
                {
                    workingServer.displayName = normalizedHost
                }
            }
            .onChange(of: focusedField) { oldField, newField in
                if oldField == .host, newField != .host { applyTypedAddress() }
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
                    guard saveBeforeConnecting() else { return }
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

    /// Splits "admin@example.com:2222" or an ssh:// link into the fields it names. The address is what the user
    /// entered last, so its port and username replace the shown ones.
    private func applyTypedAddress() {
        let address = ServerInputNormalizer.connectionComponents(from: workingServer.hostname)
        guard !address.host.isEmpty else { return }
        workingServer.hostname = address.host
        if let port = address.port { portText = "\(port)" }
        if let username = address.username { workingServer.username = username }
    }

    private func normalizedSSHKeyPassphrase() -> String? {
        sshKeyPassphrase.isEmpty ? nil : sshKeyPassphrase
    }

    private var keyStatusText: String {
        if isCheckingKey { return "Checking key…" }
        return keyData != nil ? "Key loaded" : "No key selected"
    }

    /// Keeps the file as the key when it opens, or when only its passphrase is missing. The passphrase that was
    /// loaded with the stored key says nothing about another file, so only one typed here is tried.
    private func importKey(_ data: Data) async {
        let check = await SSHKeyCheck.run(data, passphrase: passphraseEdited ? normalizedSSHKeyPassphrase() : nil)
        keyCheck = check
        if let problem = check.problem, problem != .encryptedKeyUnsupported {
            reportKeyImportFailure(problem)
            return
        }
        keyData = data
        keyPicked = true
        if !passphraseEdited { sshKeyPassphrase = "" }
        keyImportError = check.problem == nil ? nil : "Encrypted private key imported. Enter its passphrase to save it."
    }

    /// The row above still shows the key it had, so the message says that this one is not the file just picked.
    private func reportKeyImportFailure(_ error: any Error) {
        Logger.ui.error("Key import failed: \(error.localizedDescription)")
        let kept = keyData == nil ? "" : " The key loaded before is unchanged."
        keyImportError = "Key import failed: \(error.localizedDescription)\(kept)"
    }

    /// Checks the key with a typed passphrase once typing pauses, so a wrong one is shown here and saving
    /// has the answer already. Saving earlier checks it then.
    private func checkEditedPassphrase() async {
        guard passphraseEdited || keyPicked, let data = keyData, let passphrase = normalizedSSHKeyPassphrase()
        else { return }
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        let check = await SSHKeyCheck.run(data, passphrase: passphrase)
        guard !Task.isCancelled, data == keyData else { return }
        keyCheck = check
        keyImportError = check.problem?.localizedDescription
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

    private var storedCredentialName: String {
        if case .password = storedAuth.method { return "password" }
        return "private key"
    }

    private var hasUnsavedChanges: Bool {
        // A key file that is still being checked would be lost without a word.
        !isDiscarded
            && (isCheckingKey
                || ServerDetailLeavePolicy.hasUnsavedChanges(
                    in: draft, savedServers: settings.servers, isDemoMode: settings.isDemoMode,
                    demoServerID: settings.demoServerID))
    }

    private var deletesStoredCredential: Bool {
        authChoice == .none && storedAuth.method != .none
    }

    /// Deleting the stored password or key asks first.
    private func save() {
        if deletesStoredCredential {
            showCredentialDeletion = true
        } else {
            persist()
        }
    }

    /// A connection uses the saved server, so what is on screen is saved first. False when that failed or needs
    /// an answer; nothing connects then.
    private func saveBeforeConnecting() -> Bool {
        guard hasUnsavedChanges else { return true }
        // Saved now, the key that is being checked would be left out.
        guard !isCheckingKey else { return false }
        guard !deletesStoredCredential else {
            showCredentialDeletion = true
            return false
        }
        return persist()
    }

    /// True when everything on the screen is saved.
    @discardableResult
    private func persist() -> Bool {
        // The draft still holds the key from before the import that is being checked.
        guard !isCheckingKey else { return false }
        // The view only gathers inputs: ServerDetailLeavePolicy decides what is saved (nothing
        // after a delete or for the demo server in demo mode) and ServerDetailAuthPolicy makes
        // the one auth decision, re-validating any key with the passphrase in the field now.
        guard let edit = ServerDetailLeavePolicy.settingsEdit(
            for: draft,
            savedServers: settings.servers,
            isDemoMode: settings.isDemoMode,
            demoServerID: settings.demoServerID,
            keyOpens: { data, passphrase in
                if let keyCheck, keyCheck.isFor(data, passphrase: passphrase) { return keyCheck.problem == nil }
                return (try? validatePrivateKeyData(data, passphrase: passphrase)) != nil
            },
            readKeyFile: { path in try? Data(contentsOf: URL(fileURLWithPath: path)) }
        ), let attempt = setup.saveSettingsEdit(edit) else { return true }
        // The one credential commit: the row is saved before any Keychain item it stops referencing
        // goes and before the sudo item it reads is overwritten; a failed row save removes only the
        // items written for it and keeps the draft. The screen then says so and offers Retry.
        let rowSaved = settings.commitServerCredentials(
            attempt.server, secretChanged: attempt.secretChanged, sudoChanged: attempt.sudoChanged,
            signInIncomplete: attempt.problems.contains(where: \.keepsEarlierSignIn))
        guard let result = setup.finishSettingsSave(attempt, rowSaved: rowSaved) else {
            saveStatus = .failed
            showSaveProblem = true
            return false
        }
        saveStatus = result.problems.isEmpty ? .saved : .incomplete(result.problems)
        showSaveProblem = saveStatus.isProblem

        portText = result.portText
        hasSavedPassword = result.hasSavedPassword
        hasSavedSudoPassword = result.hasSavedSudoPassword
        shouldClearSavedSudoPassword = result.shouldClearSavedSudoPassword
        workingServer = result.server
        openedServer = result.server
        groupText = result.server.groupName ?? ""
        tagsText = ServerMetadataPolicy.joinedTags(result.server.tags)
        storedAuth = ServerDetailStoredAuth(server: result.server, saved: setup.savedCredentialState(for: result.server))
        // What was saved leaves its field; what was not stays there to be corrected.
        if result.committedAuth {
            password = ""
            keyPicked = false
            passphraseEdited = false
            keyImportError = nil
        }
        if !result.problems.contains(.sudoWriteFailed) { savedSudoPassword = "" }
        return result.problems.isEmpty
    }

    /// Everything on the screen that a save writes.
    private var draft: ServerDetailFormState {
        var server = workingServer
        server.groupName = ServerMetadataPolicy.normalizeGroup(groupText)
        server.tags = ServerMetadataPolicy.parseTags(tagsText)
        return ServerDetailFormState(
            workingServer: server,
            openedServer: openedServer,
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
        )
    }

    /// A tap asks for confirmation before the saved sudo password is read. The dialog names the saved profile
    /// the command runs on, not unsaved form edits.
    private func handlePowerActionTap(_ action: ServerPowerAction) {
        switch ActionConfirmationPolicy.powerRoute(
            action: action.rawValue, savedServer: settings.powerTargetName)
        {
        case .confirm(let confirmation):
            pendingPowerConfirmation = PendingPowerConfirmation(
                action: action,
                pending: PendingPowerAction(
                    serverID: settings.powerTargetID, action: action.rawValue, confirmation: confirmation))
        case .run:
            break
        }
    }

    /// Confirming re-checks the server the prompt named before the saved sudo password is read or the password
    /// sheet opens. A saved password skips only the password entry.
    private func confirmPowerAction(_ confirmed: PendingPowerConfirmation) {
        switch confirmed.pending.confirmOutcome(
            activeServerID: settings.powerTargetID)
        {
        case .dismiss:
            pendingPowerConfirmation = nil
            return
        case .proceed:
            break
        }
        selectedPowerAction = confirmed
        Task {
            if let saved = await settings.getSudoPassword() {
                performPowerAction(confirmed, sudoPassword: saved, passwordIsTyped: false)
            } else {
                let notice = await settings.sudoPromptNotice()
                await MainActor.run {
                    powerPromptNotice = notice
                    showPowerActionAlert = true
                }
            }
        }
    }

    private func performPowerAction(
        _ confirmed: PendingPowerConfirmation,
        sudoPassword: String,
        passwordIsTyped: Bool
    ) {
        isPowerActionInProgress = true
        powerActionResult = nil

        Task {
            let result = await settings.serverPowerAction(
                confirmed.action, expectedServerID: confirmed.pending.serverID, sudoPassword: sudoPassword,
                passwordIsTyped: passwordIsTyped)
            // The sheet opens again only when another password can help; every other refusal stays a plain error.
            var asksForPassword = false
            var notice: String?
            switch result {
            case .success(let message):
                powerActionResult = PowerActionResult(text: "✓ \(message)", color: DS.success)
            case .failure(let error):
                powerActionResult = PowerActionResult(text: "✗ \(error)", color: DS.destructive)
            case .unknown(let error):
                powerActionResult = PowerActionResult(text: error, color: DS.warning)
            case .sudoRefused(let failure, let error):
                powerActionResult = PowerActionResult(text: "✗ \(error)", color: DS.destructive)
                asksForPassword = !passwordIsTyped && SudoPasswordPolicy.passwordCanHelp(failure)
                if asksForPassword { notice = await settings.sudoPromptNotice(afterRejection: true) }
            }
            isPowerActionInProgress = false
            if asksForPassword && confirmed.pending.isCurrent(shownServerID: settings.powerTargetID) {
                powerPromptNotice = notice
                showPowerActionAlert = true
                selectedPowerAction = confirmed
            } else {
                selectedPowerAction = nil
            }
        }
    }

    /// Also one that was sent before this screen opened, or from another screen.
    private var runningAction: RunningAction? { settings.runningAction(on: workingServer.id) }

    private var powerPromptMessage: String {
        let action = selectedPowerAction?.action.displayName.lowercased() ?? "perform this action"
        let request = "Enter your sudo password to confirm: \(action). This action cannot be undone."
        return [powerPromptNotice, request].compactMap { $0 }.joined(separator: " ")
    }

    private func powerActionIconColor(_ action: ServerPowerAction) -> Color {
        switch action {
        case .reboot: return DS.warning
        case .shutdown: return DS.destructive
        case .poweroff: return DS.destructive
        }
    }

}
