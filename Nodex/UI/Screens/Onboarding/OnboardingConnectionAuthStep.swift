import SwiftUI
import NodexCore

// MARK: - Connection Auth Step

struct ConnectionAuthStep: View {
    let animationTrigger: Int
    @Binding var draft: ServerDraft
    @Binding var authTestRunning: Bool
    @Binding var authTestStatus: String?
    @Binding var authTestSucceeded: Bool
    @Binding var testPassed: Bool
    @Binding var preflightReport: OnboardingPreflightReport?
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
                bottom: AppSpacing.l,
                trailing: DS.screenPadding
            ),
            ignoreKeyboard: false,
            content: {
                VStack(spacing: DS.sectionSpacing) {
                    // MARK: Authentication card
                    VStack(alignment: .leading, spacing: AppSpacing.s) {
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
                                    preflightReport = nil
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
                                    preflightReport = nil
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
                    VStack(alignment: .leading, spacing: AppSpacing.s) {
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
                                .font(DS.rowSubtitleFont)
                                .foregroundStyle(DS.textSecondary)

                                CardDivider()

                                Toggle(isOn: $draft.tmuxEnabled) {
                                    VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                                        Text("Use tmux workspace")
                                            .font(DS.rowTitleFont)
                                            .foregroundStyle(DS.textPrimary)
                                        Text("Keeps a remote session available when Nodex reconnects.")
                                            .font(DS.rowSubtitleFont)
                                            .foregroundStyle(DS.textSecondary)
                                    }
                                }
                                .tint(DS.accentPrimary)
                                .accessibilityIdentifier("onboarding.tmuxWorkspace")
                                .onChange(of: draft.tmuxEnabled) { _, _ in
                                    testPassed = false
                                    preflightReport = nil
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

                    if let preflightReport {
                        VStack(alignment: .leading, spacing: AppSpacing.s) {
                            DSSectionHeader(title: "Server checks")
                            ForEach(Array(preflightReport.items.enumerated()), id: \.offset) { _, item in
                                OnboardingInlineNotice(
                                    text: item.message,
                                    kind: noticeKind(for: item.severity)
                                )
                            }
                        }
                        .staggeredReveal(index: 3, trigger: animationTrigger)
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
                        .background(DS.cardFill, in: RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous)
                                .strokeBorder(DS.strokeSubtle, lineWidth: 0.75)
                        )
                        .staggeredReveal(index: 3, trigger: animationTrigger)
                    }
                }
            },
            bottomBar: {
                VStack(spacing: AppSpacing.s) {
                    if authTestRunning {
                        Button("Cancel & Show Log") {
                            authTask?.cancel()
                            authTask = nil
                            authTestRunning = false
                            authTestStatus = "Cancelled."
                            preflightReport = nil
                            // The cancelled test's server, as ServerSetupCoordinator builds its config (D74).
                            let log = SSHDiagnosticLog.shared.dump(
                                host: draft.normalizedHost,
                                port: ServerInputNormalizer.clampedPort(draft.port),
                                username: draft.normalizedUsername
                            )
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
                        loadingTitle: "Testing Connection",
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
        .animation(DS.springSnappy, value: testPassed)
    }

    private var shouldCompleteWithoutTesting: Bool {
        draft.authChoice == .none
    }

    private var primaryTitle: String {
        if shouldCompleteWithoutTesting || testPassed {
            return "Continue"
        }
        return "Test Connection"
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
                preflightReport = nil
                authTestStatus = nil
                authTestSucceeded = false
            }
        case .sshKey:
            VStack(alignment: .leading, spacing: AppSpacing.m) {
                if let data = draft.keyData {
                    HStack(spacing: AppSpacing.s + 2) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(DS.success)
                            .font(DS.rowTitleFont)
                        Text("Key imported (\(data.count) bytes)")
                            .font(DS.rowTitleFont)
                            .foregroundStyle(DS.textPrimary)
                            .accessibilityIdentifier("onboarding.importedKey")
                        Spacer()
                        Button("Remove") {
                            draft.keyData = nil
                            draft.sshKeyPassphrase = ""
                            keyImportError = nil
                            testPassed = false
                            preflightReport = nil
                            authTestStatus = nil
                            authTestSucceeded = false
                        }
                        .font(DS.rowTitleFont)
                        .foregroundStyle(DS.destructive)
                        .accessibilityIdentifier("onboarding.removeKey")
                    }
                    .padding(.horizontal, AppSpacing.l)
                    .frame(height: AppLayout.buttonHeight)
                    .background(
                        DS.surfaceSecondary,
                        in: RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous)
                            .stroke(DS.strokeSubtle, lineWidth: 1)
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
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
                    preflightReport = nil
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
                            preflightReport = nil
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
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
        }
    }

    private func cleanStatusText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "✓", with: "")
            .replacingOccurrences(of: "✔", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func noticeKind(for severity: OnboardingPreflightSeverity) -> OnboardingInlineNotice.Kind {
        switch severity {
        case .ready:
            return .success
        case .info:
            return .info
        case .warning:
            return .error
        }
    }
}
