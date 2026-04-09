import SwiftUI
import UniformTypeIdentifiers
import os

// MARK: - Onboarding Flow

struct OnboardingFlow: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(HostKeyPromptCenter.self) private var hostKeyPromptCenter
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    var onComplete: (HostConfig, Bool) -> Void
    private let hasExistingServers: Bool

    @State private var step: Step
    @State private var draft = ServerDraft.prefilled()
    @State private var portText = "22"
    @State private var authTestStatus: String?
    @State private var authTestRunning = false
    @State private var testPassed = false
    @State private var authTestSucceeded = false
    @State private var sshDiagLog: String?
    @State private var authTask: Task<Void, Never>?
    @State private var isDocumentPickerPresented = false
    @State private var keyImportError: String?
    @State private var pendingHostConfig: HostConfig?
    @State private var didCompleteOnboarding = false
    @State private var onboardingPrefetch: AppViewModel.OnboardingPrefetch?
    @State private var onboardingPrefetchKey: String?
    @State private var onboardingPrefetchTask: Task<Void, Never>?

    private enum Step: Int, CaseIterable {
        case welcome
        case connectionDetails
        case connectionAuth
        case subscription
    }

    init(onComplete: @escaping (HostConfig, Bool) -> Void, hasExistingServers: Bool) {
        self.onComplete = onComplete
        self.hasExistingServers = hasExistingServers
        self._step = State(initialValue: hasExistingServers ? .connectionDetails : .welcome)
    }

    var body: some View {
        let base = NavigationStack {
            stepContent
                .transition(stepTransition)
                .animation(stepAnimation, value: step)
        }

        let withToolbar = base.toolbar {
            toolbarContent
        }

#if os(iOS)
        let withNavChrome = withToolbar
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(DS.backgroundStart, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
#else
        let withNavChrome = withToolbar
#endif

        return withNavChrome
            .fileImporter(
                isPresented: $isDocumentPickerPresented,
                allowedContentTypes: [.data, .item, .text],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    importKey(from: url)
                case .failure(let error):
                    keyImportError = "Key import failed: \(error.localizedDescription)"
                }
            }
            .sheet(item: hostKeyPromptBinding) { prompt in
                HostKeyTrustPromptView(prompt: prompt)
            }
            .alert(item: hostKeyMismatchBinding) { alert in
                Alert(
                    title: Text("Host key changed"),
                    message: Text("""
The host key for \(alert.host):\(alert.port) has changed.
Old: \(alert.oldFingerprint)
New: \(alert.newFingerprint)
Verify the server before trusting the new key.
"""),
                    primaryButton: .destructive(Text("Forget saved key")) {
                        do {
                            try KnownHostsStore.shared.remove(
                                host: alert.host,
                                port: alert.port,
                                username: alert.username
                            )
                        } catch {
                            // Best-effort; user can retry.
                        }
                    },
                    secondaryButton: .cancel()
                )
            }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if let destination = toolbarBackDestination {
#if os(iOS)
            ToolbarItem(placement: .topBarLeading) {
                backButton(to: destination)
            }
#else
            ToolbarItem(placement: .automatic) {
                backButton(to: destination)
            }
#endif
        }
    }

    private var toolbarBackDestination: Step? {
        switch step {
        case .connectionAuth:
            return .connectionDetails
        case .subscription:
            return .connectionAuth
        case .connectionDetails:
            return hasExistingServers ? nil : .welcome
        case .welcome:
            return nil
        }
    }

    private var hostKeyPromptBinding: Binding<HostKeyTrustPrompt?> {
        Binding(
            get: { hostKeyPromptCenter.activePrompt },
            set: { newValue in
                if newValue == nil,
                   let current = hostKeyPromptCenter.activePrompt {
                    hostKeyPromptCenter.respondToPrompt(id: current.id, trust: false)
                }
            }
        )
    }

    private var hostKeyMismatchBinding: Binding<HostKeyMismatchAlert?> {
        Binding(
            get: { hostKeyPromptCenter.activeMismatch },
            set: { _ in hostKeyPromptCenter.clearMismatch() }
        )
    }

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .welcome:
            WelcomeStep(
                animationTrigger: step.rawValue,
                onContinue: {
                    withAnimation(stepAnimation) { step = .connectionDetails }
                },
                onDemoMode: {
                    viewModel.enableDemoMode()
                    completeOnboarding(with: AppViewModel.demoServerConfig)
                }
            )
        case .connectionDetails:
            ConnectionDetailsStep(
                animationTrigger: step.rawValue,
                draft: $draft,
                portText: $portText,
                authTestStatus: $authTestStatus,
                authTestSucceeded: $authTestSucceeded,
                testPassed: $testPassed,
                onContinue: {
                    withAnimation(stepAnimation) { step = .connectionAuth }
                }
            )
        case .connectionAuth:
            ConnectionAuthStep(
                animationTrigger: step.rawValue,
                draft: $draft,
                authTestRunning: $authTestRunning,
                authTestStatus: $authTestStatus,
                authTestSucceeded: $authTestSucceeded,
                testPassed: $testPassed,
                isDocumentPickerPresented: $isDocumentPickerPresented,
                keyImportError: $keyImportError,
                sshDiagLog: $sshDiagLog,
                authTask: $authTask,
                onTest: {
                    authTask?.cancel()
                    authTask = Task { await testAuthentication() }
                },
                onComplete: {
                    finishAndConnect()
                }
            )
        case .subscription:
            SubscriptionStep(
                animationTrigger: step.rawValue,
                onContinue: {
                    guard let config = pendingHostConfig else { return }
                    completeOnboarding(with: config)
                }
            )
        }
    }

    private var stepTransition: AnyTransition {
        .opacity.combined(with: .move(edge: .trailing))
    }

    private var stepAnimation: Animation {
        .spring(response: 0.45, dampingFraction: 0.9)
    }

    private func backButton(to destination: Step) -> some View {
        Button(action: {
            withAnimation(stepAnimation) { step = destination }
        }) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.backward")
                Text("Back")
            }
        }
    }

    private func normalizedSSHKeyPassphrase() -> String? {
        let trimmed = draft.sshKeyPassphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func testAuthentication() async {
        if viewModel.isDemoMode {
            authTestRunning = true
            authTestStatus = "Demo mode: connection simulated"
            authTestSucceeded = false
            testPassed = false
            defer { authTestRunning = false }
            try? await Task.sleep(nanoseconds: 350_000_000)
            authTestStatus = "Demo connection ready"
            testPassed = true
            authTestSucceeded = true
            viewModel.triggerHaptic(.success)
            return
        }

        if draft.authChoice == .sshKey && draft.keyData == nil {
            authTestStatus = "Select a private key before testing."
            authTestSucceeded = false
            testPassed = false
            viewModel.triggerHaptic(.warning)
            return
        }

        if let issue = draftValidationIssue(requireCredentials: true) {
            authTestStatus = issue
            authTestSucceeded = false
            testPassed = false
            viewModel.triggerHaptic(.warning)
            return
        }

        guard let (config, tempID) = authTestConfig() else { return }

        do {
            switch draft.authChoice {
            case .password:
                if let data = draft.password.data(using: .utf8) {
                    try KeychainHelper.save(id: tempID, data: data)
                }
            case .sshKey:
                if let data = draft.keyData {
                    try KeychainHelper.save(id: tempID, data: data)
                    if let passphrase = normalizedSSHKeyPassphrase() {
                        try KeychainHelper.save(
                            id: KeychainID.passphraseCompanion(for: tempID),
                            string: passphrase
                        )
                    } else {
                        KeychainHelper.delete(id: KeychainID.passphraseCompanion(for: tempID))
                    }
                }
            case .none:
                break
            }
        } catch {
            authTestStatus = "✗ Setup failed: \(error.localizedDescription)"
            return
        }

        authTestRunning = true
        authTestStatus = "Connecting…"
        authTestSucceeded = false
        testPassed = false

        defer {
            KeychainHelper.delete(id: tempID)
            KeychainHelper.delete(id: KeychainID.passphraseCompanion(for: tempID))
            authTestRunning = false
        }

        do {
            // Test connection
            _ = try await SSHClient.shared.executeDirectWithRetry(
                on: config,
                rawCommand: "echo ok",
                maxRetries: 1,
                timeout: 12
            )

            // Detect distro (best-effort)
            if let osRelease = try? await SSHClient.shared.executeDirect(
                on: config, command: .detectDistro, timeout: 10)
            {
                switch detectDistro(from: osRelease) {
                case .supported(let detected):
                    draft.distro = detected
                    authTestStatus = "Connected to \(detected.displayName)"
                case .unsupported(let name):
                    authTestStatus =
                        "Connected to \(name). This Linux distro isn't supported yet."
                    authTestSucceeded = false
                    testPassed = false
                    viewModel.triggerHaptic(.error)
                    return
                case .unknown:
                    authTestStatus = "Authentication succeeded"
                }
            } else {
                authTestStatus = "Authentication succeeded"
            }

            testPassed = true
            authTestSucceeded = true
            sshDiagLog = nil
            startPrefetch(for: config)
            viewModel.triggerHaptic(.success)
        } catch {
            authTestStatus = "Failed: \(authErrorMessage(from: error))"
            sshDiagLog = SSHDiagnosticLog.shared.dump()
            authTestSucceeded = false
            viewModel.triggerHaptic(.error)
        }
    }

    private enum DistroDetection {
        case supported(DistroFamily)
        case unsupported(String)
        case unknown
    }

    private func detectDistro(from output: String) -> DistroDetection {
        let lines = output.split(separator: "\n")
        var props: [String: String] = [:]
        var propsLower: [String: String] = [:]

        for line in lines {
            let parts = line.split(separator: "=", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"")))
            }
            if parts.count == 2 {
                let key = parts[0]
                let value = parts[1]
                props[key] = value
                propsLower[key] = value.lowercased()
            }
        }

        // 1. Try primary ID first (highest accuracy)
        if let id = propsLower["ID"] {
            if id.contains("ubuntu") { return .supported(.debian) }
            if id.contains("debian") { return .supported(.debian) }
            if id.contains("almalinux") || id.contains("rocky") || id.contains("centos")
                || id.contains("rhel")
            {
                return .supported(.rhel)
            }
            if id.contains("fedora") { return .supported(.fedora) }
            if id.contains("opensuse") { return .supported(.opensuse) }
            if id.contains("suse") || id.contains("sled") { return .supported(.suse) }
            if id.contains("manjaro") { return .supported(.arch) }
            if id.contains("arch") { return .supported(.arch) }
            if id.contains("pop") || id.contains("mint") || id.contains("elementary") {
                return .supported(.debian)
            }
        }

        // 2. Fallback to ID_LIKE or full string search
        let lower = output.lowercased()
        if lower.contains("ubuntu") { return .supported(.debian) }
        if lower.contains("almalinux") || lower.contains("rocky") || lower.contains("centos") {
            return .supported(.rhel)
        }
        if lower.contains("fedora") { return .supported(.fedora) }
        if lower.contains("debian") { return .supported(.debian) }
        if lower.contains("rhel") || lower.contains("red hat") { return .supported(.rhel) }
        if lower.contains("opensuse") { return .supported(.opensuse) }
        if lower.contains("suse") || lower.contains("sled") { return .supported(.suse) }
        if lower.contains("manjaro") { return .supported(.arch) }
        if lower.contains("arch") { return .supported(.arch) }
        if lower.contains("pop") || lower.contains("mint") || lower.contains("elementary") {
            return .supported(.debian)
        }

        if let name = props["NAME"] ?? props["ID"] {
            return .unsupported(name)
        }

        return .unknown
    }

    private func authErrorMessage(from error: Error) -> String {
        if let sshError = error as? SSHError {
            switch sshError {
            case .authenticationFailed(let message):
                return message
            case .connectionFailed(let message):
                let lower = message.lowercased()
                if lower.contains("unable to reach") {
                    return message
                }
                if lower.contains("auth") || lower.contains("permission denied") {
                    return "Wrong username or password."
                }
                if lower.contains("__nodex") || lower.contains("printf")
                    || lower.contains("export path") || message.contains("\n")
                    || message.count > 140
                {
                    return "Connection failed. Check the host and credentials."
                }
                if lower.contains("nioposix") || lower.contains("niocore")
                    || lower.contains("operation couldn't be completed")
                {
                    return "Unable to reach the server. Check the host and port."
                }
                return message
            case .commandFailed(let message):
                let lower = message.lowercased()
                if lower.contains("__nodex") || lower.contains("printf")
                    || lower.contains("export path") || message.contains("\n")
                    || message.count > 140
                {
                    return "Connection failed. Check the host and credentials."
                }
                return message
            case .parseError:
                return "Invalid response from server."
            case .timeout:
                return "Connection timed out."
            case .notImplemented:
                return sshError.localizedDescription
            case .hostKeyMismatch:
                return "Host key changed. Verify the server fingerprint before continuing."
            case .hostKeyNotTrusted:
                return "Host key was not trusted."
            }
        }
        let lower = error.localizedDescription.lowercased()
        if lower.contains("auth") || lower.contains("permission denied") {
            return "Wrong username or password."
        }
        if lower.contains("connection") || lower.contains("nioposix") || lower.contains("niocore") {
            return "Unable to reach the server. Check the host and port."
        }
        return error.localizedDescription
    }

    private func prefetchKey(for config: HostConfig) -> String {
        let host = ServerInputNormalizer.host(config.hostname).lowercased()
        let user = ServerInputNormalizer.username(config.username).lowercased()
        return "\(host)|\(ServerInputNormalizer.clampedPort(config.port))|\(user)"
    }

    private func startPrefetch(for config: HostConfig) {
        let key = prefetchKey(for: config)
        onboardingPrefetchKey = key
        onboardingPrefetch = nil
        onboardingPrefetchTask?.cancel()
        onboardingPrefetchTask = Task {
            let prefetch = await viewModel.prefetchOnboardingData(for: config)
            await MainActor.run {
                guard onboardingPrefetchKey == key else { return }
                onboardingPrefetch = prefetch
                if let prefetch,
                    let selectedID = viewModel.selectedServerID,
                    let selected = viewModel.servers.first(where: { $0.id == selectedID }),
                    prefetchKey(for: selected) == key
                {
                    viewModel.applyOnboardingPrefetch(prefetch)
                }
            }
        }
    }

    private func draftValidationIssue(requireCredentials: Bool) -> String? {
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

    private func authTestConfig() -> (HostConfig, String)? {
        guard draftValidationIssue(requireCredentials: true) == nil else { return nil }

        let tempID = UUID().uuidString
        let auth: AuthMethod =
            switch draft.authChoice {
            case .password: .password(keychainID: tempID)
            case .sshKey: .keyData(keychainID: tempID)
            case .none: .none
            }

        let config = HostConfig(
            id: UUID(),
            displayName: draft.normalizedServerName,
            hostname: draft.normalizedHost,
            port: ServerInputNormalizer.clampedPort(draft.port),
            username: draft.normalizedUsername,
            authMethod: auth,
            pollIntervalSeconds: 10,
            alertLookbackMinutes: 60,
            distro: draft.distro
        )
        return (config, tempID)
    }

    private func importKey(from url: URL) {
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
                        draft.keyData = data
                        if passphrase == nil {
                            draft.sshKeyPassphrase = ""
                        }
                        keyImportError = nil
                        testPassed = false
                        authTestStatus = nil
                        authTestSucceeded = false
                    }
                } catch let sshError as SSHError {
                    let message = sshError.localizedDescription
                    if message.localizedCaseInsensitiveContains("encrypted") {
                        await MainActor.run {
                            draft.keyData = data
                            keyImportError = "Encrypted private key imported. Enter its passphrase to continue."
                            testPassed = false
                            authTestStatus = nil
                            authTestSucceeded = false
                        }
                    } else {
                        throw sshError
                    }
                }
            } catch {
                await MainActor.run {
                    keyImportError = "Invalid private key: \(error.localizedDescription)"
                }
            }
        }
    }

    private func finishAndConnect() {
        if viewModel.isDemoMode {
            pendingHostConfig = AppViewModel.demoServerConfig
            completeOnboarding(with: AppViewModel.demoServerConfig)
            return
        }

        draft.normalizeConnectionFields()
        portText = "\(draft.port)"

        if let issue = draftValidationIssue(requireCredentials: false) {
            authTestStatus = issue
            authTestSucceeded = false
            testPassed = false
            viewModel.triggerHaptic(.warning)
            return
        }

        if draft.authChoice == .password && draft.password.isEmpty {
            authTestStatus = "Test the connection first, or choose “Later” to save the server without credentials."
            authTestSucceeded = false
            testPassed = false
            viewModel.triggerHaptic(.warning)
            return
        }

        if draft.authChoice == .sshKey && draft.keyData == nil {
            authTestStatus = "Select a private key before continuing."
            authTestSucceeded = false
            testPassed = false
            viewModel.triggerHaptic(.warning)
            return
        }

        let serverID = UUID()
        let credID = KeychainID.auth(for: serverID)
        let sudoCredID = KeychainID.sudo(for: serverID)

        do {
            switch draft.authChoice {
            case .password:
                if let data = draft.password.data(using: .utf8) {
                    try KeychainHelper.save(id: credID, data: data)
                }
            case .sshKey:
                if let data = draft.keyData {
                    try KeychainHelper.save(id: credID, data: data)
                    if let passphrase = normalizedSSHKeyPassphrase() {
                        try KeychainHelper.save(
                            id: KeychainID.passphraseCompanion(for: credID),
                            string: passphrase
                        )
                    } else {
                        KeychainHelper.delete(id: KeychainID.passphraseCompanion(for: credID))
                    }
                }
            case .none:
                break
            }

            if !draft.sudoPassword.isEmpty,
                let sudoData = draft.sudoPassword.data(using: .utf8)
            {
                try KeychainHelper.save(id: sudoCredID, data: sudoData)
            }
        } catch {
            Logger.ui.error("Failed to save credentials: \(error)")
        }

        let auth: AuthMethod =
            switch draft.authChoice {
            case .password: .password(keychainID: credID)
            case .sshKey: .keyData(keychainID: credID)
            case .none: .none
            }

        let hostConfig = HostConfig(
            id: serverID,
            displayName: draft.normalizedServerName,
            hostname: draft.normalizedHost,
            port: ServerInputNormalizer.clampedPort(draft.port),
            username: draft.normalizedUsername,
            authMethod: auth,
            sudoKeychainID: draft.sudoPassword.isEmpty ? nil : sudoCredID,
            pollIntervalSeconds: 10,
            alertLookbackMinutes: 60,
            distro: draft.distro
        )
        pendingHostConfig = hostConfig
        if draft.authChoice != .none && testPassed {
            startPrefetch(for: hostConfig)
        }

        completeOnboarding(with: hostConfig)
    }

    private func completeOnboarding(with hostConfig: HostConfig) {
        guard !didCompleteOnboarding else { return }
        didCompleteOnboarding = true
        onComplete(hostConfig, testPassed)
        if let prefetch = onboardingPrefetch,
            onboardingPrefetchKey == prefetchKey(for: hostConfig)
        {
            viewModel.applyOnboardingPrefetch(prefetch)
        }
    }
}

// MARK: - Wrapper for legacy code compatibility

struct OnboardingView: View {
    @Environment(AppViewModel.self) private var viewModel
    let draft: ServerDraft
    let onComplete: (HostConfig, Bool) -> Void

    var body: some View {
        OnboardingFlow(onComplete: onComplete, hasExistingServers: !viewModel.servers.isEmpty)
    }
}
