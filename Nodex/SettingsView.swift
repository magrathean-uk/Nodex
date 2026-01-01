import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var showingOnboarding = false
    @AppStorage("com.nodex.theme") private var themeSelection: Int = 0

    var body: some View {
        AppShell {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xxl) {
                    serverPickerSection
                    connectionSection
                    pollingSection
                    appearanceSection
                }
                .padding(.horizontal, Spacing.screenPadding)
                .padding(.vertical, Spacing.s) // Reduced top padding
            }
        }
        .navigationTitle("") // Removed title
        .sheet(isPresented: $showingOnboarding) {
            OnboardingView(draft: ServerDraft.prefilled()) { server, shouldConnect in
                viewModel.addServer(server)
                if viewModel.autoConnect {
                    Task { await viewModel.connect() }
                }
                showingOnboarding = false
            }
            .presentationDetents([.large])
        }
    }
}

private extension SettingsView {
    var serverPickerSection: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            SectionHeader(title: "Servers")

            if viewModel.servers.isEmpty {
                Text("No servers configured yet.")
                    .font(AppTypography.body)
                    .foregroundStyle(SurfaceColor.textSecondary)
            } else {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    ForEach(viewModel.servers) { server in
                        NavigationLink {
                            ServerDetailView(server: server)
                        } label: {
                            ServerRowCard(
                                icon: "server.rack",
                                title: server.displayName,
                                subtitle: server.hostname
                            ) {
                                statusPill(for: server)
                            }
                            .contentShape(Rectangle())
                        }
                    }
                    .onDelete { indexSet in
                        for index in indexSet {
                            let id = viewModel.servers[index].id
                            viewModel.deleteServer(id)
                        }
                    }
                }
            }

            // Compact Add Server Button
            Button(action: { showingOnboarding = true }) {
                Text("Add Server")
                    .font(AppTypography.body.weight(.medium))
                    .foregroundStyle(SurfaceColor.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(SurfaceColor.surface2, in: RoundedRectangle(cornerRadius: Radii.button, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Radii.button, style: .continuous)
                            .stroke(SurfaceColor.separator, lineWidth: 0.5)
                    )
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    func serverRow(for server: HostConfig) -> some View {
        HStack {
            Image(systemName: "server.rack")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            
            VStack(alignment: .leading, spacing: 4) {
                Text(server.displayName)
                    .font(AppTypography.headline)
                HStack(spacing: 4) {
                    Text(server.hostname)
                        .font(AppTypography.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.secondary)
                    Chip(text: server.distro.displayName, color: .semanticBlue)
                }
            }
            Spacer()
            statusPill(for: server)
        }
        .padding(.vertical, 4)
    }

    private func statusPill(for server: HostConfig) -> some View {
        let isActive = server.id == viewModel.selectedServerID
        let isConnected = isActive && viewModel.connectionState == .connected
        let text = isConnected ? "Active" : (isActive ? "Idle" : "Inactive")
        let color: Color = isConnected ? .semanticGreen : (isActive ? .semanticYellow : .secondary)
        return Chip(text: text, color: color)
    }

    var connectionSection: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            SectionHeader(title: "Connection")

            SurfaceCard {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    Toggle("Auto-connect", isOn: $viewModel.autoConnect)
                        .font(AppTypography.body)
                }
            }
        }
    }

    var pollingSection: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            SectionHeader(title: "Polling & Alerts")

            if let active = activeServerBinding {
                SurfaceCard {
                    VStack(alignment: .leading, spacing: Spacing.m) {
                        Stepper(value: active.pollIntervalSeconds, in: 2...120, step: 1) {
                            LabeledContent("Poll interval", value: "\(active.wrappedValue.pollIntervalSeconds)s")
                                .font(AppTypography.body)
                        }

                        Text("Intervals below 5s may increase load on your device and server.")
                            .font(AppTypography.caption)
                            .foregroundStyle(SurfaceColor.textSecondary)

                        VStack(alignment: .leading, spacing: Spacing.s) {
                            Text("Alert lookback")
                                .font(AppTypography.body)
                            Picker("Alert lookback", selection: active.alertLookbackMinutes) {
                                ForEach([15, 30, 60, 120], id: \.self) { minutes in
                                    Text("\(minutes) min").tag(minutes)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                    }
                }
            } else {
                SurfaceCard {
                    Text("Select a server to adjust polling settings.")
                        .font(AppTypography.body)
                        .foregroundStyle(SurfaceColor.textSecondary)
                }
            }
        }
    }

    var appearanceSection: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            SectionHeader(title: "Appearance")

            SurfaceCard {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    Text("Theme")
                        .font(AppTypography.body)
                    Picker("Theme", selection: $themeSelection) {
                        Text("System").tag(0)
                        Text("Light").tag(1)
                        Text("Dark").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
    }
    
    private var currentServerLabel: String {
        guard let server = viewModel.servers.first(where: { $0.id == viewModel.selectedServerID }) else {
            return "None"
        }
        switch viewModel.connectionState {
        case .connected:
            return "\(server.displayName) (Connected)"
        case .connecting:
            return "\(server.displayName) (Connecting)"
        case .disconnected:
            return "\(server.displayName) (Idle)"
        case .error:
            return "\(server.displayName) (Error)"
        }
    }
    
    var activeServerBinding: Binding<HostConfig>? {
        guard let selected = viewModel.selectedServerID,
              let index = viewModel.servers.firstIndex(where: { $0.id == selected }) else {
            return nil
        }
        return Binding(
            get: { viewModel.servers[index] },
            set: { viewModel.updateServer($0) }
        )
    }
}

struct ServerDetailView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var workingServer: HostConfig
    @State private var authChoice: ServerDraft.AuthChoice
    @State private var password: String = ""
    @State private var keyData: Data?
    @State private var showingPicker = false
    @State private var showPowerActionAlert = false
    @State private var selectedPowerAction: ServerPowerAction?
    @State private var sudoPassword = ""
    @State private var powerActionResult: String?
    @State private var isPowerActionInProgress = false
    @State private var portText: String = ""
    
    init(server: HostConfig) {
        _workingServer = State(initialValue: server)
        _portText = State(initialValue: "\(server.port)")
        
        switch server.authMethod {
        case .password(let id):
            _authChoice = State(initialValue: .password)
            if let data = KeychainHelper.read(id: id), let pwd = String(data: data, encoding: .utf8) {
                _password = State(initialValue: pwd)
            }
        case .keyData(let id):
            _authChoice = State(initialValue: .sshKey)
            if let data = KeychainHelper.read(id: id) {
                _keyData = State(initialValue: data)
            }
        case .keyFile:
            _authChoice = State(initialValue: .sshKey)
            _keyData = State(initialValue: nil)
        case .none:
            _authChoice = State(initialValue: .none)
        }
    }
    
    var body: some View {
        Form {
            Section("Host") {
                TextField("Display name", text: $workingServer.displayName)
                TextField("Host", text: $workingServer.hostname)
                    .textInputAutocapitalization(.never)
                    .textContentType(.none)
                TextField("Port", text: $portText)
                    .keyboardType(.numberPad)
                    .textContentType(.none)
                    .onChange(of: portText) { _, newValue in
                        let filtered = newValue.filter(\.isNumber)
                        if filtered != newValue { portText = filtered }
                        workingServer.port = Int(filtered) ?? workingServer.port
                    }
                
                Picker("Distribution", selection: $workingServer.distro) {
                    ForEach(DistroFamily.allCases) { distro in
                        Text(distro.displayName)
                            .tag(distro)
                    }
                }
            }
            
            Section("Authentication") {
                TextField("Username", text: $workingServer.username)
                    .textInputAutocapitalization(.never)
                    .textContentType(.none)
                Picker("Auth type", selection: $authChoice) {
                    Text("Password").tag(ServerDraft.AuthChoice.password)
                    Text("SSH Key").tag(ServerDraft.AuthChoice.sshKey)
                    Text("None").tag(ServerDraft.AuthChoice.none)
                }
                .pickerStyle(.segmented)
                
                switch authChoice {
                case .password:
                    SecureField("Password", text: $password)
                        .textContentType(.oneTimeCode)
                case .sshKey:
                    VStack(alignment: .leading, spacing: 6) {
                        if keyData != nil {
                            Text("Key loaded")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("No key selected")
                                .foregroundStyle(.secondary)
                        }
                        Button("Replace key…") { showingPicker = true }
                    }
                case .none:
                    Text("No credentials; set later if needed.")
                        .foregroundStyle(.secondary)
                }
            }
            
            Section("Connection") {
                Toggle(isOn: connectionBinding) {
                    Text("Connected")
                }
                .toggleStyle(.switch)
                
                HStack {
                    Text("Status")
                    Spacer()
                    Text(statusText)
                        .foregroundStyle(.secondary)
                }
                
                if workingServer.id != viewModel.selectedServerID {
                    Button("Mark as active") {
                        viewModel.selectServer(workingServer.id)
                        if viewModel.autoConnect {
                            Task { await viewModel.connect() }
                        }
                    }
                }
            }
            
            Section("Power Actions") {
                if viewModel.selectedServerID == workingServer.id && viewModel.connectionState == .connected {
                    ForEach(ServerPowerAction.allCases, id: \.self) { action in
                        Button(role: action.isDestructive ? .destructive : nil) {
                            HapticManager.selection()
                            selectedPowerAction = action
                            showPowerActionAlert = true
                        } label: {
                            Label(action.displayName, systemImage: action.icon)
                        }
                        .disabled(isPowerActionInProgress)
                    }
                    
                    if let result = powerActionResult {
                        Text(result)
                            .font(.caption)
                            .foregroundStyle(result.hasPrefix("✓") ? .green : .red)
                    }
                } else {
                    Text("Connect to this server to use power actions.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(workingServer.displayName)
        .onDisappear {
            persist()
        }
        .alert("Confirm \(selectedPowerAction?.displayName ?? "Action")", isPresented: $showPowerActionAlert) {
            SecureField("Sudo Password", text: $sudoPassword)
                .textContentType(.oneTimeCode)
            Button("Cancel", role: .cancel) {
                selectedPowerAction = nil
                sudoPassword = ""
            }
            Button(selectedPowerAction?.displayName ?? "Execute", role: .destructive) {
                if let action = selectedPowerAction {
                    performPowerAction(action)
                }
            }
        } message: {
            if let action = selectedPowerAction {
                Text("Are you sure you want to \(action.displayName.lowercased()) this server? This action cannot be undone.")
            }
        }
        .onChange(of: workingServer) { _, _ in persist() }
        .onChange(of: authChoice) { _, _ in persist() }
        .onChange(of: authChoice) { _, newValue in
            if newValue == .password { password = "" }
            if newValue == .sshKey { keyData = nil }
        }
        .onChange(of: password) { _, _ in persist() }
        .onChange(of: keyData) { _, _ in persist() }
        .fileImporter(isPresented: $showingPicker, allowedContentTypes: [.data, .item, .text], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                do {
                    keyData = try Data(contentsOf: url)
                    persist()
                } catch {
                    debugPrint("Key import failed: \(error.localizedDescription)")
                }
            case .failure(let error):
                debugPrint("Key import failed: \(error.localizedDescription)")
            }
        }
    }
    
    private var connectionBinding: Binding<Bool> {
        Binding<Bool>(
            get: {
                viewModel.selectedServerID == workingServer.id && viewModel.connectionState == .connected
            },
            set: { newValue in
                if newValue {
                    viewModel.selectServer(workingServer.id)
                    Task { await viewModel.connect() }
                } else {
                    viewModel.disconnect()
                }
            }
        )
    }
    
    private var statusText: String {
        if viewModel.selectedServerID != workingServer.id {
            return "Inactive"
        }
        switch viewModel.connectionState {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .disconnected: return "Disconnected"
        case .error(let msg): return msg
        }
    }
    
    private func persist() {
        var updated = workingServer
        let credID = workingServer.id.uuidString
        
        switch authChoice {
        case .password:
            if !password.isEmpty {
                try? KeychainHelper.save(id: credID, data: Data(password.utf8))
                updated.authMethod = .password(keychainID: credID)
            }
        case .sshKey:
            if let keyData {
                try? KeychainHelper.save(id: credID, data: keyData)
                updated.authMethod = .keyData(keychainID: credID)
            } else {
                updated.authMethod = .none
            }
        case .none:
            KeychainHelper.delete(id: credID)
            updated.authMethod = .none
        }
        viewModel.updateServer(updated)
    }
    
    private func performPowerAction(_ action: ServerPowerAction) {
        isPowerActionInProgress = true
        powerActionResult = nil
        
        Task {
            let result = await viewModel.serverPowerAction(action, sudoPassword: sudoPassword)
            
            await MainActor.run {
                switch result {
                case .success(let message):
                    powerActionResult = "✓ \(message)"
                case .failure(let error):
                    powerActionResult = "✗ \(error)"
                }
                isPowerActionInProgress = false
                sudoPassword = ""
                selectedPowerAction = nil
            }
        }
    }
}
