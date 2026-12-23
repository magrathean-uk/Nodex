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
    /// The diagnostic log of the server the running test captured, not the edited draft's (D75).
    let cancelledTestLog: () -> String

    let onTest: () -> Void
    let onImportKey: () -> Void
    let onComplete: () -> Void

    @State private var showKeyLibraryPicker = false

    var body: some View {
        OnboardingContainer(
            title: "Authentication",
            subtitle: "Add credentials and test the connection before first sync.",
            ignoreKeyboard: false,
            content: {
                Card(title: "Credentials") {
                    LabeledContent("Username") {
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

                    authFields
                }

                Card(
                    title: "Advanced (Optional)",
                    footer: "Provide your sudo password to enable journal access, service management, and other privileged commands."
                ) {
                    LabeledContent("Sudo Password") {
                        NoAutofillSecureField(
                            text: $draft.sudoPassword,
                            placeholder: "Leave empty to skip"
                        )
                        .accessibilityIdentifier("onboarding.sudoPassword")
                    }

                    Toggle(isOn: $draft.tmuxEnabled) {
                        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                            Text("Use tmux workspace")
                                .foregroundStyle(DS.textPrimary)
                            Text("Keeps a remote session available when Nodex reconnects.")
                                .font(.subheadline)
                                .foregroundStyle(DS.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("onboarding.tmuxWorkspace")
                    .onChange(of: draft.tmuxEnabled) { _, _ in
                        testPassed = false
                        preflightReport = nil
                        authTestStatus = nil
                        authTestSucceeded = false
                    }
                }

                if let status = authTestStatus {
                    Card {
                        OnboardingInlineNotice(
                            text: cleanStatusText(status),
                            kind: statusKind(for: status),
                            isVerbatim: true
                        )
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("onboarding.authStatus")
                        .accessibilityLabel(cleanStatusText(status))
                        if !authTestRunning, !authTestSucceeded {
                            ContactSupportLink()
                        }
                    }
                }

                if let presentation = checkedPresentation, !presentation.findings.isEmpty || presentation.recovery != nil {
                    Card(title: presentation.recovery == nil ? "Optional limits" : "Before you continue") {
                        if let recovery = presentation.recovery {
                            Text(recovery)
                                .foregroundStyle(DS.textPrimary)
                                .accessibilityIdentifier("onboarding.recovery")
                        }
                        ForEach(Array(presentation.findings.enumerated()), id: \.offset) { _, item in
                            OnboardingInlineNotice(
                                text: item.message,
                                kind: noticeKind(for: item.severity)
                            )
                        }
                    }
                }

                // SSH diagnostic log (shown after failure so user can report it)
                if let log = sshDiagLog, !log.isEmpty {
                    Card(title: "Connection log") {
                        Text(log)
                            .font(.caption2.monospaced())
                            .foregroundStyle(DS.textSecondary)
                            .textSelection(.enabled)
                    }
                }
            },
            bottomBar: {
                VStack(spacing: AppSpacing.s) {
                    if let reason = disabledReason {
                        Text(reason)
                            .font(.footnote)
                            .foregroundStyle(DS.textSecondary)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("onboarding.disabledReason")
                    } else if shouldCompleteWithoutTesting {
                        Text(OnboardingContinuationPolicy.deferredExplanation)
                            .font(.footnote)
                            .foregroundStyle(DS.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    if authTestRunning {
                        Button("Cancel & Show Log") {
                            authTask?.cancel()
                            authTask = nil
                            authTestRunning = false
                            authTestStatus = OnboardingStatusPolicy.cancelledHeadline
                            preflightReport = nil
                            let log = cancelledTestLog()
                            sshDiagLog = log.isEmpty ? "(no log captured — connection may not have started)" : log
                        }
                        .buttonStyle(.borderless)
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

    private var credential: OnboardingContinuationPolicy.Credential {
        switch draft.authChoice {
        case .password: return .password(isEmpty: draft.password.isEmpty)
        case .sshKey: return .key(isImported: draft.keyData != nil)
        case .none: return .later
        }
    }

    private var primaryTitle: String {
        OnboardingContinuationPolicy.primaryTitle(credential: credential, testPassed: testPassed)
    }

    private var primaryDisabled: Bool {
        authTestRunning || !draft.canAttemptAuthenticatedConnection
    }

    /// Why the primary action is unavailable, shown beside it. Nil while a test is running.
    private var disabledReason: String? {
        guard !authTestRunning else { return nil }
        return OnboardingContinuationPolicy.disabledReason(
            hasHost: !draft.normalizedHost.isEmpty,
            hasUsername: !draft.normalizedUsername.isEmpty,
            credential: credential
        )
    }

    private var checkedPresentation: OnboardingStatusPresentation? {
        preflightReport.map { OnboardingStatusPolicy.checked(connectedHeadline: "", report: $0) }
    }

    /// Progress and cancellation are neutral; only a failed or blocked check looks like an error.
    private func statusKind(for status: String) -> OnboardingInlineNotice.Kind {
        if authTestRunning
            || status == OnboardingStatusPolicy.cancelledHeadline
            || status == OnboardingStatusPolicy.checkingHeadline
            || status == OnboardingStatusPolicy.checkingToolsHeadline
        {
            return .info
        }
        return authTestSucceeded ? .success : .error
    }

    @ViewBuilder
    private var authFields: some View {
        switch draft.authChoice {
        case .password:
            LabeledContent("Password") {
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
            if let data = draft.keyData {
                LabeledContent {
                    Button("Remove", role: .destructive) {
                        draft.keyData = nil
                        draft.sshKeyPassphrase = ""
                        keyImportError = nil
                        testPassed = false
                        preflightReport = nil
                        authTestStatus = nil
                        authTestSucceeded = false
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("onboarding.removeKey")
                } label: {
                    Label {
                        Text("Key imported (\(data.count) bytes)")
                            .accessibilityIdentifier("onboarding.importedKey")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(DS.success)
                    }
                }
            }

            LabeledContent("Key Passphrase") {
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
            .accessibilityIdentifier("onboarding.importKey")

            Button {
                showKeyLibraryPicker = true
            } label: {
                Label("Choose from Library", systemImage: "key.horizontal")
            }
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
        case .none:
            Text("Credentials can be added later in Settings.")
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
            return .info
        }
    }
}
