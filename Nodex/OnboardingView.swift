import SwiftUI
import UniformTypeIdentifiers

// MARK: - Onboarding Flow

struct OnboardingFlow: View {
    @EnvironmentObject private var viewModel: AppViewModel
    var onComplete: (HostConfig, Bool) -> Void
    
    @State private var step: Step
    @State private var draft = ServerDraft.prefilled()
    @State private var portText = "22"
    @State private var authTestStatus: String?
    @State private var authTestRunning = false
    @State private var testPassed = false
    @State private var isDocumentPickerPresented = false
    @State private var keyImportError: String?
    
    private enum Step: Int, CaseIterable {
        case welcome
        case connection
    }
    
    init(onComplete: @escaping (HostConfig, Bool) -> Void, hasExistingServers: Bool) {
        self.onComplete = onComplete
        self._step = State(initialValue: hasExistingServers ? .connection : .welcome)
    }
    
    var body: some View {
        NavigationStack {
            AppShell(content: {
                Group {
                    switch step {
                    case .welcome:
                        WelcomeStep(onContinue: {
                            withAnimation(stepAnimation) { step = .connection }
                        })
                    case .connection:
                        ConnectionStep(
                            draft: $draft,
                            portText: $portText,
                            authTestRunning: $authTestRunning,
                            authTestStatus: $authTestStatus,
                            testPassed: $testPassed,
                            isDocumentPickerPresented: $isDocumentPickerPresented,
                            keyImportError: $keyImportError,
                            onTest: { Task { await testAuthentication() } },
                            onComplete: {
                                finishAndConnect()
                            }
                        )
                    }
                }
                .transition(stepTransition)
                .animation(stepAnimation, value: step)
            })
            .toolbar {
                if step == .connection && viewModel.servers.isEmpty {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(action: { withAnimation(stepAnimation) { step = .welcome } }) {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                Text("Back")
                            }
                        }
                    }
                }
            }
            .sheet(isPresented: $isDocumentPickerPresented) {
                DocumentPicker { url in
                    importKey(from: url)
                }
            }
        }
    }

    private var stepTransition: AnyTransition {
        .opacity.combined(with: .move(edge: .trailing))
    }

    private var stepAnimation: Animation {
        .spring(response: 0.45, dampingFraction: 0.9)
    }
    
    private func testAuthentication() async {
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
        authTestStatus = nil
        testPassed = false
        
        do {
            // Test connection
            _ = try await SSHClient.shared.execute(
                on: config,
                rawCommand: "echo ok",
                timeout: 10
            )
            
            // Detect distro
            let osRelease = try await SSHClient.shared.execute(on: config, command: .detectDistro, timeout: 5)
            if let detected = detectDistro(from: osRelease) {
                draft.distro = detected
                authTestStatus = "✓ Connected to \(detected.displayName)"
            } else {
                authTestStatus = "✓ Authentication succeeded"
            }
            testPassed = true
            HapticManager.success()
        } catch {
            authTestStatus = "✗ Failed: \(error.localizedDescription)"
            HapticManager.error()
        }
        
        KeychainHelper.delete(id: tempID)
        authTestRunning = false
    }
    
    private func detectDistro(from output: String) -> DistroFamily? {
        let lines = output.split(separator: "\n")
        var props: [String: String] = [:]
        
        for line in lines {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"")))}
            if parts.count == 2 {
                props[parts[0]] = parts[1].lowercased()
            }
        }
        
        // 1. Try primary ID first (highest accuracy)
        if let id = props["ID"] {
            if id.contains("ubuntu") { return .debian }
            if id.contains("debian") { return .debian }
            if id.contains("almalinux") || id.contains("rocky") || id.contains("centos") || id.contains("rhel") { return .rhel }
            if id.contains("fedora") { return .fedora }
            if id.contains("opensuse") { return .opensuse }
            if id.contains("suse") || id.contains("sled") { return .suse }
            if id.contains("manjaro") { return .arch }
            if id.contains("arch") { return .arch }
            if id.contains("pop") || id.contains("mint") || id.contains("elementary") { return .debian }
        }
        
        // 2. Fallback to ID_LIKE or full string search
        let lower = output.lowercased()
        if lower.contains("ubuntu") { return .debian }
        if lower.contains("almalinux") || lower.contains("rocky") || lower.contains("centos") { return .rhel }
        if lower.contains("fedora") { return .fedora }
        if lower.contains("debian") { return .debian }
        if lower.contains("rhel") || lower.contains("red hat") { return .rhel }
        if lower.contains("opensuse") { return .opensuse }
        if lower.contains("suse") || lower.contains("sled") { return .suse }
        if lower.contains("manjaro") { return .arch }
        if lower.contains("arch") { return .arch }
        if lower.contains("pop") || lower.contains("mint") || lower.contains("elementary") { return .debian }
        
        return nil
    }
    
    private func authTestConfig() -> (HostConfig, String)? {
        guard !draft.host.isEmpty else { return nil }
        let username = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.authChoice != .none && username.isEmpty { return nil }
        
        let tempID = UUID().uuidString
        let auth: AuthMethod = switch draft.authChoice {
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
        do {
            let data = try Data(contentsOf: url)
            draft.keyData = data
            keyImportError = nil
            testPassed = false
        } catch {
            keyImportError = "Failed to read key: \(error.localizedDescription)"
        }
    }
    
    private func finishAndConnect() {
        let serverID = UUID()
        let credID = UUID().uuidString
        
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
        } catch {
            debugPrint("Failed to save credentials: \(error)")
        }
        
        let auth: AuthMethod = switch draft.authChoice {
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
            pollIntervalSeconds: 10,
            alertLookbackMinutes: 60,
            distro: draft.distro
        )
        onComplete(hostConfig, draft.authChoice != .none)
    }
}

// MARK: - Steps

private struct WelcomeStep: View {
    let onContinue: () -> Void
    @State private var animationTrigger = UUID()
    
    var body: some View {
        OnboardingContainer(
            title: "",
            subtitle: nil,
            content: {
                VStack(spacing: 20) {
                    Image(systemName: "server.rack")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 80, height: 80)
                        .foregroundStyle(Color.accentColor)
                        .padding(24)
                        .background(Circle().fill(Color.accentColor.opacity(0.1)))
                        .staggeredReveal(index: 0, trigger: animationTrigger)

                    VStack(spacing: 8) {
                        Text("Nodex")
                            .font(AppTypography.largeTitle)
                        Text("Linux monitoring in your pocket")
                            .font(AppTypography.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .staggeredReveal(index: 1, trigger: animationTrigger)

                    GlassCard(padding: 16) {
                        VStack(alignment: .leading, spacing: 12) {
                            FeatureRow(icon: "bolt.horizontal.fill", text: "Real-time metrics via SSH", tint: .orange)
                            FeatureRow(icon: "chart.line.uptrend.xyaxis", text: "CPU, Memory, and Disk monitoring", tint: .semanticBlue)
                            FeatureRow(icon: "shippingbox.fill", text: "Docker and Systemd management", tint: .semanticGreen)
                        }
                    }
                    .staggeredReveal(index: 2, trigger: animationTrigger)
                }
                .onAppear { animationTrigger = UUID() }
            },
            bottomBar: {
                OnboardingBottomBar(primaryTitle: "Get Started", onPrimary: onContinue)
            }
        )
    }
}

private struct FeatureRow: View {
    let icon: String
    let text: String
    let tint: Color
    
    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 32)
            
            Text(text)
                .font(AppTypography.body)
        }
    }
}

private struct ConnectionStep: View {
    @Binding var draft: ServerDraft
    @Binding var portText: String
    @Binding var authTestRunning: Bool
    @Binding var authTestStatus: String?
    @Binding var testPassed: Bool
    @Binding var isDocumentPickerPresented: Bool
    @Binding var keyImportError: String?
    @State private var animationTrigger = UUID()
    
    let onTest: () -> Void
    let onComplete: () -> Void

    enum Field: Hashable {
        case name, host, port, username, password
    }
    @FocusState private var focusedField: Field?
    
    var body: some View {
        OnboardingContainer(
            title: "Connection",
            subtitle: "Enter your server's SSH details.",
            content: {
                VStack(spacing: 20) {
                    OnboardingFieldGroup(title: "Identity") {
                        OnboardingLabeledField(label: "Name", showDivider: false) {
                            TextField("My Production Server", text: $draft.serverName)
                                .focused($focusedField, equals: .name)
                                .onAppear {
                                    if draft.serverName.isEmpty && !draft.host.isEmpty { draft.serverName = draft.host }
                                }
                        }
                    }
                    .staggeredReveal(index: 0, trigger: animationTrigger)

                    OnboardingFieldGroup(title: "Address") {
                        OnboardingLabeledField(label: "Host") {
                            TextField("192.168.1.100 or server.com", text: $draft.host)
                                .focused($focusedField, equals: .host)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .textContentType(.none)
                                .onChange(of: draft.host) { testPassed = false }
                        }
                        
                        OnboardingLabeledField(label: "Port", showDivider: false) {
                            TextField("22", text: $portText)
                                .focused($focusedField, equals: .port)
                                .keyboardType(.numberPad)
                                .textContentType(.none)
                                .onChange(of: portText) { _, newValue in
                                    draft.port = Int(newValue.filter(\.isNumber)) ?? 22
                                    testPassed = false
                                }
                        }
                    }
                    .staggeredReveal(index: 1, trigger: animationTrigger)
                    
                    OnboardingFieldGroup(title: "Authentication") {
                        OnboardingLabeledField(label: "Username", showDivider: true) {
                            TextField("root or your-user", text: $draft.username)
                                .focused($focusedField, equals: .username)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .textContentType(.none)
                                .onChange(of: draft.username) { testPassed = false }
                        }
                        
                        VStack(spacing: 0) {
                            AppSegmentedControl(selection: $draft.authChoice, options: ServerDraft.AuthChoice.allCases) { choice in
                                switch choice {
                                case .password: return "Password"
                                case .sshKey: return "Key"
                                case .none: return "Later"
                                }
                            }
                            .padding(Spacing.m)
                            .onChange(of: draft.authChoice) { testPassed = false }
                            
                            authFields
                        }
                    }
                    .staggeredReveal(index: 2, trigger: animationTrigger)
                    
                    if let status = authTestStatus {
                        OnboardingInlineNotice(
                            text: status,
                            kind: status.hasPrefix("✓") ? .success : .error
                        )
                        .staggeredReveal(index: 3, trigger: animationTrigger)
                    }
                }
                .onAppear { animationTrigger = UUID() }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            },
            bottomBar: {
                if focusedField == nil || focusedField == .name {
                    OnboardingBottomBar(
                        primaryTitle: testPassed ? "Finish & Connect" : "Test Connection",
                        primaryDisabled: authTestRunning || draft.host.isEmpty || draft.username.isEmpty,
                        showProgress: authTestRunning,
                        onPrimary: {
                            if testPassed {
                                onComplete() 
                            } else {
                                onTest()
                            }
                        }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        )
        .animation(.easeOut(duration: 0.2), value: focusedField)
        .animation(.default, value: testPassed)
    }
    
    @ViewBuilder
    private var authFields: some View {
        switch draft.authChoice {
        case .password:
            VStack(spacing: 0) {
                Rectangle()
                    .fill(SurfaceColor.separator)
                    .frame(height: 0.5)
                OnboardingLabeledField(label: "Password", showDivider: false) {
                    SecureField("Password", text: $draft.password)
                        .focused($focusedField, equals: .password)
                        .textContentType(.oneTimeCode)
                        .onChange(of: draft.password) { testPassed = false }
                }
            }
        case .sshKey:
            VStack(alignment: .leading, spacing: 0) {
                Rectangle()
                    .fill(SurfaceColor.separator)
                    .frame(height: 0.5)
                VStack(alignment: .leading, spacing: 8) {
                    if let data = draft.keyData {
                        Label("Key loaded (\(data.count) bytes)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(AppTypography.caption)
                    }
                    
                    Button {
                        isDocumentPickerPresented = true
                    } label: {
                        Label("Import Private Key", systemImage: "key.fill")
                            .font(AppTypography.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.accentColor.opacity(0.2), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    
                    if let error = keyImportError {
                        Text(error).font(AppTypography.caption2).foregroundStyle(.red)
                    }
                }
                .padding(Spacing.m)
            }
        case .none:
            VStack(spacing: 0) {
                Rectangle()
                    .fill(SurfaceColor.separator)
                    .frame(height: 0.5)
                Text("Credentials can be added later in settings.")
                    .font(AppTypography.caption)
                    .foregroundStyle(.secondary)
                    .padding(Spacing.m)
            }
        }
    }
}

// MARK: - Reusable Onboarding Components

struct OnboardingContainer<Content: View, BottomBar: View>: View {
    let title: String
    let subtitle: String?
    let progress: (current: Int, total: Int)?
    @ViewBuilder let content: Content
    @ViewBuilder let bottomBar: BottomBar

    init(
        title: String,
        subtitle: String? = nil,
        progress: (current: Int, total: Int)? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder bottomBar: () -> BottomBar
    ) {
        self.title = title
        self.subtitle = subtitle
        self.progress = progress
        self.content = content()
        self.bottomBar = bottomBar()
    }

    var body: some View {
        AppShell(content: {
            ScrollView {
                VStack(spacing: 0) {
                    OnboardingHeader(
                        title: title,
                        subtitle: subtitle,
                        progress: progress
                    )
                    .padding(.horizontal, Spacing.screenPadding)
                    
                    content
                        .frame(maxWidth: .infinity, alignment: .top)
                }
            }
        }, footer: {
            bottomBar
        })
    }
}

struct OnboardingHeader: View {
    @Environment(\.verticalSizeClass) private var vSizeClass
    let title: String
    let subtitle: String?
    let progress: (current: Int, total: Int)?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if let progress {
                StepIndicator(currentStep: progress.current, totalSteps: progress.total)
            }

            if !title.isEmpty {
                Text(title)
                    .font(vSizeClass == .compact ? .title2.bold() : .largeTitle.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, vSizeClass == .compact ? Spacing.s : Spacing.m)
        .padding(.bottom, Spacing.m)
    }
}

struct StepIndicator: View {
    let currentStep: Int
    let totalSteps: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<totalSteps, id: \.self) {
                index in
                Capsule()
                    .fill(index <= currentStep ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: index == currentStep ? 24 : 8, height: 4)
            }
        }
        .padding(.bottom, 4)
    }
}

struct OnboardingBottomBar: View {
    let primaryTitle: String
    var primaryDisabled: Bool = false
    var showProgress: Bool = false
    let onPrimary: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onPrimary) {
            ZStack {
                if showProgress {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                            .tint(.white)
                        Text(primaryTitle)
                    }
                    .transition(.opacity.combined(with: .scale))
                } else {
                    Text(primaryTitle)
                        .transition(.opacity.combined(with: .scale))
                }
            }
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(primaryDisabled)
        .simultaneousGesture(
            TapGesture().onEnded {
                guard !primaryDisabled else { return }
                HapticManager.lightTap()
            }
        )
        .padding(.bottom, Spacing.m)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: showProgress)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: primaryTitle)
    }
}

struct OnboardingFieldGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Spacing.s)

            GlassCard(padding: 0) {
                VStack(spacing: 0) {
                    content
                }
            }
        }
    }
}

struct OnboardingLabeledField<Field: View>: View {
    let label: String
    var showDivider: Bool = true
    let field: Field

    init(label: String, showDivider: Bool = true, @ViewBuilder field: () -> Field) {
        self.label = label
        self.showDivider = showDivider
        self.field = field()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(label)
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 80, alignment: .leading)
                    .foregroundStyle(SurfaceColor.textSecondary)
                
                field
                    .textFieldStyle(.plain)
            }
            .padding(Spacing.m)
            
            if showDivider {
                Rectangle()
                    .fill(SurfaceColor.separator)
                    .frame(height: 0.5)
            }
        }
    }
}

struct OnboardingInlineNotice: View {
    enum Kind { case error, success }
    let text: String
    let kind: Kind

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: kind == .error ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .foregroundStyle(kind == .error ? .red : .green)
        .padding(12)
        .background((kind == .error ? Color.red : Color.green).opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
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
            serverName: ""
        )
    }
}

// MARK: - Document Picker

struct DocumentPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void
    
    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }
    
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data, .item, .text], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }
    
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
    
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }
        
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            onPick(url)
        }
    }
}

// MARK: - Wrapper for legacy code compatibility

struct OnboardingView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    let draft: ServerDraft
    let onComplete: (HostConfig, Bool) -> Void
    
    var body: some View {
        OnboardingFlow(onComplete: onComplete, hasExistingServers: !viewModel.servers.isEmpty)
    }
}
