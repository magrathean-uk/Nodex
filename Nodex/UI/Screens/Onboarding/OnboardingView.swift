import SwiftUI
import UniformTypeIdentifiers
import os
import NodexCore

// MARK: - Onboarding Flow

struct OnboardingFlow: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(HostKeyPromptCenter.self) private var hostKeyPromptCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var onComplete: (ServerSetupResult) -> Void
    private let hasExistingServers: Bool
    private let setup = ServerSetupCoordinator()

    @State private var step: Step
    @State private var draft = ServerDraft.prefilled()
    @State private var portText = "22"
    @State private var authTestStatus: String?
    @State private var authTestRunning = false
    @State private var testPassed = false
    @State private var authTestSucceeded = false
    @State private var sshDiagLog: String?
    @State private var authTask: Task<Void, Never>?
    /// The server the running or last test connects to, whatever the draft says since (D75).
    @State private var authTestConfig: HostConfig?
    @State private var isDocumentPickerPresented = false
    @State private var keyImportError: String?
    @State private var didCompleteOnboarding = false
    @State private var onboardingPrefetch: AppViewModel.OnboardingPrefetch?
    @State private var onboardingPrefetchKey: String?
    @State private var onboardingPrefetchTask: Task<Void, Never>?
    @State private var testedCapabilities: ServerCapabilities?
    @State private var testedIdentity: ServerSetupTestIdentity?
    @State private var preflightReport: OnboardingPreflightReport?

    private enum Step: Int, CaseIterable {
        case welcome
        case connectionDetails
        case connectionAuth
    }

    init(onComplete: @escaping (ServerSetupResult) -> Void, hasExistingServers: Bool) {
        self.onComplete = onComplete
        self.hasExistingServers = hasExistingServers
        self._step = State(initialValue: hasExistingServers ? .connectionDetails : .welcome)
    }

    var body: some View {
        let base = NavigationStack {
            stepContent
                .transition(stepTransition)
                .animation(stepAnimation, value: step)
#if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
#endif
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
            .sheet(item: hostKeyPromptBinding) { prompt in
                HostKeyTrustPromptView(prompt: prompt)
            }
            .alert(item: hostKeyMismatchBinding) { alert in
                Alert(
                    title: Text("Host key changed"),
                    message: Text("""
The host key for \(alert.host):\(alert.port) no longer matches what was previously trusted.
Old: \(alert.oldFingerprint)
New: \(alert.newFingerprint)
Verify the server before trusting the new key. Remove saved host key only after confirming the fingerprint out of band.
"""),
                    primaryButton: .destructive(Text("Remove saved host key")) {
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
                preflightReport: $preflightReport,
                isDocumentPickerPresented: $isDocumentPickerPresented,
                keyImportError: $keyImportError,
                sshDiagLog: $sshDiagLog,
                authTask: $authTask,
                cancelledTestLog: { authTestConfig.map { SSHDiagnosticLog.shared.dump(for: $0) } ?? "" },
                onTest: {
                    authTask?.cancel()
                    authTask = Task { await testAuthentication() }
                },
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
            HStack(spacing: 4) {
                Image(systemName: "chevron.backward")
                Text("Back")
            }
        }
        .accessibilityIdentifier("onboarding.back")
    }

    private func normalizedSSHKeyPassphrase() -> String? {
        draft.sshKeyPassphrase.isEmpty ? nil : draft.sshKeyPassphrase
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
            preflightReport = nil
            viewModel.triggerHaptic(.warning)
            return
        }

        if let issue = setup.validationIssue(for: draft, requireCredentials: true) {
            authTestStatus = issue
            authTestSucceeded = false
            testPassed = false
            preflightReport = nil
            viewModel.triggerHaptic(.warning)
            return
        }

        let testMaterial: ServerSetupAuthenticationTest?
        do {
            testMaterial = try setup.prepareAuthenticationTest(from: draft)
        } catch {
            authTestStatus = "✗ Setup failed: \(error.localizedDescription)"
            return
        }
        guard let testMaterial else { return }
        let config = testMaterial.config
        authTestConfig = config
        let testIdentity = ServerSetupTestIdentity(draft: draft)

        authTestRunning = true
        authTestStatus = "Connecting…"
        authTestSucceeded = false
        testPassed = false
        preflightReport = nil

        defer {
            setup.clearTemporaryCredentials(testMaterial)
            authTestRunning = false
        }
        // The user's explicit test of this host: its first trust prompt shows even while a saved server
        // for it is held (D37).
        viewModel.allowHostKeyPromptForUserTest(of: config)

        // The transport pools one authenticated connection per host, port and user. Close it first, so this
        // test authenticates with the draft's current credential and not a connection an earlier test or a
        // saved server opened with another one.
        await SSHClient.shared.disconnect(server: config)

        do {
            // Test connection
            _ = try await SSHClient.shared.executeDirectWithRetry(
                on: config,
                rawCommand: "echo ok",
                maxRetries: 1,
                timeout: 12
            )
            // Every result below is applied only while the draft is still the connection this test started on.
            guard setup.testStillCurrent(testIdentity, for: draft) else { return }

            // Detect distro (best-effort)
            if let osRelease = try? await SSHClient.shared.executeDirect(
                on: config, command: .detectDistro, timeout: 10)
            {
                guard setup.testStillCurrent(testIdentity, for: draft) else { return }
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

            authTestStatus = draft.tmuxEnabled ? "Checking server tools…" : "Checking server tools…"
            let caps = try await viewModel.monitoringService.fetchCapabilities(host: config)
            guard setup.testStillCurrent(testIdentity, for: draft) else { return }
            testedCapabilities = caps
            testedIdentity = testIdentity
            let report = OnboardingPreflightPolicy.report(
                capabilities: preflightCapabilities(from: caps),
                tmuxEnabled: draft.tmuxEnabled,
                hasSudoPassword: !draft.sudoPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                passwordlessSudo: caps.passwordlessSudo
            )
            preflightReport = report
            if let warning = report.blockingItem
            {
                authTestStatus = warning.message
                authTestSucceeded = false
                testPassed = false
                viewModel.triggerHaptic(.error)
                return
            }

            authTestStatus = report.items.first?.message ?? "Authentication succeeded"

            testPassed = true
            authTestSucceeded = true
            sshDiagLog = nil
            startPrefetch(for: config)
            viewModel.triggerHaptic(.success)
        } catch {
            guard setup.testStillCurrent(testIdentity, for: draft) else { return }
            authTestStatus = "Failed: \(authErrorMessage(from: error))"
            sshDiagLog = SSHDiagnosticLog.shared.dump(for: config)
            authTestSucceeded = false
            preflightReport = nil
            viewModel.triggerHaptic(.error)
        }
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

    private func beginKeyImport() {
        if let fixture = UITestBootstrap.keyFixture {
            importKeyData(Data(fixture.text.utf8), sourceName: fixture.name)
            return
        }
        isDocumentPickerPresented = true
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
                await MainActor.run {
                    importKeyData(data, sourceName: url.lastPathComponent)
                }
            } catch {
                await MainActor.run {
                    keyImportError = "Invalid private key: \(error.localizedDescription)"
                }
            }
        }
    }

    private func importKeyData(_ data: Data, sourceName: String?) {
        let passphrase = normalizedSSHKeyPassphrase()

        do {
            try validatePrivateKeyData(data, passphrase: passphrase)
            draft.keyData = data
            if passphrase == nil {
                draft.sshKeyPassphrase = ""
            }
            keyImportError = nil
            testPassed = false
            authTestStatus = nil
            authTestSucceeded = false
        } catch let sshError as SSHError {
            let message = sshError.localizedDescription
            if message.localizedCaseInsensitiveContains("encrypted") {
                draft.keyData = data
                keyImportError = "Encrypted private key imported. Enter its passphrase to continue."
                testPassed = false
                authTestStatus = nil
                authTestSucceeded = false
            } else {
                let prefix = sourceName.map { "\($0): " } ?? ""
                keyImportError = "Invalid private key: \(prefix)\(message)"
            }
        } catch {
            let prefix = sourceName.map { "\($0): " } ?? ""
            keyImportError = "Invalid private key: \(prefix)\(error.localizedDescription)"
        }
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
                testPassed: testPassed
            )
            if result.shouldConnect {
                startPrefetch(for: result.server)
            }
            completeOnboarding(with: result)
        } catch {
            Logger.ui.error("Failed to save server setup: \(error)")
            authTestStatus = error.localizedDescription
            authTestSucceeded = false
            testPassed = false
            viewModel.triggerHaptic(.warning)
        }
    }

    private func completeOnboarding(with result: ServerSetupResult) {
        guard !didCompleteOnboarding else { return }
        didCompleteOnboarding = true
        onComplete(result)
        if let prefetch = onboardingPrefetch,
            onboardingPrefetchKey == prefetchKey(for: result.server)
        {
            viewModel.applyOnboardingPrefetch(prefetch)
        }
    }
}

// MARK: - Wrapper for legacy code compatibility

struct OnboardingView: View {
    @Environment(AppViewModel.self) private var viewModel
    let draft: ServerDraft
    let onComplete: (ServerSetupResult) -> Void

    var body: some View {
        OnboardingFlow(onComplete: onComplete, hasExistingServers: !viewModel.servers.isEmpty)
    }
}
