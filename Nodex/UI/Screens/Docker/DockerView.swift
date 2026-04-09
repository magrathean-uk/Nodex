//
//  DockerView.swift
//  Nodex

import SwiftUI

struct DockerView: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selectedContainer: DockerContainer? = nil
    @State private var searchText = ""
    @State private var filter: DockerContainerFilter = .all

    private var runtimeName: String {
        viewModel.hostConfig.capabilities?.isPodman == true ? "Podman" : "Docker"
    }

    private var filteredContainers: [DockerContainer] {
        viewModel.dockerContainers.filter { container in
            guard matchesFilter(container) else { return false }
            guard !searchText.isEmpty else { return true }
            let terms = [
                container.name,
                container.image,
                container.composeProject ?? "",
                container.composeService ?? "",
                container.statusString,
                container.status.displayName,
            ]
            .joined(separator: " ")
            return terms.localizedCaseInsensitiveContains(searchText)
        }
    }

    private var runningCount: Int {
        viewModel.dockerContainers.filter(\.isRunning).count
    }

    private var stoppedCount: Int {
        viewModel.dockerContainers.count - runningCount
    }

    var body: some View {
        ZStack {
            AppBackground()
            if !viewModel.hasDockerAccess {
                noDockerView
            } else {
                contentView
            }
        }
        .navigationTitle(runtimeName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            viewModel.dockerTabActive = true
            viewModel.startDockerPolling()
        }
        .onDisappear {
            viewModel.dockerTabActive = false
            viewModel.stopDockerPolling()
        }
        .hapticRefreshable {
            await viewModel.refreshDockerNow()
        }
        .sheet(item: $selectedContainer) { container in
            DockerContainerDetailView(container: container)
        }
    }

    private func matchesFilter(_ container: DockerContainer) -> Bool {
        switch filter {
        case .all:
            return true
        case .running:
            return container.isRunning
        case .stopped:
            return !container.isRunning
        }
    }

    private var noDockerView: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            ScreenHeroHeader(
                title: runtimeName,
                subtitle: "Containers, stack health, and quick runtime status."
            ) {
                DSChip(text: "Unavailable", style: .statusNeutral, icon: "shippingbox")
            }
            EmptyStateCard(
                icon: "shippingbox",
                title: "Container runtime not detected",
                subtitle: "Docker or Podman is not running on this server."
            )
        }
        .contentColumn(maxWidth: sizeClass == .regular ? DS.contentMaxWidth : .infinity)
        .padding(.horizontal, DS.screenPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, AppLayout.topPadding)
    }

    private var contentView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DS.sectionSpacing) {
                dockerHero
                if let error = viewModel.dockerError {
                    errorBanner(error)
                }
                if !viewModel.dockerContainers.isEmpty {
                    summarySection
                    filterSection
                }
                if filteredContainers.isEmpty && !viewModel.isRefreshingDocker {
                    emptyState
                } else {
                    containerSections
                }
            }
            .contentColumn(maxWidth: sizeClass == .regular ? DS.contentMaxWidth : .infinity)
            .padding(.horizontal, DS.screenPadding)
            .padding(.top, DS.screenPadding)
            .padding(.bottom, DS.screenPadding + 44)
        }
    }

    private var dockerHero: some View {
        ScreenHeroHeader(
            title: runtimeName,
            subtitle: "Inspect running containers, grouped stacks, and live stats."
        ) {
            DSChip(
                text: runningCount > 0 ? "\(runningCount) live" : "Idle",
                style: runningCount > 0 ? .statusSuccess : .statusNeutral,
                icon: runningCount > 0 ? "checkmark.circle.fill" : "shippingbox"
            )
        }
    }

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Summary")
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Chip(text: runtimeName, color: DS.textSecondary, icon: "shippingbox")
                        Chip(text: "\(viewModel.dockerContainers.count) total", color: DS.textSecondary)
                    }
                    HStack(spacing: 8) {
                        Chip(text: "\(runningCount) running", color: DS.success)
                        Chip(text: "\(stoppedCount) stopped", color: stoppedCount == 0 ? DS.textSecondary : DS.warning)
                    }
                }
                .padding(DS.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var filterSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "View")
            VStack(spacing: DS.cardSpacing) {
                SearchField(placeholder: "Search containers", text: $searchText)
                DSSegmentedControl(
                    selection: $filter,
                    options: DockerContainerFilter.allCases,
                    label: { $0.title }
                )
            }
        }
    }

    private var containerSections: some View {
        let grouped = Dictionary(grouping: filteredContainers) { $0.composeProject }
        let projects = grouped.keys.compactMap { $0 }.sorted()
        let ungrouped = grouped[nil] ?? []

        return Group {
            ForEach(Array(projects.enumerated()), id: \.element) { index, project in
                let containers = grouped[project] ?? []
                composeStackSection(project: project, containers: containers)
                    .staggeredReveal(index: index, trigger: filteredContainers.count)
            }
            if !ungrouped.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if !projects.isEmpty {
                        DSSectionHeader(title: "Standalone")
                    }
                    Card {
                        VStack(spacing: 0) {
                            ForEach(Array(ungrouped.enumerated()), id: \.element.id) { index, container in
                                containerRow(container)
                                if index < ungrouped.count - 1 { CardDivider() }
                            }
                        }
                    }
                }
                .staggeredReveal(index: projects.count, trigger: filteredContainers.count)
            }
        }
    }

    private func composeStackSection(project: String, containers: [DockerContainer]) -> some View {
        let runningCount = containers.filter(\.isRunning).count
        let allRunning = runningCount == containers.count
        let stateColor: Color = allRunning ? DS.success : (runningCount > 0 ? DS.warning : DS.textSecondary)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                DSSectionHeader(title: project)
                Spacer()
                Chip(
                    text: "\(runningCount)/\(containers.count)",
                    color: stateColor
                )
            }
            Card {
                VStack(spacing: 0) {
                    ForEach(Array(containers.enumerated()), id: \.element.id) { index, container in
                        containerRow(container)
                        if index < containers.count - 1 { CardDivider() }
                    }
                }
            }
        }
    }

    private func containerRow(_ container: DockerContainer) -> some View {
        Button {
            selectedContainer = container
        } label: {
            HStack(spacing: 12) {
                StatusPulseDot(isRunning: container.isRunning, status: container.status)

                VStack(alignment: .leading, spacing: 3) {
                    Text(container.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DS.textPrimary)
                    Text(container.image)
                        .font(.caption)
                        .foregroundStyle(DS.textSecondary)
                        .lineLimit(1)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 3) {
                    if let stats = viewModel.dockerStats[container.id] ?? viewModel.dockerStats[container.shortID] {
                        Text(String(format: "%.1f%%", stats.cpuPercent))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(DS.textSecondary)
                    }
                    Text(container.status.displayName)
                        .font(.caption)
                        .foregroundStyle(statusColor(container.status))
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: DS.trailingIconSize, weight: .semibold))
                    .foregroundStyle(DS.textTertiary)
            }
            .padding(.horizontal, DS.cardPadding)
            .padding(.vertical, DS.rowVerticalPadding + 2)
            .frame(minHeight: DS.rowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        Card {
            CardRow(
                title: searchText.isEmpty ? "No containers" : "No matching containers",
                subtitle: searchText.isEmpty
                    ? "No \(runtimeName) containers found on this server."
                    : "Try a different search or filter.",
                leadingIcon: "shippingbox",
                leadingIconColor: DS.textSecondary
            )
        }
    }

    private func errorBanner(_ message: String) -> some View {
        Card {
            CardRow(
                title: "\(runtimeName) error",
                subtitle: message,
                leadingIcon: "exclamationmark.triangle",
                leadingIconColor: DS.destructive
            )
        }
    }

    private func statusColor(_ status: DockerContainerStatus) -> Color {
        switch status {
        case .running: return DS.success
        case .exited, .dead: return DS.textSecondary
        case .paused: return DS.warning
        case .restarting: return DS.textSecondary
        default: return DS.textTertiary
        }
    }
}

private enum DockerContainerFilter: CaseIterable, Hashable {
    case all
    case running
    case stopped

    var title: String {
        switch self {
        case .all: return "All"
        case .running: return "Running"
        case .stopped: return "Stopped"
        }
    }
}

// MARK: - Status Pulse Dot

struct StatusPulseDot: View {
    let isRunning: Bool
    let status: DockerContainerStatus
    @State private var pulse = false

    var dotColor: Color {
        switch status {
        case .running: return DS.success
        case .paused: return DS.warning
        case .restarting: return DS.textSecondary
        default: return DS.textTertiary
        }
    }

    var body: some View {
        ZStack {
            if isRunning {
                Circle()
                    .fill(dotColor.opacity(pulse ? 0 : 0.3))
                    .frame(width: 14, height: 14)
                    .scaleEffect(pulse ? 1.8 : 1.0)
            }
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
        }
        .frame(width: 16, height: 16)
        .onAppear {
            guard isRunning else { return }
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .onChange(of: isRunning) { _, running in
            pulse = false
            if running {
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
        }
    }
}

// MARK: - Container Detail View

struct DockerContainerDetailView: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    let container: DockerContainer
    @State private var showingLogs = false
    @State private var actionInProgress: String? = nil
    @State private var pendingDestructiveAction: DestructiveDockerAction?
    @Environment(\.dismiss) private var dismiss

    var stats: DockerContainerStats? {
        viewModel.dockerStats[container.id] ?? viewModel.dockerStats[container.shortID]
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                        statusCard
                        if let s = stats { statsCard(s) }
                        if !container.ports.isEmpty { portsCard }
                        actionsCard
                    }
                    .contentColumn(maxWidth: sizeClass == .regular ? DS.contentMaxWidth : .infinity)
                    .padding(.horizontal, DS.screenPadding)
                    .padding(.vertical, DS.screenPadding)
                }
            }
            .navigationTitle(container.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showingLogs) {
                DockerLogsView(container: container)
            }
            .alert(item: $pendingDestructiveAction) { request in
                Alert(
                    title: Text(request.title),
                    message: Text(request.message),
                    primaryButton: .destructive(Text(request.confirmLabel)) {
                        Task { await runAction(request.command) }
                    },
                    secondaryButton: .cancel()
                )
            }
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Status")
            Card {
                VStack(spacing: 0) {
                    CardRow(
                        title: "State",
                        value: container.status.displayName,
                        leadingIcon: "circle.fill",
                        leadingIconColor: container.isRunning ? DS.success : DS.textSecondary
                    )
                    CardDivider()
                    CardRow(title: "Image", subtitle: container.image)
                    CardDivider()
                    CardRow(title: "Uptime", subtitle: container.statusString)
                    CardDivider()
                    CardRow(title: "ID", value: container.shortID)
                    if let project = container.composeProject {
                        CardDivider()
                        CardRow(title: "Compose", subtitle: project)
                    }
                }
            }
        }
    }

    private func statsCard(_ s: DockerContainerStats) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Resources")
            Card {
                VStack(spacing: 0) {
                    CardRow(
                        title: "CPU",
                        value: String(format: "%.2f%%", s.cpuPercent),
                        isMonospaced: true
                    )
                    CardDivider()
                    CardRow(
                        title: "Memory",
                        value: String(format: "%.1f%%", s.memPercent0to100),
                        isMonospaced: true
                    )
                    CardDivider()
                    CardRow(
                        title: "Net I/O",
                        value: "\(formatBytes(s.netRxBytes)) / \(formatBytes(s.netTxBytes))",
                        isMonospaced: true
                    )
                    CardDivider()
                    CardRow(title: "PIDs", value: "\(s.pids)", isMonospaced: true)
                }
            }
        }
    }

    private var portsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Ports")
            Card {
                VStack(spacing: 0) {
                    ForEach(Array(container.ports.enumerated()), id: \.offset) { index, port in
                        CardRow(title: port, leadingIcon: "network", leadingIconColor: DS.textSecondary)
                        if index < container.ports.count - 1 { CardDivider() }
                    }
                }
            }
        }
    }

    private var actionsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Actions")
            Card {
                VStack(spacing: 0) {
                    if container.isRunning {
                        actionRow(title: "Stop", icon: "stop.fill", color: DS.warning, action: "stop")
                        CardDivider()
                        actionRow(title: "Restart", icon: "arrow.clockwise", color: DS.textSecondary, action: "restart")
                    } else {
                        actionRow(title: "Start", icon: "play.fill", color: DS.success, action: "start")
                        CardDivider()
                        actionRow(
                            title: "Remove",
                            icon: "trash.fill",
                            color: DS.destructive,
                            action: "rm -f",
                            destructiveAction: DestructiveDockerAction(
                                title: "Remove container?",
                                message: "This will permanently delete \(container.name).",
                                confirmLabel: "Remove",
                                command: "rm -f"
                            )
                        )
                    }
                    CardDivider()
                    CardRow(
                        title: "View Logs",
                        leadingIcon: "doc.text",
                        leadingIconColor: DS.textSecondary,
                        action: {
                            showingLogs = true
                        }
                    )
                }
            }
        }
    }

    private func actionRow(
        title: String,
        icon: String,
        color: Color,
        action: String,
        destructiveAction: DestructiveDockerAction? = nil
    ) -> some View {
        CardRow(
            title: actionInProgress == action ? progressTitle(for: action, fallback: title) : title,
            leadingIcon: icon,
            leadingIconColor: color,
            action: actionInProgress == nil ? {
                if let destructiveAction {
                    pendingDestructiveAction = destructiveAction
                } else {
                    Task { await runAction(action) }
                }
            } : nil,
            accessory: {
                if actionInProgress == action {
                    ProgressView().controlSize(.small)
                }
            }
        )
    }

    private func progressTitle(for action: String, fallback: String) -> String {
        switch action {
        case "start":
            return "Starting…"
        case "stop":
            return "Stopping…"
        case "restart":
            return "Restarting…"
        case "rm -f":
            return "Removing…"
        default:
            return "\(fallback)…"
        }
    }

    private func runAction(_ action: String) async {
        actionInProgress = action
        await viewModel.performDockerAction(action, containerID: container.id)
        actionInProgress = nil
        dismiss()
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let kb = Double(bytes) / 1024
        let mb = kb / 1024
        let gb = mb / 1024
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        if mb >= 1 { return String(format: "%.1f MB", mb) }
        if kb >= 1 { return String(format: "%.0f KB", kb) }
        return "\(bytes) B"
    }
}

private struct DestructiveDockerAction: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let confirmLabel: String
    let command: String
}

// MARK: - Logs View

struct DockerLogsView: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    let container: DockerContainer
    @State private var logs: String = ""
    @State private var isLoading = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                if isLoading {
                    ProgressView("Fetching logs...")
                } else {
                    ScrollView {
                        Text(logs.isEmpty ? "No logs available." : logs)
                            .font(DS.codeFont)
                            .foregroundStyle(DS.textSecondary)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentColumn(maxWidth: sizeClass == .regular ? DS.contentMaxWidth : .infinity)
                    }
                }
            }
            .navigationTitle("\(container.name) Logs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await loadLogs() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .task {
                await loadLogs()
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func loadLogs() async {
        isLoading = true
        logs = await viewModel.fetchDockerLogs(containerID: container.id, lines: 250)
        isLoading = false
    }
}
