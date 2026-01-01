//
//  DockerView.swift
//  Nodex
//

import SwiftUI

struct DockerView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var selectedTab: DockerTab = .containers
    @State private var selectedContainer: DockerContainer?
    @State private var showingActionSheet = false
    @State private var actionResult: String?
    @State private var isPerformingAction = false
    @State private var isLoading = false
    @State private var sudoPassword = ""
    @State private var showPrivilegePrompt = false
    
    enum DockerTab: String, CaseIterable {
        case containers = "Containers"
        case images = "Images"
    }
    
    var body: some View {
        ZStack {
            AppBackground()
            
            VStack(spacing: 0) {
                // Connection banner
                if viewModel.connectionState != .connected {
                    connectionBanner
                        .padding()
                }
                
                if viewModel.dockerPermissionDenied {
                    privilegeErrorView
                        .padding()
                } else {
                    // Tab picker
                    AppSegmentedControl(selection: $selectedTab, options: DockerTab.allCases) { $0.rawValue }
                        .padding()
                    
                    // Content
                    if viewModel.capabilities?.hasDocker != true {
                        noDockerView
                    } else {
                        switch selectedTab {
                        case .containers:
                            containersList
                        case .images:
                            imagesList
                        }
                    }
                }
            }
        }
        .navigationTitle("Docker")
        .navigationBarTitleDisplayMode(.inline)
        .hapticRefreshable {
            await refresh()
        }
        .task {
            await refresh()
        }
        .sheet(item: $selectedContainer) { container in
            ContainerDetailSheet(container: container)
        }
        .sheet(isPresented: $showPrivilegePrompt) {
            privilegeSheet
        }
    }
    
    // MARK: - Connection Banner
    
    @ViewBuilder
    private var connectionBanner: some View {
         GlassCard(padding: 0) {
            HStack(spacing: 12) {
                Image(systemName: viewModel.connectionState == .connecting ? "bolt.horizontal" : "wifi.slash")
                    .foregroundStyle(viewModel.connectionState == .connecting ? Color.semanticYellow : .secondary)
                    .font(.title3)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(connectionStatusText)
                        .font(AppTypography.headline)
                    if case .error(let message) = viewModel.connectionState {
                        Text(message)
                            .font(AppTypography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                
                Spacer()
                
                if viewModel.connectionState == .connecting {
                    ProgressView()
                        .controlSize(.small)
                } else if viewModel.connectionState != .connected {
                    Button("Connect") {
                        Task { await viewModel.retryConnection() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(12)
        }
    }
    
    private var connectionStatusText: String {
        switch viewModel.connectionState {
        case .connected: return "Connected"
        case .connecting: return "Connecting..."
        case .disconnected: return "Disconnected"
        case .error: return "Connection Error"
        }
    }
    
    // MARK: - Permission Handling
    
    private var privilegeErrorView: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "lock.shield.fill")
                        .font(.title)
                        .foregroundStyle(.orange)
                    
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Permission Denied")
                            .font(AppTypography.headline)
                        Text("Docker daemon socket is not accessible. You can fix this by adding your user to the 'docker' group or providing sudo credentials.")
                            .font(AppTypography.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                
                HStack(spacing: 12) {
                    Button {
                        showPrivilegePrompt = true
                    } label: {
                        Text("Enable Privileged Mode")
                            .font(AppTypography.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    
                    Button {
                        // Just refresh without sudo (maybe they fixed it server side)
                        Task { await refresh() }
                    } label: {
                        Text("Retry")
                            .font(AppTypography.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }
    
    private var privilegeSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Text("To manage Docker containers, this app needs sudo privileges or the user must be in the 'docker' group.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    
                    SecureField("Sudo Password", text: $sudoPassword)
                        .textContentType(.oneTimeCode)
                } header: {
                    Text("Sudo Access")
                }
                
                Section {
                    Button("Enable & Retry") {
                        showPrivilegePrompt = false
                        Task { await refresh() }
                    }
                    .disabled(sudoPassword.isEmpty)
                }
            }
            .navigationTitle("Privileged Access")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showPrivilegePrompt = false }
                }
            }
        }
        .presentationDetents([.medium])
    }
    
    // MARK: - No Docker View
    
    private var noDockerView: some View {
        VStack(spacing: 16) {
            Image(systemName: "shippingbox.fill")
                .font(.system(size: 60))
                .foregroundStyle(.secondary.opacity(0.3))
            
            Text("Docker Not Available")
                .font(AppTypography.title2)
                .foregroundStyle(.secondary)
            
            Text("Docker is not installed or not accessible on this server.")
                .font(AppTypography.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            
            if viewModel.connectionState == .connected {
                Button {
                    Task { await refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    // MARK: - Containers List
    
    private var containersList: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if isLoading && viewModel.dockerContainers.isEmpty {
                    ProgressView("Loading containers...")
                        .frame(maxWidth: .infinity)
                        .padding(40)
                } else if viewModel.dockerContainers.isEmpty {
                    emptyContainersView
                } else {
                    if let result = actionResult {
                        Text(result)
                            .font(AppTypography.caption)
                            .foregroundStyle(result.hasPrefix("✓") ? .green : .red)
                            .padding(.horizontal)
                    }
                    
                    if !runningContainers.isEmpty {
                        ForEach(runningContainers) { container in
                            ContainerRow(container: container) {
                                selectedContainer = container
                            }
                        }
                    }
                    
                    if !stoppedContainers.isEmpty {
                        ForEach(stoppedContainers) { container in
                            ContainerRow(container: container) {
                                selectedContainer = container
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
    }
    
    private var emptyContainersView: some View {
        VStack(spacing: 12) {
            Image(systemName: "shippingbox")
                .font(.system(size: 48))
                .foregroundStyle(.secondary.opacity(0.3))
            Text("No Containers")
                .font(AppTypography.headline)
            Text("No Docker containers found on this server")
                .font(AppTypography.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(40)
    }
    
    private var runningContainers: [DockerContainer] {
        viewModel.dockerContainers.filter { $0.status == .running }
    }
    
    private var stoppedContainers: [DockerContainer] {
        viewModel.dockerContainers.filter { $0.status != .running }
    }
    
    // MARK: - Images List
    
    private var imagesList: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if isLoading && viewModel.dockerImages.isEmpty {
                    ProgressView("Loading images...")
                        .frame(maxWidth: .infinity)
                        .padding(40)
                } else if viewModel.dockerImages.isEmpty {
                    emptyImagesView
                } else {
                    ForEach(viewModel.dockerImages) { image in
                        ImageRow(image: image)
                    }
                }
            }
            .padding(16)
        }
    }
    
    private var emptyImagesView: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.stack")
                .font(.system(size: 48))
                .foregroundStyle(.secondary.opacity(0.3))
            Text("No Images")
                .font(AppTypography.headline)
            Text("No Docker images found on this server")
                .font(AppTypography.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(40)
    }
    
    // MARK: - Refresh
    
    private func refresh() async {
        isLoading = true
        await viewModel.refreshDockerContainers(sudoPassword: sudoPassword)
        await viewModel.refreshDockerImages()
        isLoading = false
    }
}

// MARK: - Container Row

private struct ContainerRow: View {
    let container: DockerContainer
    let onTap: () -> Void
    
    var body: some View {
        Button(action: onTap) {
            GlassCard(padding: 12) {
                HStack(spacing: 12) {
                    // Status indicator
                    Image(systemName: container.status.icon)
                        .font(.title2)
                        .foregroundStyle(statusColor)
                        .frame(width: 32)
                    
                    VStack(alignment: .leading, spacing: 4) {
                        Text(container.name)
                            .font(AppTypography.headline)
                            .lineLimit(1)
                        Text(container.image)
                            .font(AppTypography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        
                        // Stats if available
                        if let stats = container.stats, container.status == .running {
                            HStack(spacing: 12) {
                                StatBadge(icon: "cpu", value: String(format: "%.1f%%", stats.cpuPercent))
                                StatBadge(icon: "memorychip", value: ByteFormatter.bytes(stats.memoryUsed))
                            }
                            .padding(.top, 2)
                        }
                    }
                    
                    Spacer()
                    
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary.opacity(0.5))
                }
            }
        }
        .buttonStyle(.plain)
    }
    
    private var statusColor: Color {
        switch container.status {
        case .running: return .semanticGreen
        case .exited, .dead: return .semanticRed
        case .paused: return .semanticYellow
        case .restarting: return .semanticYellow
        case .created, .unknown: return .secondary
        }
    }
}

// MARK: - Stat Badge

private struct StatBadge: View {
    let icon: String
    let value: String
    
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(AppTypography.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Image Row

private struct ImageRow: View {
    let image: DockerImage
    
    var body: some View {
        GlassCard(padding: 12) {
            HStack(spacing: 12) {
                Image(systemName: "photo.stack.fill")
                    .font(.title2)
                    .foregroundStyle(Color.semanticBlue)
                    .frame(width: 32)
                
                VStack(alignment: .leading, spacing: 4) {
                    Text(image.repository == "<none>" ? image.id.prefix(12).description : image.repository)
                        .font(AppTypography.headline)
                        .lineLimit(1)
                    HStack {
                        Chip(text: image.tag, color: .semanticBlue)
                        
                        Text(ByteFormatter.bytes(image.size))
                            .font(AppTypography.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                
                Spacer()
            }
        }
    }
}

// MARK: - Container Detail Sheet

private struct ContainerDetailSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let container: DockerContainer
    
    @State private var actionResult: String?
    @State private var isPerformingAction = false
    @State private var containerLogs: String?
    @State private var isLoadingLogs = false
    
    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                
                List {
                    // Info Section
                    Section("Info") {
                        LabeledContent("Name", value: container.name)
                        LabeledContent("Image", value: container.image)
                        LabeledContent("ID", value: String(container.id.prefix(12)))
                        LabeledContent("Status", value: container.status.rawValue.capitalized)
                        LabeledContent("State", value: container.state)
                    }
                    
                    // Stats Section (if running)
                    if let stats = container.stats {
                        Section("Resources") {
                            LabeledContent("CPU", value: String(format: "%.1f%%", stats.cpuPercent))
                            LabeledContent("Memory", value: "\(ByteFormatter.bytes(stats.memoryUsed)) / \(ByteFormatter.bytes(stats.memoryLimit))")
                            LabeledContent("Network I/O", value: "↓\(ByteFormatter.bytes(stats.networkRx)) ↑\(ByteFormatter.bytes(stats.networkTx))")
                            LabeledContent("Block I/O", value: "R:\(ByteFormatter.bytes(stats.blockRead)) W:\(ByteFormatter.bytes(stats.blockWrite))")
                        }
                    }
                    
                    // Ports Section
                    if !container.ports.isEmpty {
                        Section("Ports") {
                            ForEach(container.ports, id: \.hostPort) { port in
                                LabeledContent(port.containerPort, value: "→ :\(port.hostPort) (\(port.protocol_))")
                            }
                        }
                    }
                    
                    // Actions Section
                    Section("Actions") {
                        actionButtonsGrid
                        
                        if let result = actionResult {
                            Text(result)
                                .font(AppTypography.caption)
                                .foregroundStyle(result.hasPrefix("✓") ? .green : .red)
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    
                    // Logs Section
                    Section("Logs") {
                        if isLoadingLogs {
                            HStack {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Loading logs...")
                                    .font(AppTypography.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } else if let logs = containerLogs {
                            ScrollView(.horizontal, showsIndicators: false) {
                                Text(logs)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                            .frame(maxHeight: 200)
                        } else {
                            Button {
                                loadLogs()
                            } label: {
                                Label("Load Logs", systemImage: "doc.text")
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle(container.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }
    
    private var actionButtonsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            if container.status == .running {
                actionButton(for: .stop)
                actionButton(for: .restart)
                actionButton(for: .pause)
            } else if container.status == .paused {
                actionButton(for: .unpause)
            } else {
                actionButton(for: .start)
            }
            actionButton(for: .remove)
        }
        .padding(.vertical, 8)
    }
    
    @ViewBuilder
    private func actionButton(for action: DockerContainerAction) -> some View {
        Button {
            HapticManager.selection()
            performAction(action)
        } label: {
            GlassCard(padding: 12) {
                VStack(spacing: 8) {
                    if isPerformingAction {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: action.icon)
                            .font(.title2)
                    }
                    Text(action.displayName)
                        .font(AppTypography.caption.weight(.medium))
                }
                .frame(maxWidth: .infinity)
            }
            .foregroundStyle(action.isDestructive ? .red : .primary)
        }
        .buttonStyle(.plain)
        .disabled(isPerformingAction || viewModel.connectionState != .connected)
    }
    
    private func performAction(_ action: DockerContainerAction) {
        isPerformingAction = true
        actionResult = nil
        
        Task {
            let result = await viewModel.manageDockerContainer(container.id, action: action)
            
            await MainActor.run {
                switch result {
                case .success(let message):
                    actionResult = "✓ \(message)"
                    if action == .remove {
                        dismiss()
                    }
                case .failure(let error):
                    actionResult = "✗ \(error)"
                }
                isPerformingAction = false
            }
        }
    }
    
    private func loadLogs() {
        isLoadingLogs = true
        
        Task {
            do {
                let logs = try await SSHClient.shared.execute(
                    on: viewModel.hostConfig,
                    rawCommand: "docker logs --tail 100 \(container.id) 2>&1",
                    timeout: 15
                )
                await MainActor.run {
                    containerLogs = logs
                    isLoadingLogs = false
                }
            } catch {
                await MainActor.run {
                    containerLogs = "Failed to load logs: \(error.localizedDescription)"
                    isLoadingLogs = false
                }
            }
        }
    }
}
