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
    @State private var showPrivilegeError = false
    @State private var privilegeErrorMessage = ""
    
    enum DockerTab: String, CaseIterable {
        case containers = "Containers"
        case images = "Images"
    }
    
    var body: some View {
        ScreenScaffold {
            if viewModel.connectionState != .connected {
                connectionBanner
            }
            
            if viewModel.dockerPermissionDenied {
                privilegeErrorView
            } else {
                DSSegmentedControl(selection: $selectedTab, options: DockerTab.allCases) { $0.rawValue }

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
        .navigationTitle("Docker")
        .navigationBarTitleDisplayMode(.inline)
        .hapticRefreshable {
            await refresh()
        }
        .task {
            await refresh()
        }
        .sheet(item: $selectedContainer) { container in
            ContainerDetailSheet(container: container, useSudo: viewModel.dockerUseSudo)
        }
        .sheet(isPresented: $showPrivilegePrompt) {
            privilegeSheet
        }
        .alert("Sudo Error", isPresented: $showPrivilegeError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(privilegeErrorMessage)
        }
    }
    
    // MARK: - Connection Banner
    
    @ViewBuilder
    private var connectionBanner: some View {
        let subtitle: String? = {
            if case .error(let message) = viewModel.connectionState {
                return message
            }
            return nil
        }()

        Card {
            CardRow(
                title: connectionStatusText,
                subtitle: subtitle,
                leadingIcon: viewModel.connectionState == .connecting ? "bolt.horizontal" : "wifi.slash",
                leadingIconColor: connectionColor,
                accessory: {
                    if viewModel.connectionState == .connecting {
                        ProgressView()
                            .controlSize(.small)
                    } else if viewModel.connectionState != .connected {
                        Button("Connect") {
                            Task { await viewModel.retryConnection() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(connectionColor)
                    }
                }
            )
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

    private var connectionColor: Color {
        switch viewModel.connectionState {
        case .connected: return DS.success
        case .connecting: return DS.warning
        case .disconnected: return DS.textSecondary
        case .error: return DS.destructive
        }
    }
    
    // MARK: - Permission Handling
    
    private var privilegeErrorView: some View {
        Card {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(DS.warning)
                    
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Permission Denied")
                            .font(DS.rowTitleFont.weight(.semibold))
                            .foregroundStyle(DS.textPrimary)
                        Text("Docker daemon socket is not accessible. You can fix this by adding your user to the 'docker' group or providing sudo credentials.")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                    }
                }
                
                HStack(spacing: 12) {
                    Button("Enable Privileged Mode") {
                        showPrivilegePrompt = true
                    }
                    .buttonStyle(DSPrimaryButtonStyle())
                    
                    Button("Retry") {
                        // Just refresh without sudo (maybe they fixed it server side)
                        Task { await refresh() }
                    }
                    .buttonStyle(DSSecondaryButtonStyle())
                }
            }
            .padding(DS.cardPadding)
        }
    }
    
    private var privilegeSheet: some View {
        NavigationStack {
            ScreenScaffold {
                VStack(alignment: .leading, spacing: 8) {
                    DSSectionHeader(title: "Sudo Access")
                    Card {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("To manage Docker containers, this app needs sudo privileges or the user must be in the 'docker' group.")
                                .font(DS.rowSubtitleFont)
                                .foregroundStyle(DS.textSecondary)
                            
                            NoAutofillSecureField(text: $sudoPassword, placeholder: "Sudo Password")
                                .padding(.vertical, 6)
                                .padding(.horizontal, 10)
                                .background(DS.cardFillElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .padding(DS.cardPadding)
                    }
                    
                    Button("Enable & Retry") {
                        let password = sudoPassword
                        sudoPassword = ""
                        Task {
                            let success = await viewModel.primeSudo(password: password)
                            await MainActor.run {
                                if success {
                                    viewModel.dockerUseSudo = true
                                    showPrivilegePrompt = false
                                } else {
                                    privilegeErrorMessage = "Sudo authentication failed. Try again."
                                    showPrivilegeError = true
                                }
                            }
                            if success {
                                await refresh()
                            }
                        }
                    }
                    .buttonStyle(DSPrimaryButtonStyle())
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
            EmptyStateCard(
                icon: "shippingbox.fill",
                title: "Docker Not Available",
                subtitle: "Docker is not installed or not accessible on this server."
            )
            
            if viewModel.connectionState == .connected {
                Button {
                    Task { await refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
            }
        }
    }
    
    // MARK: - Containers List
    
    private var containersList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isLoading && viewModel.dockerContainers.isEmpty {
                Card {
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Loading containers...")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                    }
                    .padding(DS.cardPadding)
                }
            } else if viewModel.dockerContainers.isEmpty {
                emptyContainersView
            } else {
                if let result = actionResult {
                    Card {
                        Text(result)
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(result.hasPrefix("✓") ? DS.success : DS.destructive)
                            .padding(DS.cardPadding)
                    }
                }
                
                if !runningContainers.isEmpty {
                    DSSectionHeader(title: "Running")
                    Card {
                        VStack(spacing: 0) {
                            ForEach(runningContainers) { container in
                                ContainerRow(container: container) {
                                    selectedContainer = container
                                }
                                if container.id != runningContainers.last?.id {
                                    CardDivider()
                                }
                            }
                        }
                    }
                }
                
                if !stoppedContainers.isEmpty {
                    DSSectionHeader(title: "Stopped")
                    Card {
                        VStack(spacing: 0) {
                            ForEach(stoppedContainers) { container in
                                ContainerRow(container: container) {
                                    selectedContainer = container
                                }
                                if container.id != stoppedContainers.last?.id {
                                    CardDivider()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    
    private var emptyContainersView: some View {
        EmptyStateCard(
            icon: "shippingbox",
            title: "No Containers",
            subtitle: "No Docker containers found on this server."
        )
    }
    
    private var runningContainers: [DockerContainer] {
        viewModel.dockerContainers.filter { $0.status == .running }
    }
    
    private var stoppedContainers: [DockerContainer] {
        viewModel.dockerContainers.filter { $0.status != .running }
    }
    
    // MARK: - Images List
    
    private var imagesList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isLoading && viewModel.dockerImages.isEmpty {
                Card {
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Loading images...")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                    }
                    .padding(DS.cardPadding)
                }
            } else if viewModel.dockerImages.isEmpty {
                emptyImagesView
            } else {
                DSSectionHeader(title: "Images")
                Card {
                    VStack(spacing: 0) {
                        ForEach(viewModel.dockerImages) { image in
                            ImageRow(image: image)
                            if image.id != viewModel.dockerImages.last?.id {
                                CardDivider()
                            }
                        }
                    }
                }
            }
        }
    }
    
    private var emptyImagesView: some View {
        EmptyStateCard(
            icon: "photo.stack",
            title: "No Images",
            subtitle: "No Docker images found on this server."
        )
    }
    
    // MARK: - Refresh
    
    private func refresh() async {
        isLoading = true
        await viewModel.refreshDockerContainers(useSudo: viewModel.dockerUseSudo)
        await viewModel.refreshDockerImages(useSudo: viewModel.dockerUseSudo)
        isLoading = false
    }
}

// MARK: - Container Row

private struct ContainerRow: View {
    let container: DockerContainer
    let onTap: () -> Void
    
    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(container.name)
                                .font(DS.rowTitleFont.weight(.semibold))
                                .foregroundStyle(DS.textPrimary)
                            DSChip(text: container.status.rawValue.capitalized, style: statusChipStyle)
                        }
                        Text(container.image)
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: DS.trailingIconSize, weight: .semibold))
                        .foregroundStyle(DS.textTertiary)
                }
                
                if let stats = container.stats, container.status == .running {
                    HStack(spacing: 12) {
                        StatBadge(icon: "cpu", value: String(format: "%.1f%%", stats.cpuPercent))
                        StatBadge(icon: "memorychip", value: ByteFormatter.bytes(stats.memoryUsed))
                    }
                }
            }
            .padding(.horizontal, DS.rowHorizontalPadding)
            .padding(.vertical, DS.rowVerticalPadding)
        }
        .buttonStyle(.plain)
    }
    
    private var statusChipStyle: DSChipStyle {
        switch container.status {
        case .running: return .statusSuccess
        case .exited, .dead: return .statusDanger
        case .paused, .restarting: return .statusWarning
        case .created, .unknown: return .statusNeutral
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
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(DS.textSecondary)
            Text(value)
                .font(DS.rowSubtitleFont.monospacedDigit())
                .foregroundStyle(DS.textSecondary)
        }
    }
}

// MARK: - Image Row

private struct ImageRow: View {
    let image: DockerImage
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "photo.stack.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(DS.accent)
                    .frame(width: 32)
                
                VStack(alignment: .leading, spacing: 4) {
                    Text(image.repository == "<none>" ? image.id.prefix(12).description : image.repository)
                        .font(DS.rowTitleFont.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        DSChip(text: image.tag, style: .tagSecondary)
                        Text(ByteFormatter.bytes(image.size))
                            .font(DS.rowSubtitleFont.monospacedDigit())
                            .foregroundStyle(DS.textSecondary)
                    }
                }
                
                Spacer()
            }
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
    }
}

// MARK: - Container Detail Sheet

private struct ContainerDetailSheet: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let container: DockerContainer
    let useSudo: Bool
    
    @State private var actionResult: String?
    @State private var isPerformingAction = false
    @State private var containerLogs: String?
    @State private var isLoadingLogs = false
    
    var body: some View {
        NavigationStack {
            ScreenScaffold {
                infoSection

                if let stats = container.stats {
                    resourcesSection(stats: stats)
                }

                if !container.ports.isEmpty {
                    portsSection
                }

                actionsSection
                logsSection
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

    private var infoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Info")
            Card {
                VStack(spacing: 0) {
                    CardRow(title: "Name", value: container.name)
                    CardDivider()
                    CardRow(title: "Image", value: container.image)
                    CardDivider()
                    CardRow(title: "ID", value: String(container.id.prefix(12)), isMonospaced: true)
                    CardDivider()
                    CardRow(title: "Status", value: container.status.rawValue.capitalized)
                    CardDivider()
                    CardRow(title: "State", value: container.state)
                }
            }
        }
    }

    private func resourcesSection(stats: ContainerStats) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Resources")
            Card {
                VStack(spacing: 0) {
                    CardRow(title: "CPU", value: String(format: "%.1f%%", stats.cpuPercent), isMonospaced: true)
                    CardDivider()
                    CardRow(
                        title: "Memory",
                        value: "\(ByteFormatter.bytes(stats.memoryUsed)) / \(ByteFormatter.bytes(stats.memoryLimit))",
                        isMonospaced: true
                    )
                    CardDivider()
                    CardRow(
                        title: "Network I/O",
                        value: "↓\(ByteFormatter.bytes(stats.networkRx)) ↑\(ByteFormatter.bytes(stats.networkTx))",
                        isMonospaced: true
                    )
                    CardDivider()
                    CardRow(
                        title: "Block I/O",
                        value: "R:\(ByteFormatter.bytes(stats.blockRead)) W:\(ByteFormatter.bytes(stats.blockWrite))",
                        isMonospaced: true
                    )
                }
            }
        }
    }

    private var portsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Ports")
            Card {
                VStack(spacing: 0) {
                    ForEach(container.ports, id: \.hostPort) { port in
                        CardRow(title: port.containerPort, value: "→ :\(port.hostPort) (\(port.protocol_))", isMonospaced: true)
                        if port.hostPort != container.ports.last?.hostPort {
                            CardDivider()
                        }
                    }
                }
            }
        }
    }

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Actions")
            Card {
                VStack(spacing: 12) {
                    actionButtonsGrid

                    if let result = actionResult {
                        Text(result)
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(result.hasPrefix("✓") ? DS.success : DS.destructive)
                    }
                }
                .padding(DS.cardPadding)
            }
        }
    }

    private var logsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Logs")
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    if isLoadingLogs {
                        HStack(spacing: 12) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Loading logs...")
                                .font(DS.rowSubtitleFont)
                                .foregroundStyle(DS.textSecondary)
                        }
                    } else if let logs = containerLogs {
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(logs)
                                .font(DS.codeFont)
                                .textSelection(.enabled)
                                .foregroundStyle(DS.textSecondary)
                        }
                        .frame(maxHeight: 200)
                    } else {
                        Button {
                            loadLogs()
                        } label: {
                            Label("Load Logs", systemImage: "doc.text")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(DS.cardPadding)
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
            viewModel.triggerHaptic(.selection)
            performAction(action)
        } label: {
            VStack(spacing: 8) {
                if isPerformingAction {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: action.icon)
                        .font(.system(size: 18, weight: .semibold))
                }
                Text(action.displayName)
                    .font(DS.rowSubtitleFont.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(action.isDestructive ? DS.destructive.opacity(0.18) : DS.cardFillElevated)
            .foregroundStyle(action.isDestructive ? DS.destructive : DS.textPrimary)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isPerformingAction || viewModel.connectionState != .connected)
    }
    
    private func performAction(_ action: DockerContainerAction) {
        isPerformingAction = true
        actionResult = nil
        
        Task {
            let result = await viewModel.manageDockerContainer(container.id, action: action, useSudo: viewModel.dockerUseSudo)
            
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
                let command = "docker logs --tail 100 \(container.id) 2>&1"
                let logs: String
                if viewModel.dockerUseSudo {
                    logs = try await SSHClient.shared.executeWithSudo(
                        on: viewModel.hostConfig,
                        rawCommand: command,
                        timeout: 15,
                        channel: .ops
                    )
                } else {
                    logs = try await SSHClient.shared.execute(
                        on: viewModel.hostConfig,
                        rawCommand: command,
                        timeout: 15,
                        channel: .ops
                    )
                }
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
