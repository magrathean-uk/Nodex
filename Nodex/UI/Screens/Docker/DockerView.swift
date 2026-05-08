//
//  DockerView.swift
//  Nodex

import SwiftUI
import NodexCore

struct DockerView: View {
    @Environment(AppViewModel.self) private var viewModel
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selectedContainer: DockerContainer? = nil
    @State private var searchText = ""
    @State private var filter: DockerContainerFilter = .all
    @State private var showPaywall = false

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

    private var dockerGate: PremiumFeatureGateResult {
        PremiumFeatureAccessPolicy.evaluate(
            .dockerOverview,
            status: subscriptionManager.status,
            isDemoMode: viewModel.isDemoMode,
            isDevUnlocked: BuildGate.isDevUnlocked
        )
    }

    private var hasDockerFeatureUnlocked: Bool {
        dockerGate.isUnlocked
    }

    var body: some View {
        ZStack {
            AppBackground()
            if !viewModel.hasDockerAccess {
                noDockerView
            } else if !hasDockerFeatureUnlocked {
                lockedDockerView
            } else {
                contentView
            }
        }
        .navigationTitle(runtimeName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            updateDockerPollingAccess()
        }
        .onDisappear {
            viewModel.dockerTabActive = false
            viewModel.stopDockerPolling()
        }
        .onChange(of: subscriptionManager.status) { _, _ in
            updateDockerPollingAccess()
        }
        .onChange(of: viewModel.isDemoMode) { _, _ in
            updateDockerPollingAccess()
        }
        .hapticRefreshable {
            if hasDockerFeatureUnlocked {
                await viewModel.refreshDockerNow()
            }
        }
        .sheet(item: $selectedContainer) { container in
            DockerContainerDetailView(container: container)
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(onSubscribed: { showPaywall = false })
                .environmentObject(subscriptionManager)
        }
    }

    private func updateDockerPollingAccess() {
        let canShowDocker = hasDockerFeatureUnlocked
        viewModel.dockerTabActive = canShowDocker
        if canShowDocker {
            viewModel.startDockerPolling()
        } else {
            viewModel.stopDockerPolling()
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

    private var lockedDockerView: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            ScreenHeroHeader(
                title: runtimeName,
                subtitle: PremiumFeature.dockerOverview.lockedMessage,
                accessory: {
                    DSChip(text: "Premium", style: .tagAccent, icon: "lock.fill")
                }
            )
            Card {
                VStack(alignment: .leading, spacing: AppSpacing.l) {
                    Text("Overview, Network, Services, and Settings remain available without a subscription.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: AppSpacing.s) {
                        PaywallFeature(icon: "shippingbox.fill", text: "Container inventory and stack views")
                        PaywallFeature(icon: "play.circle.fill", text: "Start, stop, restart, and remove actions")
                        PaywallFeature(icon: "doc.text.magnifyingglass", text: "Container logs from the Docker workspace")
                    }

                    Button("Unlock Premium") {
                        presentPaywall(dockerGate.paywallAction)
                    }
                    .buttonStyle(DSPrimaryButtonStyle())
                }
                .padding(DS.cardPadding)
            }
        }
        .contentColumn(maxWidth: sizeClass == .regular ? DS.contentMaxWidth : .infinity)
        .padding(.horizontal, DS.screenPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, AppLayout.topPadding)
    }

    private var contentView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DS.sectionSpacing) {
                if let error = viewModel.dockerError {
                    errorBanner(error)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if !viewModel.dockerContainers.isEmpty {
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
            .animation(DS.springSnappy, value: filter)
            .animation(DS.springSnappy, value: viewModel.dockerError)
        }
    }

    private func presentPaywall(_ action: PremiumFeaturePaywallAction?) {
        guard action != nil else { return }
        showPaywall = true
    }

    private var filterSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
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
                VStack(alignment: .leading, spacing: AppSpacing.s) {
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

        return VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack {
                DSSectionHeader(title: project)
                Spacer()
                Chip(
                    text: "\(runningCount)/\(containers.count)",
                    color: stateColor
                )
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: runningCount)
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
            HStack(spacing: AppSpacing.m) {
                StatusPulseDot(isRunning: container.isRunning, status: container.status)

                VStack(alignment: .leading, spacing: AppSpacing.xxs + 1) {
                    Text(container.name)
                        .font(DS.rowTitleFont)
                        .foregroundStyle(DS.textPrimary)
                    Text(container.image)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .lineLimit(1)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: AppSpacing.xxs + 1) {
                    if let stats = viewModel.dockerStats[container.id] ?? viewModel.dockerStats[container.shortID] {
                        Text(String(format: "%.1f%%", stats.cpuPercent))
                            .font(DS.metricCompactFont)
                            .foregroundStyle(DS.textSecondary)
                            .contentTransition(.numericText())
                            .animation(DS.valueChange, value: stats.cpuPercent)
                    }
                    Text(container.status.displayName)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(statusColor(container.status))
                        .animation(DS.microFade, value: container.status)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                    .fill(dotColor.opacity(pulse && !reduceMotion ? 0 : 0.3))
                    .frame(width: 14, height: 14)
                    .scaleEffect(pulse && !reduceMotion ? 1.8 : 1.0)
            }
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
        }
        .frame(width: 16, height: 16)
        .onAppear {
            guard isRunning, !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .onChange(of: isRunning) { _, running in
            pulse = false
            if running && !reduceMotion {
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
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    let container: DockerContainer
    @State private var showingLogs = false
    @State private var actionInProgress: DockerCommandAction? = nil
    @State private var pendingDestructiveAction: DestructiveDockerAction?
    @State private var showPaywall = false
    @Environment(\.dismiss) private var dismiss

    private var dockerActionGate: PremiumFeatureGateResult {
        PremiumFeatureAccessPolicy.evaluate(
            .dockerActions,
            status: subscriptionManager.status,
            isDemoMode: viewModel.isDemoMode,
            isDevUnlocked: BuildGate.isDevUnlocked
        )
    }

    var stats: DockerContainerStats? {
        viewModel.dockerStats[container.id] ?? viewModel.dockerStats[container.shortID]
    }

    private var canManageContainers: Bool {
        dockerActionGate.isUnlocked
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
            .sheet(isPresented: $showPaywall) {
                PaywallView(onSubscribed: { showPaywall = false })
                    .environmentObject(subscriptionManager)
            }
            .alert(item: $pendingDestructiveAction) { request in
                Alert(
                    title: Text(request.title),
                    message: Text(request.message),
                    primaryButton: .destructive(Text(request.confirmLabel)) {
                        Task { await runAction(request.action) }
                    },
                    secondaryButton: .cancel()
                )
            }
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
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
        VStack(alignment: .leading, spacing: AppSpacing.s) {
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
            .animation(DS.valueChange, value: s.cpuPercent)
            .animation(DS.valueChange, value: s.memPercent0to100)
        }
    }

    private var portsCard: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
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
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Actions")
            Card {
                VStack(spacing: 0) {
                    if canManageContainers {
                        if container.isRunning {
                            actionRow(title: "Stop", icon: "stop.fill", color: DS.warning, action: .stop)
                            CardDivider()
                            actionRow(title: "Restart", icon: "arrow.clockwise", color: DS.textSecondary, action: .restart)
                        } else {
                            actionRow(title: "Start", icon: "play.fill", color: DS.success, action: .start)
                            CardDivider()
                            actionRow(
                                title: "Remove",
                                icon: "trash.fill",
                                color: DS.destructive,
                                action: .removeForce,
                                destructiveAction: DestructiveDockerAction(
                                    title: "Remove container?",
                                    message: "This will permanently delete \(container.name).",
                                    confirmLabel: "Remove",
                                    action: .removeForce
                                )
                            )
                        }
                    } else {
                        CardRow(
                            title: PremiumFeature.dockerActions.title,
                            subtitle: PremiumFeature.dockerActions.lockedMessage,
                            leadingIcon: "lock.fill",
                            leadingIconColor: DS.warning,
                            action: {
                                presentPaywall(dockerActionGate.paywallAction)
                            },
                            accessory: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                    .foregroundStyle(DS.textTertiary)
                            }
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
        action: DockerCommandAction,
        destructiveAction: DestructiveDockerAction? = nil
    ) -> some View {
        CardRow(
            title: actionInProgress == action ? progressTitle(for: action, fallback: title) : title,
            leadingIcon: icon,
            leadingIconColor: color,
            action: actionInProgress == nil ? {
                guard canManageContainers else {
                    presentPaywall(dockerActionGate.paywallAction)
                    return
                }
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

    private func progressTitle(for action: DockerCommandAction, fallback: String) -> String {
        switch action {
        case .start:
            return "Starting…"
        case .stop:
            return "Stopping…"
        case .restart:
            return "Restarting…"
        case .removeForce:
            return "Removing…"
        @unknown default:
            return "\(fallback)…"
        }
    }

    private func runAction(_ action: DockerCommandAction) async {
        actionInProgress = action
        await viewModel.performDockerAction(action, containerID: container.id)
        actionInProgress = nil
        dismiss()
    }

    private func presentPaywall(_ action: PremiumFeaturePaywallAction?) {
        guard action != nil else { return }
        showPaywall = true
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
    let action: DockerCommandAction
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
