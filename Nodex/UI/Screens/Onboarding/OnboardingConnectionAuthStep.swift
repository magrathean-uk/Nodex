import SwiftUI

// MARK: - Connection Auth Step

struct ConnectionAuthStep: View {
    let animationTrigger: Int
    @Binding var draft: ServerDraft
    @Binding var authTestRunning: Bool
    @Binding var authTestStatus: String?
    @Binding var authTestSucceeded: Bool
    @Binding var testPassed: Bool
    @Binding var isDocumentPickerPresented: Bool
    @Binding var keyImportError: String?
    @Binding var sshDiagLog: String?
    @Binding var authTask: Task<Void, Never>?

    let onTest: () -> Void
    let onImportKey: () -> Void
    let onComplete: () -> Void

    enum AuthField: Hashable {
        case username, password, sudo
    }
    @FocusState private var focusedField: AuthField?
    @State private var showKeyLibraryPicker = false

    var body: some View {
        OnboardingContainer(
            title: "Authentication",
            subtitle: "Add credentials and test the connection before first sync.",
            progress: (current: 2, total: 2),
            scrolls: true,
            contentPadding: EdgeInsets(
                top: 0,
                leading: DS.screenPadding,
                bottom: 16,
                trailing: DS.screenPadding
            ),
            ignoreKeyboard: false,
            content: {
                VStack(spacing: DS.sectionSpacing) {
                    authIntroCard
                    // MARK: Authentication card
                    VStack(alignment: .leading, spacing: 8) {
                        DSSectionHeader(title: "Credentials")
                        Card {
                            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                                // Username
                                InputField(
                                    label: "Username",
                                    isFocused: focusedField == .username
                                ) {
#if os(iOS)
                                    NoAutofillTextField(
                                        text: $draft.username,
                                        placeholder: "root",
                                        keyboardType: .asciiCapable
                                    )
                                    .accessibilityIdentifier("onboarding.username")
#else
                                    NoAutofillTextField(
                                        text: $draft.username,
                                        placeholder: "root"
                                    )
                                    .accessibilityIdentifier("onboarding.username")
#endif
                                }
                                .onChange(of: draft.username) { _, _ in
                                    testPassed = false
                                    authTestStatus = nil
                                    authTestSucceeded = false
                                }

                                // Auth method picker
                                AppSegmentedControl(
                                    selection: $draft.authChoice,
                                    options: ServerDraft.AuthChoice.allCases
                                ) { choice in
                                    switch choice {
                                    case .password: return "Password"
                                    case .sshKey: return "SSH Key"
                                    case .none: return "Later"
                                    }
                                }
                                .onChange(of: draft.authChoice) {
                                    testPassed = false
                                    authTestStatus = nil
                                    authTestSucceeded = false
                                }

                                // Conditional auth fields
                                authFields
                            }
                            .padding(DS.cardPadding)
                        }
                    }
                    .staggeredReveal(index: 0, trigger: animationTrigger)

                    // MARK: Advanced (Optional) card
                    VStack(alignment: .leading, spacing: 8) {
                        DSSectionHeader(title: "Advanced (Optional)")
                        Card {
                            VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                                InputField(
                                    label: "Sudo Password",
                                    isFocused: focusedField == .sudo
                                ) {
                                    NoAutofillSecureField(
                                        text: $draft.sudoPassword,
                                        placeholder: "Leave empty to skip"
                                    )
                                    .accessibilityIdentifier("onboarding.sudoPassword")
                                }

                                Text(
                                    "Provide your sudo password to enable journal access, service management, and other privileged commands."
                                )
                                .font(.caption)
                                .foregroundStyle(DS.textSecondary)

                                CardDivider()

                                Toggle(isOn: $draft.tmuxEnabled) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Use tmux workspace")
                                            .font(DS.rowTitleFont)
                                            .foregroundStyle(DS.textPrimary)
                                        Text("Keeps a remote session available when Nodex reconnects.")
                                            .font(DS.rowSubtitleFont)
                                            .foregroundStyle(DS.textSecondary)
                                    }
                                }
                                .tint(Color(white: 0.45))
                                .accessibilityIdentifier("onboarding.tmuxWorkspace")
                                .onChange(of: draft.tmuxEnabled) { _, _ in
                                    testPassed = false
                                    authTestStatus = nil
                                    authTestSucceeded = false
                                }
                            }
                            .padding(DS.cardPadding)
                        }
                    }
                    .staggeredReveal(index: 1, trigger: animationTrigger)

                    // Status notice
                    if let status = authTestStatus {
                        OnboardingInlineNotice(
                            text: cleanStatusText(status),
                            kind: authTestSucceeded ? .success : .error,
                            isVerbatim: true
                        )
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("onboarding.authStatus")
                        .accessibilityLabel(cleanStatusText(status))
                        .staggeredReveal(index: 2, trigger: animationTrigger)
                    }

                    // SSH diagnostic log (shown after failure so user can report it)
                    if let log = sshDiagLog, !log.isEmpty {
                        ScrollView {
                            Text(log)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(DS.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(DS.cardPadding)
                        }
                        .frame(maxHeight: 220)
                        .background(DS.cardFill)
                        .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius))
                        .staggeredReveal(index: 3, trigger: animationTrigger)
                    }
                }
            },
            bottomBar: {
                VStack(spacing: 8) {
                    if authTestRunning {
                        Button("Cancel & Show Log") {
                            authTask?.cancel()
                            authTask = nil
                            authTestRunning = false
                            authTestStatus = "Cancelled."
                            let log = SSHDiagnosticLog.shared.dump()
                            sshDiagLog = log.isEmpty ? "(no log captured — connection may not have started)" : log
                        }
                        .foregroundStyle(DS.textSecondary)
                        .font(DS.metricLabelFont)
                        .accessibilityIdentifier("onboarding.cancelShowLog")
                    }
                    OnboardingBottomBar(
                        primaryTitle: primaryTitle,
                        primaryDisabled: primaryDisabled,
                        isLoading: authTestRunning,
                        onPrimary: {
                            if shouldCompleteWithoutTesting || testPassed {
                                onComplete()
                            } else {
                                onTest()
                            }
                        }
                    )
                }
            }
        )
        .animation(.default, value: testPassed)
    }

    private var authIntroCard: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Secure SSH access")
                    .font(DS.sectionFont)
                    .foregroundStyle(DS.textPrimary)
                Text("Use password or private key. You can also save the server now and finish auth later in Settings.")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            Image(systemName: "lock.shield.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(DS.textSecondary)
                .frame(width: 42, height: 42)
                .background(Color.primary.opacity(0.18), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(DS.cardPadding)
        .glassCard(padding: 0)
    }


    private var shouldCompleteWithoutTesting: Bool {
        draft.authChoice == .none
    }

    private var primaryTitle: String {
        if shouldCompleteWithoutTesting {
            return "Save for Later"
        }
        return testPassed ? "Finish & Connect" : "Test Connection"
    }

    private var primaryDisabled: Bool {
        authTestRunning || !draft.canAttemptAuthenticatedConnection
    }

    @ViewBuilder
    private var authFields: some View {
        switch draft.authChoice {
        case .password:
            InputField(
                label: "Password",
                isFocused: focusedField == .password
            ) {
                NoAutofillSecureField(text: $draft.password, placeholder: "Password")
                    .accessibilityIdentifier("onboarding.password")
            }
            .onChange(of: draft.password) {
                testPassed = false
                authTestStatus = nil
                authTestSucceeded = false
            }
        case .sshKey:
            VStack(alignment: .leading, spacing: 12) {
                if let data = draft.keyData {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(DS.textSecondary)
                            .font(.body)
                        Text("Key imported (\(data.count) bytes)")
                            .font(.subheadline)
                            .foregroundStyle(DS.textPrimary)
                            .accessibilityIdentifier("onboarding.importedKey")
                        Spacer()
                        Button("Remove") {
                            draft.keyData = nil
                            draft.sshKeyPassphrase = ""
                            keyImportError = nil
                            testPassed = false
                            authTestStatus = nil
                            authTestSucceeded = false
                        }
                        .font(.subheadline)
                        .foregroundStyle(DS.textSecondary)
                        .accessibilityIdentifier("onboarding.removeKey")
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 52)
                    .background(DS.surfaceSecondary,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(DS.strokeSubtle, lineWidth: 1)
                    )
                }

                InputField(label: "Key Passphrase") {
                    NoAutofillSecureField(
                        text: $draft.sshKeyPassphrase,
                        placeholder: "Only for encrypted keys"
                    )
                    .accessibilityIdentifier("onboarding.keyPassphrase")
                }
                .onChange(of: draft.sshKeyPassphrase) {
                    testPassed = false
                    authTestStatus = nil
                    authTestSucceeded = false
                }

                Button {
                    onImportKey()
                } label: {
                    Label(
                        draft.keyData == nil ? "Import Private Key" : "Replace Key",
                        systemImage: "key.fill"
                    )
                }
                .buttonStyle(DSSecondaryButtonStyle())
                .accessibilityIdentifier("onboarding.importKey")

                Button {
                    showKeyLibraryPicker = true
                } label: {
                    Label("Choose from Library", systemImage: "key.horizontal")
                }
                .buttonStyle(DSSecondaryButtonStyle())
                .accessibilityIdentifier("onboarding.chooseKeyLibrary")
                .sheet(isPresented: $showKeyLibraryPicker) {
                    KeyLibraryPickerSheet { record in
                        if let data = SSHKeyStore.shared.keyData(for: record) {
                            draft.keyData = data
                            draft.sshKeyPassphrase = SSHKeyStore.shared.passphrase(for: record) ?? ""
                            keyImportError = nil
                            testPassed = false
                            authTestStatus = nil
                            authTestSucceeded = false
                        }
                        showKeyLibraryPicker = false
                    }
                }

                if let error = keyImportError {
                    OnboardingInlineNotice(text: error, kind: .error, isVerbatim: true)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("onboarding.authStatus")
                        .accessibilityLabel(error)
                }
            }
        case .none:
            Text("Credentials can be added later in Settings.")
                .font(.subheadline)
                .foregroundStyle(DS.textSecondary)
        }
    }

    private func cleanStatusText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "✓", with: "")
            .replacingOccurrences(of: "✔", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
