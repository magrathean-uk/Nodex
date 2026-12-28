import SwiftUI
import UniformTypeIdentifiers
import os
import NodexCore

// MARK: - Onboarding Flow

struct OnboardingFlow: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Adds the server. False when it could not be saved: the flow then stays open for another try.
    var onComplete: (ServerSetupResult) -> Bool
    /// Set when the flow is a dismissible sheet (Add Server); the first-run flow has nothing to cancel to.
    var onCancel: (() -> Void)?
    private let hasExistingServers: Bool
    private let setup = ServerSetupCoordinator()

    @State private var step: Step
    @State private var draft = ServerDraft.prefilled()
    @State private var portText = "\(ServerInputNormalizer.defaultPort)"
    /// Everything shown about the running or last test; `clearTest` empties it as one.
    @State private var test = OnboardingTestResult()
    @State private var authTask: Task<Void, Never>?
    /// The running test. A test that was cancelled or replaced no longer matches and applies nothing.
    @State private var authTestID: UUID?
    /// The server the running or last test connects to, whatever the draft says since (D75).
    @State private var authTestConfig: HostConfig?
    @State private var isDocumentPickerPresented = false
    @State private var keyImportError: String?
    /// The key file that is being read or checked. Once it is another one or nil, that file changes nothing.
    @State private var keyImportID: UUID?
    /// The imported key is encrypted, so its passphrase is still to be entered.
    @State private var keyNeedsPassphrase = false
    @State private var didCompleteOnboarding = false
    @State private var onboardingPrefetch: AppViewModel.OnboardingPrefetch?
    @State private var onboardingPrefetchKey: String?
    @State private var onboardingPrefetchTask: Task<Void, Never>?
    @State private var testedCapabilities: ServerCapabilities?
    @State private var testedIdentity: ServerSetupTestIdentity?

    private enum Step: Int, CaseIterable {
        case welcome
        case connectionDetails
        case connectionAuth
    }

    init(
        onComplete: @escaping (ServerSetupResult) -> Bool,
        onCancel: (() -> Void)? = nil,
        hasExistingServers: Bool
    ) {
        self.onComplete = onComplete
        self.onCancel = onCancel
        self.hasExistingServers = hasExistingServers
        self._step = State(initialValue: hasExistingServers ? .connectionDetails : .welcome)
    }

    var body: some View {
        let base = NavigationStack {
            stepContent
                .transition(stepTransition)
                .animation(stepAnimation, value: step)
                .toolbar {
                    toolbarContent
                }
        }

        return base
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
            .hostKeyPromptPresentation()
            .onDisappear {
                keyImportID = nil
                // The sheet can also be swiped away. A finished setup keeps its readings for the first screen.
                if !didCompleteOnboarding { clearTest() }
            }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if let onCancel {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Cancel") {
                    keyImportID = nil
                    clearTest()
                    onCancel()
                }
                .accessibilityIdentifier("onboarding.cancel")
            }
        }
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
        case .connectionDetails:
            return hasExistingServers ? nil : .welcome
        case .welcome:
            return nil
        }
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
                    completeOnboarding(
                        with: ServerSetupResult(
                            server: AppViewModel.demoServerConfig,
                            shouldConnect: false
                        )
                    )
                }
            )
        case .connectionDetails:
            ConnectionDetailsStep(
                animationTrigger: step.rawValue,
                draft: $draft,
                portText: $portText,
                onEdit: clearTest,
                onContinue: {
                    withAnimation(stepAnimation) { step = .connectionAuth }
                }
            )
        case .connectionAuth:
            ConnectionAuthStep(
                animationTrigger: step.rawValue,
                draft: $draft,
                test: $test,
                keyImportError: $keyImportError,
                isCheckingKey: keyImportID != nil,
                keyNeedsPassphrase: $keyNeedsPassphrase,
                onEdit: clearTest,
                onKeyChoice: { keyImportID = nil },
                cancelledTestLog: { authTestConfig.map { SSHDiagnosticLog.shared.dump(for: $0) } ?? "" },
                onTest: startTest,
                onImportKey: {
                    beginKeyImport()
                },
                onComplete: {
                    finishAndConnect()
                }
            )
        }
    }

    private var stepTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .trailing))
    }

    private var stepAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.45, dampingFraction: 0.9)
    }

    private func backButton(to destination: Step) -> some View {
        Button(action: {
            withAnimation(stepAnimation) { step = destination }
        }) {
            Label("Back", systemImage: "chevron.backward")
        }
        .accessibilityIdentifier("onboarding.back")
    }

    private func normalizedSSHKeyPassphrase() -> String? {
        draft.sshKeyPassphrase.isEmpty ? nil : draft.sshKeyPassphrase
    }

    private func startTest() {
        clearTest()
        let testID = UUID()
        authTestID = testID
        test.isRunning = true
        authTask = Task { await testAuthentication(testID) }
    }

    /// Ends the running test and forgets the last one, with the connection it opened. Every edit of the draft
    /// comes here, so no result, limit or log stays beside details it was not read for.
    private func clearTest() {
        authTask?.cancel()
        authTask = nil
        authTestID = nil
        test = OnboardingTestResult()
        testedCapabilities = nil
        testedIdentity = nil
        onboardingPrefetchTask?.cancel()
        onboardingPrefetchTask = nil
        onboardingPrefetch = nil
        onboardingPrefetchKey = nil
    }

    /// Whether the test may still show and record a result: it is the running one, and the draft is still the
    /// connection it started on.
    private func isCurrent(_ testID: UUID, _ identity: ServerSetupTestIdentity) -> Bool {
        authTestID == testID && setup.testStillCurrent(identity, for: draft)
    }

    private func showTestFailure(_ message: String, log: String? = nil, haptic: AppViewModel.HapticEvent) {
        test.status = message
        test.tone = .error
        test.passed = false
        test.preflightReport = nil
        test.log = log
        viewModel.triggerHaptic(haptic)
    }

    private func simulateDemoTest(_ testID: UUID) async {
        test.status = "Demo mode: connection simulated"
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard authTestID == testID else { return }
        test.status = "Demo connection ready"
        test.tone = .success
        test.passed = true
        viewModel.triggerHaptic(.success)
    }

    private func testAuthentication(_ testID: UUID) async {
        guard authTestID == testID else { return }
        defer {
            if authTestID == testID {
                authTestID = nil
                test.isRunning = false
            }
        }

        if viewModel.isDemoMode {
            await simulateDemoTest(testID)
            return
        }

        if let issue = setup.validationIssue(for: draft, requireCredentials: true) {
            showTestFailure(issue, haptic: .warning)
            return
        }

        let prepared: ServerSetupAuthenticationTest?
        do {
            prepared = try setup.prepareAuthenticationTest(from: draft)
        } catch {
            showTestFailure("Setup failed: \(error.localizedDescription)", haptic: .error)
            return
        }
        guard let testMaterial = prepared else { return }
        defer { setup.clearTemporaryCredentials(testMaterial) }
        let config = testMaterial.config
        authTestConfig = config
        let testIdentity = ServerSetupTestIdentity(draft: draft)

        test.status = OnboardingStatusPolicy.checkingHeadline
        // The user's explicit test of this host: its first trust prompt shows even while a saved server
        // for it is held (D37).
        viewModel.allowHostKeyPromptForUserTest(of: config)

        do {
            // Test connection on a private connection, never the shared pool: it must prove the draft's own
            // credential, and a saved server's live session or poll can neither serve nor receive this result.
            _ = try await SSHClient.shared.executeOnPrivateConnection(
                on: config,
                rawCommand: "echo ok",
                timeout: 12,
                maxRetries: 1
            )
            // Every result below is applied only while this test is the running one and the draft is unchanged.
            guard isCurrent(testID, testIdentity) else { return }
            try await checkServer(config, testID: testID, identity: testIdentity)
        } catch {
            guard isCurrent(testID, testIdentity) else { return }
            showTestFailure(
                "Failed: \(authErrorMessage(from: error))",
                log: SSHDiagnosticLog.shared.dump(for: config),
                haptic: .error
            )
        }
    }

    /// Reads the distribution and the tools on one private connection. A passed check hands that connection to
    /// the prefetch, which closes it; on every other path it closes here.
    private func checkServer(_ config: HostConfig, testID: UUID, identity: ServerSetupTestIdentity) async throws {
        let session = try await SSHClient.shared.openPrivateSession(on: config)
        var isHandedOver = false
        defer { if !isHandedOver { session.close() } }

        // Best effort: monitoring does not depend on the distribution.
        let osRelease = try? await session.executeDirect(on: config, command: .detectDistro, timeout: 10)
        guard isCurrent(testID, identity) else { return }
        let detected = osRelease.map { LinuxDistroDetection.detect(osRelease: $0) }
        let family = detected?.family.flatMap { DistroFamily(rawValue: $0.rawValue) }
        draft.distro = family ?? ServerDraft.prefilled().distro
        let distroName = family?.displayName ?? detected?.name

        test.status = OnboardingStatusPolicy.checkingToolsHeadline
        let monitoring = MonitoringService(sshClient: session)
        let caps = try await monitoring.fetchCapabilities(host: config)
        guard isCurrent(testID, identity) else { return }
        testedCapabilities = caps
        testedIdentity = identity
        let report = OnboardingPreflightPolicy.report(
            capabilities: preflightCapabilities(from: caps),
            tmuxEnabled: draft.tmuxEnabled,
            hasSudoPassword: !draft.sudoPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            passwordlessSudo: caps.passwordlessSudo,
            unlistedDistro: family == nil ? distroName : nil
        )
        let presentation = OnboardingStatusPolicy.checked(
            connectedHeadline: distroName.map { "Connected to \($0)" } ?? "Connected",
            report: report
        )
        test.preflightReport = report
        test.status = presentation.headline
        test.tone = presentation.tone
        guard report.blockingItem == nil else {
            viewModel.triggerHaptic(.error)
            return
        }

        test.passed = true
        keyImportError = nil
        isHandedOver = true
        startPrefetch(for: config, on: session, using: monitoring, capabilities: caps)
        viewModel.triggerHaptic(.success)
    }

    private func preflightCapabilities(from capabilities: ServerCapabilities) -> OnboardingPreflightCapabilities {
        OnboardingPreflightCapabilities(
            hasSystemctl: capabilities.hasSystemctl,
            hasJournalctl: capabilities.hasJournalctl,
            hasSudo: capabilities.hasSudo,
            passwordlessSudo: capabilities.passwordlessSudo,
            hasSensors: capabilities.hasSensors,
            hasDocker: capabilities.hasDocker,
            dockerNeedsSudo: capabilities.dockerNeedsSudo,
            hasTmux: capabilities.hasTmux,
            tmuxWorks: capabilities.tmuxWorks
        )
    }

    private func authErrorMessage(from error: Error) -> String {
        if let sshError = error as? SSHError {
            switch sshError {
            case .authenticationFailed(let message):
                return message
            case .connectionFailed(let message):
                let lower = message.lowercased()
                if lower.contains("__nodex") || lower.contains("printf")
                    || lower.contains("export path") || message.contains("\n")
                {
                    return "Connection failed. Check the host and credentials."
                }
                // A rejected sign-in arrives as authenticationFailed, so this is about the way to the server.
                return SSHDiagnostic.from(sshError).userMessage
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
            case .hostKeyStoreFailed(let message):
                return message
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

    /// Reads the first screen's data while the user finishes, then closes the test's connection.
    private func startPrefetch(
        for config: HostConfig,
        on session: PrivateSSHSession,
        using monitoring: MonitoringService,
        capabilities: ServerCapabilities
    ) {
        let key = prefetchKey(for: config)
        onboardingPrefetchKey = key
        onboardingPrefetch = nil
        onboardingPrefetchTask = Task {
            defer { session.close() }
            let prefetch = await viewModel.prefetchOnboardingData(
                for: config, using: monitoring, capabilities: capabilities)
            guard !Task.isCancelled, onboardingPrefetchKey == key else { return }
            onboardingPrefetch = prefetch
            // Continue came first: the server is already saved and selected.
            if didCompleteOnboarding,
                let prefetch,
                let selectedID = viewModel.selectedServerID,
                let selected = viewModel.servers.first(where: { $0.id == selectedID }),
                prefetchKey(for: selected) == key
            {
                viewModel.applyOnboardingPrefetch(prefetch)
            }
        }
    }

    private func beginKeyImport() {
        if let fixture = UITestBootstrap.keyFixture {
            startKeyImport(named: fixture.name) { Data(fixture.text.utf8) }
            return
        }
        isDocumentPickerPresented = true
    }

    private func importKey(from url: URL) {
        startKeyImport(named: url.lastPathComponent) { try await SSHKeyFile.read(url) }
    }

    /// Owns the import from the start of the read, which can take long for a file in the cloud.
    private func startKeyImport(named sourceName: String, read: @escaping @Sendable () async throws -> Data) {
        let importID = UUID()
        keyImportID = importID
        Task {
            defer { if keyImportID == importID { keyImportID = nil } }
            do {
                let data = try await read()
                guard keyImportID == importID else { return }
                await importKeyData(data, sourceName: sourceName, importID: importID)
            } catch {
                guard keyImportID == importID else { return }
                keyImportError = "Invalid private key: \(error.localizedDescription)"
            }
        }
    }

    /// Keeps the file as the key when it opens, or when only its passphrase is missing.
    private func importKeyData(_ data: Data, sourceName: String, importID: UUID) async {
        let passphrase = normalizedSSHKeyPassphrase()
        let problem = await SSHKeyCheck.run(data, passphrase: passphrase).problem
        guard keyImportID == importID else { return }
        if let problem, problem != .encryptedKeyUnsupported {
            keyImportError = "Invalid private key: \(sourceName): \(problem.localizedDescription)"
            return
        }
        draft.keyData = data
        if problem == nil, passphrase == nil {
            draft.sshKeyPassphrase = ""
        }
        keyImportError = nil
        keyNeedsPassphrase = problem != nil
        clearTest()
    }

    private func finishAndConnect() {
        if viewModel.isDemoMode {
            completeOnboarding(
                with: ServerSetupResult(
                    server: AppViewModel.demoServerConfig,
                    shouldConnect: false
                )
            )
            return
        }

        draft.normalizeConnectionFields()
        portText = "\(draft.port)"

        do {
            let result = try setup.submit(
                draft: draft,
                testedCapabilities: testedCapabilities,
                testedFor: testedIdentity,
                testPassed: test.passed
            )
            if !completeOnboarding(with: result) {
                // The row was refused, so nothing would ever name these credentials again.
                setup.discardCredentials(of: result.server)
                test.status = "The server could not be saved. Check that this device has free storage, then try again."
                test.tone = .error
            }
        } catch {
            Logger.ui.error("Failed to save server setup: \(error)")
            showTestFailure(error.localizedDescription, haptic: .warning)
        }
    }

    /// False when the server could not be saved; a passed test and its readings stay for the next try.
    @discardableResult
    private func completeOnboarding(with result: ServerSetupResult) -> Bool {
        guard !didCompleteOnboarding else { return true }
        didCompleteOnboarding = true
        guard onComplete(result) else {
            didCompleteOnboarding = false
            return false
        }
        if let prefetch = onboardingPrefetch,
            onboardingPrefetchKey == prefetchKey(for: result.server)
        {
            viewModel.applyOnboardingPrefetch(prefetch)
        }
        return true
    }
}

// MARK: - Wrapper for legacy code compatibility

struct OnboardingView: View {
    @Environment(AppViewModel.self) private var viewModel
    let onComplete: (ServerSetupResult) -> Bool
    var onCancel: (() -> Void)?

    var body: some View {
        OnboardingFlow(onComplete: onComplete, onCancel: onCancel, hasExistingServers: !viewModel.servers.isEmpty)
    }
}
