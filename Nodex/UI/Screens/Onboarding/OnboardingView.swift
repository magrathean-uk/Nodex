import StoreKit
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
        let host = config.hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let user = config.username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(host)|\(config.port)|\(user)"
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

    private func authTestConfig() -> (HostConfig, String)? {
        guard !draft.host.isEmpty else { return nil }
        let username = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.authChoice != .none && username.isEmpty { return nil }

        let tempID = UUID().uuidString
        let auth: AuthMethod =
            switch draft.authChoice {
            case .password: .password(keychainID: tempID)
            case .sshKey: .keyData(keychainID: tempID)
            case .none: .none
            }

        let config = HostConfig(
            id: UUID(),
            displayName: draft.serverName.isEmpty ? draft.host : draft.serverName,
            hostname: draft.host.trimmingCharacters(in: .whitespacesAndNewlines),
            port: draft.port,
            username: username,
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
                try validatePrivateKeyData(data)
                await MainActor.run {
                    draft.keyData = data
                    keyImportError = nil
                    testPassed = false
                    authTestStatus = nil
                    authTestSucceeded = false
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
                }
            case .none: break
            }

            // Save sudo password if provided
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
            displayName: draft.serverName.isEmpty ? draft.host : draft.serverName,
            hostname: draft.host.trimmingCharacters(in: .whitespacesAndNewlines),
            port: draft.port,
            username: draft.username.trimmingCharacters(in: .whitespacesAndNewlines),
            authMethod: auth,
            sudoKeychainID: draft.sudoPassword.isEmpty ? nil : sudoCredID,
            pollIntervalSeconds: 10,
            alertLookbackMinutes: 60,
            distro: draft.distro
        )
        pendingHostConfig = hostConfig
        startPrefetch(for: hostConfig)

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

// MARK: - Steps

private struct WelcomeStep: View {
    let animationTrigger: Int
    let onContinue: () -> Void
    var onDemoMode: (() -> Void)? = nil

    var body: some View {
        OnboardingContainer(
            title: "",
            subtitle: nil,
            ignoreKeyboard: true,
            content: {
                VStack(spacing: 0) {
                    Spacer(minLength: 16)

                    // Hero section
                    VStack(spacing: 16) {
                        ViewThatFits(in: .vertical) {
                            heroIcon(size: 96)
                            heroIcon(size: 80)
                            heroIcon(size: 68)
                        }
                        .staggeredReveal(index: 0, trigger: animationTrigger)

                        VStack(spacing: 6) {
                            Text("Nodex")
                                .font(.system(.largeTitle, design: .rounded, weight: .bold))

                            Text("Server monitoring\nin your pocket.")
                                .font(.title3)
                                .foregroundStyle(DS.textSecondary)
                                .multilineTextAlignment(.center)
                                .lineSpacing(2)
                        }
                        .staggeredReveal(index: 1, trigger: animationTrigger)
                    }

                    Spacer(minLength: 24)

                    // Feature list
                    VStack(spacing: 0) {
                        WelcomeFeatureRow(
                            icon: "chart.line.uptrend.xyaxis",
                            title: "Live Metrics",
                            subtitle: "CPU, memory, disk & network in real time"
                        )
                        featureDivider
                        WelcomeFeatureRow(
                            icon: "gearshape.2.fill",
                            title: "Service Control",
                            subtitle: "Start, stop & restart systemd services"
                        )
                        featureDivider
                        WelcomeFeatureRow(
                            icon: "lock.shield.fill",
                            title: "Private & Secure",
                            subtitle: "No telemetry — data stays on your device"
                        )
                    }
                    .liquidGlass(padding: 0)
                    .staggeredReveal(index: 2, trigger: animationTrigger)

                    Spacer(minLength: 16)
                }
                .padding(.horizontal, DS.screenPadding)
            },
            bottomBar: {
                VStack(spacing: 10) {
                    OnboardingBottomBar(primaryTitle: "Get Started", onPrimary: onContinue)

                    Button {
                        onDemoMode?()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.circle.fill")
                                .font(.body)
                            Text("Try Demo")
                                .font(.subheadline.weight(.medium))
                        }
                        .foregroundStyle(DS.accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                    }
                    .staggeredReveal(index: 3, trigger: animationTrigger)
                }
            }
        )
    }

    private var featureDivider: some View {
        Rectangle()
            .fill(DS.divider)
            .frame(height: 0.5)
            .padding(.leading, 56)
    }

    @ViewBuilder
    private func heroIcon(size: CGFloat) -> some View {
        AppIconView(
            size: size,
            cornerRadius: size * 0.22,
            shadowRadius: 16,
            shadowOffset: CGSize(width: 0, height: 8)
        )
    }
}

private struct WelcomeFeatureRow: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(DS.accent)
                .frame(width: 28, alignment: .center)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DS.textPrimary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

private struct SubscriptionStep: View {
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    #if DEV_UNLOCK
        @AppStorage(BuildGate.devUnlockKey) private var devUnlock = false
    #endif
    @State private var showError = false
    @State private var errorMessage = ""

    let animationTrigger: Int
    let onContinue: () -> Void
    private var product: Product? { subscriptionManager.product }

    var body: some View {
        OnboardingContainer(
            title: "",
            subtitle: nil,
            ignoreKeyboard: true,
            content: {
                VStack(spacing: 0) {
                    Spacer(minLength: 16)

                    // Header
                    VStack(spacing: 12) {
                        ViewThatFits(in: .vertical) {
                            heroIcon(size: 80)
                            heroIcon(size: 68)
                            heroIcon(size: 56)
                        }
                        .staggeredReveal(index: 0, trigger: animationTrigger)

                        VStack(spacing: 6) {
                            Text("Start Your Free Trial")
                                .font(.system(.title2, design: .rounded, weight: .bold))

                            Text("Full access to every feature.")
                                .font(.subheadline)
                                .foregroundStyle(DS.textSecondary)
                        }
                        .staggeredReveal(index: 1, trigger: animationTrigger)
                    }

                    Spacer(minLength: 24)

                    // Pricing card
                    if let product {
                        VStack(spacing: 14) {
                            // Trial badge
                            if let offer = product.subscription?.introductoryOffer {
                                Text(trialText(for: product))
                                    .font(.system(.title3, design: .rounded, weight: .bold))

                                HStack(spacing: 4) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(DS.success)
                                        .font(.caption)
                                    Text(trialBadgeText(for: offer))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(DS.success)
                                }
                            }

                            Text(priceText(for: product))
                                .font(.subheadline)
                                .foregroundStyle(DS.textSecondary)

                            Text("Cancel anytime · No commitment")
                                .font(.caption)
                                .foregroundStyle(DS.textTertiary)
                        }
                        .frame(maxWidth: .infinity)
                        .liquidGlass(padding: 20)
                        .staggeredReveal(index: 2, trigger: animationTrigger)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView()
                                .scaleEffect(0.9)
                            Text("Loading…")
                                .font(.subheadline)
                                .foregroundStyle(DS.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .liquidGlass(padding: 20)
                        .staggeredReveal(index: 2, trigger: animationTrigger)
                    }

                    if showError {
                        OnboardingInlineNotice(text: errorMessage, kind: .error, isVerbatim: true)
                            .padding(.top, 12)
                    }

                    Spacer(minLength: 16)

                    Button("Restore purchase") { restorePurchase() }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(DS.accent)
                        .frame(maxWidth: .infinity)
                        .staggeredReveal(index: 3, trigger: animationTrigger)

                    Spacer(minLength: 8)
                }
                .padding(.horizontal, DS.screenPadding)
            },
            bottomBar: {
                OnboardingBottomBar(
                    primaryTitle: primaryTitle,
                    primaryDisabled: subscriptionManager.isLoading,
                    isLoading: subscriptionManager.isLoading,
                    onPrimary: {
                        if canContinueWithoutPurchase {
                            onContinue()
                        } else {
                            startTrial()
                        }
                    }
                )
            }
        )
        .task {
            await subscriptionManager.loadProduct()
            await subscriptionManager.refreshStatus()
        }
    }

    @ViewBuilder
    private func heroIcon(size: CGFloat) -> some View {
        AppIconView(
            size: size,
            cornerRadius: size * 0.22,
            shadowRadius: 14,
            shadowOffset: CGSize(width: 0, height: 10)
        )
    }

    private var canContinueWithoutPurchase: Bool {
        if subscriptionManager.isSubscribed { return true }
        #if NO_PAYWALL
            return true
        #elseif DEV_UNLOCK
            return devUnlock
        #else
            return false
        #endif
    }

    private var primaryTitle: String {
        if canContinueWithoutPurchase { return "Continue" }
        return hasTrial ? "Start free trial" : "Subscribe"
    }

    private var hasTrial: Bool {
        guard let product else { return true }
        return product.subscription?.introductoryOffer != nil
    }

    private func trialText(for product: Product) -> String {
        guard let offer = product.subscription?.introductoryOffer else {
            return "Subscription required"
        }
        let period = offer.period
        switch period.unit {
        case .week:
            return "\(period.value * 7)-day free trial"
        case .day:
            return "\(period.value)-day free trial"
        default:
            let unit = period.unit.displayName(count: period.value)
            return "Free for \(period.value) \(unit)"
        }
    }

    private func trialBadgeText(for offer: Product.SubscriptionOffer) -> String {
        let period = offer.period
        switch period.unit {
        case .week:
            return "\(period.value * 7) days free"
        case .day:
            return "\(period.value) days free"
        default:
            let unit = period.unit.displayName(count: period.value)
            return "\(period.value) \(unit) free"
        }
    }

    private func priceText(for product: Product) -> String {
        guard let period = product.subscription?.subscriptionPeriod else {
            return "Then \(product.displayPrice)/year"
        }
        let unit = period.unit.displayName(count: period.value)
        if period.unit == .year && period.value == 1 {
            return "Then \(product.displayPrice)/year"
        }
        return "Then \(product.displayPrice)/\(unit)"
    }

    private func startTrial() {
        Task {
            do {
                try await subscriptionManager.purchase()
                onContinue()
            } catch {
                if case SubscriptionError.userCancelled = error {
                    return
                }
                errorMessage = error.localizedDescription
                showError = true
            }
        }
    }

    private func restorePurchase() {
        Task {
            do {
                try await subscriptionManager.restore()
                if subscriptionManager.isSubscribed {
                    onContinue()
                } else {
                    errorMessage = "No active subscription found"
                    showError = true
                }
            } catch {
                errorMessage = error.localizedDescription
                showError = true
            }
        }
    }
}

private struct ConnectionDetailsStep: View {
    let animationTrigger: Int
    @Binding var draft: ServerDraft
    @Binding var portText: String
    @Binding var authTestStatus: String?
    @Binding var authTestSucceeded: Bool
    @Binding var testPassed: Bool
    let onContinue: () -> Void

    enum Field: Hashable {
        case name, host, port
    }
    @FocusState private var focusedField: Field?

    var body: some View {
        OnboardingContainer(
            title: "New Server",
            subtitle: "Configure your Linux server connection",
            contentPadding: EdgeInsets(
                top: 0,
                leading: DS.screenPadding,
                bottom: 16,
                trailing: DS.screenPadding
            ),
            ignoreKeyboard: true,
            content: {
                VStack(spacing: DS.sectionSpacing) {
                    // MARK: Identity card
                    VStack(alignment: .leading, spacing: 8) {
                        DSSectionHeader(title: "Identity")
                        Card {
                            VStack(spacing: 0) {
                                InputField(
                                    label: "Server Name",
                                    isFocused: focusedField == .name
                                ) {
                                    TextField("My Server", text: $draft.serverName)
                                        .focused($focusedField, equals: .name)
                                        .textContentType(.none)
                                        .autocorrectionDisabled()
                                        .onAppear {
                                            if draft.serverName.isEmpty && !draft.host.isEmpty {
                                                draft.serverName = draft.host
                                            }
                                        }
                                }
                                .padding(DS.cardPadding)
                            }
                        }
                    }
                    .staggeredReveal(index: 0, trigger: animationTrigger)

                    // MARK: Address card
                    VStack(alignment: .leading, spacing: 8) {
                        DSSectionHeader(title: "Address")
                        Card {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Host")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DS.textSecondary)
                                    TextField("192.168.1.100", text: $draft.host)
                                        .focused($focusedField, equals: .host)
#if os(iOS)
                                        .textInputAutocapitalization(.never)
#endif
                                        .autocorrectionDisabled()
                                        .textContentType(.none)
                                        .font(DS.inputFont)
                                        .foregroundStyle(DS.textPrimary)
                                        .frame(height: 52)
                                        .padding(.horizontal, 14)
                                        .background(
                                            DS.surfaceSecondary,
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(
                                                    focusedField == .host
                                                        ? DS.accentPrimary.opacity(0.6)
                                                        : DS.strokeSubtle,
                                                    lineWidth: 1
                                                )
                                        )
                                        .onChange(of: draft.host) {
                                            testPassed = false
                                            authTestStatus = nil
                                            authTestSucceeded = false
                                        }
                                }
                                .frame(maxWidth: .infinity)

                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Port")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DS.textSecondary)
                                    TextField("22", text: $portText)
                                        .focused($focusedField, equals: .port)
                                        .keyboardType(.numberPad)
                                        .monospacedDigit()
                                        .textContentType(.none)
                                        .font(DS.inputFont)
                                        .foregroundStyle(DS.textPrimary)
                                        .frame(height: 52)
                                        .padding(.horizontal, 14)
                                        .background(
                                            DS.surfaceSecondary,
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(
                                                    focusedField == .port
                                                        ? DS.accentPrimary.opacity(0.6)
                                                        : DS.strokeSubtle,
                                                    lineWidth: 1
                                                )
                                        )
                                        .onChange(of: portText) { _, newValue in
                                            draft.port = Int(newValue.filter(\.isNumber)) ?? 22
                                            testPassed = false
                                            authTestStatus = nil
                                            authTestSucceeded = false
                                        }
                                }
                                .frame(width: 80)
                            }
                            .padding(DS.cardPadding)
                        }
                    }
                    .staggeredReveal(index: 1, trigger: animationTrigger)
                }
            },
            bottomBar: {
                OnboardingBottomBar(
                    primaryTitle: "Continue",
                    primaryDisabled: draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
                        .isEmpty,
                    onPrimary: onContinue
                )
            }
        )
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    focusedField = nil
                }
            }
        }
    }
}

private struct ConnectionAuthStep: View {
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
    let onComplete: () -> Void

    enum AuthField: Hashable {
        case username, password, sudo
    }
    @FocusState private var focusedField: AuthField?
    @State private var showKeyLibraryPicker = false

    var body: some View {
        OnboardingContainer(
            title: "Authentication",
            subtitle: nil,
            contentPadding: EdgeInsets(
                top: 0,
                leading: DS.screenPadding,
                bottom: 16,
                trailing: DS.screenPadding
            ),
            ignoreKeyboard: true,
            content: {
                VStack(spacing: DS.sectionSpacing) {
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
#else
                                    NoAutofillTextField(
                                        text: $draft.username,
                                        placeholder: "root"
                                    )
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
                                }

                                Text(
                                    "Provide your sudo password to enable journal access, service management, and other privileged commands."
                                )
                                .font(.caption)
                                .foregroundStyle(DS.textSecondary)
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
                    }
                    OnboardingBottomBar(
                        primaryTitle: testPassed ? "Finish & Connect" : "Test Connection",
                        primaryDisabled: authTestRunning || draft.host.isEmpty
                            || draft.username.isEmpty,
                        isLoading: authTestRunning,
                        onPrimary: {
                            if testPassed {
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

    @ViewBuilder
    private var authFields: some View {
        switch draft.authChoice {
        case .password:
            InputField(
                label: "Password",
                isFocused: focusedField == .password
            ) {
                NoAutofillSecureField(text: $draft.password, placeholder: "Password")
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
                            .foregroundStyle(DS.accentPrimary)
                            .font(.body)
                        Text("Key imported (\(data.count) bytes)")
                            .font(.subheadline)
                            .foregroundStyle(DS.textPrimary)
                        Spacer()
                        Button("Remove") {
                            draft.keyData = nil
                            testPassed = false
                            authTestStatus = nil
                            authTestSucceeded = false
                        }
                        .font(.subheadline)
                        .foregroundStyle(DS.textSecondary)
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

                Button {
                    isDocumentPickerPresented = true
                } label: {
                    Label(
                        draft.keyData == nil ? "Import Private Key" : "Replace Key",
                        systemImage: "key.fill"
                    )
                }
                .buttonStyle(DSSecondaryButtonStyle())

                Button {
                    showKeyLibraryPicker = true
                } label: {
                    Label("Choose from Library", systemImage: "key.horizontal")
                }
                .buttonStyle(DSSecondaryButtonStyle())
                .sheet(isPresented: $showKeyLibraryPicker) {
                    KeyLibraryPickerSheet { record in
                        if let data = SSHKeyStore.shared.keyData(for: record) {
                            draft.keyData = data
                            testPassed = false
                            authTestStatus = nil
                            authTestSucceeded = false
                        }
                        showKeyLibraryPicker = false
                    }
                }

                if let error = keyImportError {
                    OnboardingInlineNotice(text: error, kind: .error, isVerbatim: true)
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

// MARK: - Reusable Onboarding Components

struct OnboardingContainer<Content: View, BottomBar: View>: View {
    let title: String
    let subtitle: String?
    let progress: (current: Int, total: Int)?
    let contentPadding: EdgeInsets
    let ignoreKeyboard: Bool
    @ViewBuilder let content: Content
    @ViewBuilder let bottomBar: BottomBar

    init(
        title: String,
        subtitle: String? = nil,
        progress: (current: Int, total: Int)? = nil,
        contentPadding: EdgeInsets = EdgeInsets(
            top: 0,
            leading: DS.screenPadding,
            bottom: DS.sectionSpacing,
            trailing: DS.screenPadding
        ),
        ignoreKeyboard: Bool = false,
        @ViewBuilder content: () -> Content,
        @ViewBuilder bottomBar: () -> BottomBar
    ) {
        self.title = title
        self.subtitle = subtitle
        self.progress = progress
        self.contentPadding = contentPadding
        self.ignoreKeyboard = ignoreKeyboard
        self.content = content()
        self.bottomBar = bottomBar()
    }

    var body: some View {
        Group {
            if ignoreKeyboard {
                AppShell(
                    content: {
                        contentStack
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    },
                    footer: {
                        OnboardingPinnedCTA {
                            bottomBar
                        }
                    }
                )
                .ignoresSafeArea(.keyboard)
            } else {
                AppShell(
                    content: {
                        contentStack
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    },
                    footer: {
                        OnboardingPinnedCTA {
                            bottomBar
                        }
                    }
                )
            }
        }
    }

    private var contentStack: some View {
        VStack(alignment: .leading, spacing: 0) {
            OnboardingHeader(
                title: title,
                subtitle: subtitle,
                progress: progress
            )
            .padding(.horizontal, DS.screenPadding)
            .padding(.top, 14)

            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(contentPadding)
        }
        .safeAreaPadding(.top, 10)
    }
}

struct OnboardingHeader: View {
    let title: String
    let subtitle: String?
    let progress: (current: Int, total: Int)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !title.isEmpty {
                Text(title)
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .staggeredReveal(index: 0, trigger: title)
            }

            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(DS.textSecondary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .staggeredReveal(index: 1, trigger: title)
            }
        }
        .padding(.bottom, 8)
    }
}

struct OnboardingPinnedCTA<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, DS.screenPadding)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(DS.backgroundEnd)
    }
}

struct OnboardingBottomBar: View {
    let primaryTitle: String
    var primaryDisabled: Bool = false
    var isLoading: Bool = false
    var loadingTitle: String? = nil
    let onPrimary: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppViewModel.self) private var viewModel

    var body: some View {
        Button(action: onPrimary) {
            ZStack {
                if isLoading {
                    HStack(spacing: 8) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(.white)
                            .scaleEffect(0.9)
                        Text(loadingTitle ?? primaryTitle)
                    }
                    .transition(.opacity.combined(with: .scale))
                } else {
                    Text(primaryTitle)
                        .transition(.opacity.combined(with: .scale))
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(OnboardingPrimaryButtonStyle())
        .disabled(primaryDisabled)
        .simultaneousGesture(
            TapGesture().onEnded {
                guard !primaryDisabled else { return }
                viewModel.triggerHaptic(.light)
            }
        )
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: isLoading)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: primaryTitle)
    }
}

struct OnboardingPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .frame(minHeight: 50)
            .frame(maxWidth: .infinity)
            .foregroundStyle(Color.white)
            .background(backgroundColor(isPressed: configuration.isPressed))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.15), value: configuration.isPressed)
    }

    private func backgroundColor(isPressed: Bool) -> some ShapeStyle {
        if !isEnabled {
            return AnyShapeStyle(DS.accent.opacity(0.4))
        }
        return AnyShapeStyle(DS.accent.opacity(isPressed ? 0.85 : 1.0))
    }
}

struct OnboardingSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .frame(minHeight: 50)
            .frame(maxWidth: .infinity)
            .foregroundStyle(DS.textPrimary)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.5)
            )
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.15), value: configuration.isPressed)
    }

    private var borderColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.08)
    }
}

struct OnboardingFieldGroup<Content: View>: View {
    let title: String
    let compact: Bool
    @ViewBuilder let content: Content

    init(title: String, compact: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.compact = compact
        self.content = content()
    }

    var body: some View {
        let innerSpacing: CGFloat = compact ? 6 : 12
        let padding: CGFloat = compact ? 10 : 14

        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DS.textSecondary)

            VStack(alignment: .leading, spacing: innerSpacing) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(padding: padding)
        }
    }
}

struct OnboardingLabeledField<Field: View>: View {
    let label: String
    let hint: String?
    let compact: Bool
    let field: Field
    @Environment(\.colorScheme) private var colorScheme

    init(label: String, hint: String? = nil, compact: Bool = false, @ViewBuilder field: () -> Field)
    {
        self.label = label
        self.hint = hint
        self.compact = compact
        self.field = field()
    }

    var body: some View {
        let spacing: CGFloat = compact ? 3 : 6
        let fieldPadding: CGFloat = compact ? 6 : 10

        return VStack(alignment: .leading, spacing: spacing) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DS.textPrimary)
            if let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(DS.textSecondary)
            }
            field
                .textFieldStyle(.plain)
                .font(.body)
                .foregroundStyle(DS.textPrimary)
                .padding(fieldPadding)
                .background(
                    fieldBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(fieldBorder, lineWidth: 1)
                )
        }
    }

    private var fieldBackground: AnyShapeStyle {
        AnyShapeStyle(colorScheme == .dark ? .ultraThinMaterial : .thinMaterial)
    }

    private var fieldBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.12)
    }
}

struct OnboardingInlineNotice: View {
    enum Kind { case error, success, info }
    let text: String
    let kind: Kind
    var isVerbatim: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
            if isVerbatim {
                Text(verbatim: text)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(text)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .foregroundStyle(foregroundColor)
        .padding(12)
        .background(
            backgroundColor.opacity(0.12),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var iconName: String {
        switch kind {
        case .error: return "exclamationmark.triangle.fill"
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private var foregroundColor: Color {
        switch kind {
        case .error: return DS.destructive
        case .success: return DS.success
        case .info: return DS.accent
        }
    }

    private var backgroundColor: Color {
        switch kind {
        case .error: return DS.destructive
        case .success: return DS.success
        case .info: return DS.accent
        }
    }
}

// MARK: - InputField

private struct InputField<F: View>: View {
    let label: String
    var isFocused: Bool = false
    @ViewBuilder let field: () -> F

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DS.textSecondary)

            field()
                .font(DS.inputFont)
                .foregroundStyle(DS.textPrimary)
                .frame(height: 52)
                .padding(.horizontal, 14)
                .background(
                    DS.surfaceSecondary,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            isFocused ? DS.accentPrimary.opacity(0.6) : DS.strokeSubtle,
                            lineWidth: 1
                        )
                )
        }
    }
}

// MARK: - Support Models

struct ServerDraft {
    var host: String
    var port: Int
    var distro: DistroFamily
    var username: String
    var authChoice: AuthChoice
    var password: String
    var keyData: Data?
    var serverName: String
    var sudoPassword: String  // Optional sudo password for journal access

    enum AuthChoice: String, CaseIterable, Identifiable, Hashable {
        case password
        case sshKey
        case none
        var id: String { rawValue }
    }

    static func prefilled() -> ServerDraft {
        ServerDraft(
            host: "",
            port: 22,
            distro: .debian,
            username: "",
            authChoice: .password,
            password: "",
            keyData: nil,
            serverName: "",
            sudoPassword: ""
        )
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
