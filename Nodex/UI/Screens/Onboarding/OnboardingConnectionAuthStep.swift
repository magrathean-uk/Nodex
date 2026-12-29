import SwiftUI
import NodexCore

// MARK: - Test Result

/// Everything the screens show about one connection test. It is replaced as a whole, so a status, a list of
/// limits or a log never outlives the details it belongs to.
struct OnboardingTestResult {
    var isRunning = false
    var status: String?
    var tone = OnboardingStatusTone.neutral
    var passed = false
    var preflightReport: OnboardingPreflightReport?
    /// The connection log, shown after a failure so that the user can report it.
    var log: String?
}

/// A text compared as the bytes that SSH sends. Two spellings of "é" are equal as text, but another user name or
/// password for the server, so an edit from one to the other ends the test as well.
struct SentText: Equatable {
    private let bytes: Data

    init(_ text: String) {
        bytes = Data(text.utf8)
    }
}

// MARK: - Connection Auth Step

struct ConnectionAuthStep: View {
    let animationTrigger: Int
    @Binding var draft: ServerDraft
    @Binding var test: OnboardingTestResult
    @Binding var keyImportError: String?
    let isCheckingKey: Bool
    @Binding var keyNeedsPassphrase: Bool
    /// Stops the running test and clears the last result.
    let onEdit: () -> Void
    /// The key was removed or chosen elsewhere, or another method was: a file that is still being read is not wanted.
    let onKeyChoice: () -> Void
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
                    LabeledContent("Server") {
                        Text(verbatim: draft.endpointText)
                            .accessibilityIdentifier("onboarding.endpoint")
                    }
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
                    // Saving trims the name; that is not another user.
                    .onChange(of: SentText(ServerInputNormalizer.username(draft.username))) {
                        onEdit()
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
                        onKeyChoice()
                        onEdit()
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
                        onEdit()
                    }
                }

                if let status = test.status {
                    Card {
                        OnboardingInlineNotice(
                            text: cleanStatusText(status),
                            kind: statusKind,
                            isVerbatim: true
                        )
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("onboarding.authStatus")
                        .accessibilityLabel(cleanStatusText(status))
                        if !test.isRunning, !test.passed {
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

                if let log = test.log, !log.isEmpty {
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
                    if test.isRunning {
                        Button("Cancel & Show Log") {
                            onEdit()
                            let log = cancelledTestLog()
                            test.status = OnboardingStatusPolicy.cancelledHeadline
                            test.log = log.isEmpty ? "(No log captured. The connection may not have started.)" : log
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("onboarding.cancelShowLog")
                    }
                    OnboardingBottomBar(
                        primaryTitle: primaryTitle,
                        primaryDisabled: primaryDisabled,
                        isLoading: test.isRunning,
                        loadingTitle: "Testing Connection",
                        onPrimary: {
                            if shouldCompleteWithoutTesting || test.passed {
                                onComplete()
                            } else {
                                onTest()
                            }
                        }
                    )
                }
            }
        )
        .animation(DS.springSnappy, value: test.passed)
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
        OnboardingContinuationPolicy.primaryTitle(credential: credential, testPassed: test.passed)
    }

    private var primaryDisabled: Bool {
        test.isRunning || !draft.canAttemptAuthenticatedConnection
    }

    /// Why the primary action is unavailable, shown beside it. Nil while a test is running.
    private var disabledReason: String? {
        guard !test.isRunning else { return nil }
        return OnboardingContinuationPolicy.disabledReason(
            hasHost: !draft.normalizedHost.isEmpty,
            hasUsername: !draft.normalizedUsername.isEmpty,
            credential: credential
        )
    }

    private var checkedPresentation: OnboardingStatusPresentation? {
        test.preflightReport.map { OnboardingStatusPolicy.checked(connectedHeadline: "", report: $0) }
    }

    private var statusKind: OnboardingInlineNotice.Kind {
        switch test.tone {
        case .neutral: return .info
        case .success: return .success
        case .error: return .error
        }
    }

    @ViewBuilder
    private var authFields: some View {
        switch draft.authChoice {
        case .password:
            LabeledContent("Password") {
                NoAutofillSecureField(text: $draft.password, placeholder: "Password")
                    .accessibilityIdentifier("onboarding.password")
            }
            .onChange(of: SentText(draft.password)) {
                onEdit()
            }
        case .sshKey:
            if let data = draft.keyData {
                LabeledContent {
                    Button("Remove", role: .destructive) {
                        onKeyChoice()
                        draft.keyData = nil
                        draft.sshKeyPassphrase = ""
                        keyImportError = nil
                        keyNeedsPassphrase = false
                        onEdit()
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
            .onChange(of: SentText(draft.sshKeyPassphrase)) {
                keyImportError = nil
                onEdit()
            }

            Button {
                onImportKey()
            } label: {
                Label(importKeyTitle, systemImage: "key.fill")
            }
            .disabled(isCheckingKey)
            .accessibilityIdentifier("onboarding.importKey")

            Button {
                showKeyLibraryPicker = true
            } label: {
                Label("Choose from Library", systemImage: "key.horizontal")
            }
            .accessibilityIdentifier("onboarding.chooseKeyLibrary")
            .sheet(isPresented: $showKeyLibraryPicker) {
                KeyLibraryPickerSheet { data, passphrase in
                    onKeyChoice()
                    draft.keyData = data
                    draft.sshKeyPassphrase = passphrase
                    keyImportError = nil
                    keyNeedsPassphrase = false
                    onEdit()
                    showKeyLibraryPicker = false
                }
            }

            // Gone once a passphrase is typed; the test says whether it is the right one.
            if keyNeedsPassphrase, draft.sshKeyPassphrase.isEmpty {
                OnboardingInlineNotice(
                    text: "Encrypted private key imported. Enter its passphrase to continue.",
                    kind: .info
                )
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("onboarding.keyPassphraseNotice")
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

    private var importKeyTitle: String {
        if isCheckingKey { return "Checking Key…" }
        return draft.keyData == nil ? "Import Private Key" : "Replace Key"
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
