//
//  DockerView.swift
//  Nodex

import SwiftUI
import NodexCore

struct DockerView: View {
    @Environment(AppViewModel.self) private var viewModel
    @State private var selectedContainer: DockerContainer? = nil
    @State private var searchText = ""
    @State private var filter: DockerContainerFilter = .all
    @State private var dismissedActionFailures: Set<UUID> = []

    /// The newest failed container action on this server, until it is dismissed or a later action on the same
    /// container replaces it. Read from the view model's record, so closing the detail early does not lose it.
    private var listedActionFailure: ActionTranscriptEntry? {
        var seenTargets: Set<String> = []
        for entry in viewModel.actionTranscripts.reversed()
        where entry.serverID == viewModel.hostConfig.id && entry.feature.hasPrefix("docker.") {
            guard seenTargets.insert(entry.target).inserted else { continue }
            if entry.outcome == .failure, !dismissedActionFailures.contains(entry.id) { return entry }
        }
        return nil
    }

    private var runtimeName: String {
        ContainerScreenStatePolicy.runtimeName(
            isPodman: viewModel.isDemoMode ? false : viewModel.hostConfig.capabilities?.isPodman)
    }

    private var screenState: ContainerScreenState {
        let caps = viewModel.hostConfig.capabilities
        return ContainerScreenStatePolicy.state(
            capabilitiesKnown: viewModel.dockerCapabilitiesKnown,
            hasRuntime: viewModel.hasDockerRuntime,
            runtimeNeedsSudo: !viewModel.isDemoMode && caps?.dockerNeedsSudo == true,
            // Only a failed first load on a sudo-only runtime with no saved sudo access is called a permission gap.
            sudoAvailable: viewModel.hasSudoAccess || viewModel.dockerContainersLoaded || viewModel.dockerError == nil,
            hasLoadedContainers: viewModel.dockerContainersLoaded,
            totalCount: viewModel.dockerContainers.count,
            visibleCount: filteredContainers.count,
            refreshError: viewModel.dockerError)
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
            return terms.localizedStandardContains(searchText)
        }
    }

    private var runningCount: Int {
        viewModel.dockerContainers.filter(\.isRunning).count
    }

    private var stoppedCount: Int {
        viewModel.dockerContainers.count - runningCount
    }

    /// Groups are judged on every container; the search and filter only choose which rows show.
    private var containerGroups: [ContainerGroupSummary] {
        ContainerGroupingPolicy.summarize(
            viewModel.dockerContainers.map {
                ContainerGroupMember(
                    id: $0.id,
                    name: $0.name,
                    image: $0.image,
                    composeProject: $0.composeProject,
                    composeService: $0.composeService,
                    podName: $0.podName,
                    isRunning: $0.isRunning,
                    health: $0.health
                )
            },
            visibleIDs: Set(filteredContainers.map(\.id))
        )
    }

    var body: some View {
        Group {
            switch screenState {
            case .checking:
                checkingView
            case .runtimeAbsent:
                runtimeAbsentView
            case .permissionUnavailable:
                permissionView
            default:
                contentView
            }
        }
        .monitoringTitle(runtimeName)
        .onAppear {
            updateDockerPollingAccess()
        }
        .onDisappear {
            viewModel.dockerTabActive = false
            viewModel.stopDockerPolling()
        }
        .onChange(of: viewModel.isDemoMode) { _, _ in
            updateDockerPollingAccess()
        }
        // Detection finishing (or sudo access changing) starts or stops polling in place.
        .onChange(of: viewModel.hasDockerAccess) { _, _ in
            updateDockerPollingAccess()
        }
        .onChange(of: viewModel.dockerContainers) { _, _ in
            consumePendingContainerRoute()
        }
        .onChange(of: viewModel.pendingContainerRoute) { _, _ in
            consumePendingContainerRoute()
        }
        .hapticRefreshable {
            await viewModel.refreshNow(scope: .docker)
        }
        .sheet(item: $selectedContainer) { container in
            DockerContainerDetailView(container: container, serverID: viewModel.hostConfig.id)
        }
    }

    private func updateDockerPollingAccess() {
        let canReadDocker = viewModel.hasDockerAccess
        viewModel.dockerTabActive = canReadDocker
        if canReadDocker {
            viewModel.startDockerPolling()
            consumePendingContainerRoute()
        } else {
            viewModel.stopDockerPolling()
        }
    }

    private func consumePendingContainerRoute() {
        guard let pending = viewModel.pendingContainerRoute else { return }
        guard IntentRouteArming.isCurrent(routeServerID: pending.serverID, selected: viewModel.selectedServerID) else { return }
        guard let container = viewModel.dockerContainers.first(where: {
            $0.id == pending.containerID || $0.shortID == pending.containerID || $0.name == pending.containerID
        }) else { return }
        selectedContainer = container
        if pending.actionIdentifier == nil {
            viewModel.pendingContainerRoute = nil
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

    // The states without a container list are lists too, so pull to refresh works in them.

    private var checkingView: some View {
        ScreenScaffold {
            EmptyStateCard(
                icon: "shippingbox",
                title: "Checking for a container runtime",
                subtitle: viewModel.capabilityDetectionError
                    ?? "Looking for Docker or Podman on this server.")
        }
    }

    private var runtimeAbsentView: some View {
        ScreenScaffold {
            EmptyStateCard(
                icon: "shippingbox",
                title: "\(runtimeName) not found",
                subtitle: viewModel.capabilityDetectionError.map { "The latest check failed: \($0)" }
                    ?? "Neither Docker nor Podman was found on this server.")
            Button {
                Task { await viewModel.refreshNow(scope: .docker) }
            } label: {
                LabeledContent {
                    if viewModel.capabilitiesCheckInFlight {
                        ProgressView()
                    }
                } label: {
                    Label("Check Again", systemImage: "arrow.clockwise")
                }
            }
            .disabled(viewModel.capabilitiesCheckInFlight || viewModel.connectionState != .connected)
        }
    }

    private var permissionView: some View {
        ScreenScaffold {
            EmptyStateCard(
                icon: "lock",
                title: "Permission needed",
                subtitle: "\(runtimeName) on this server needs sudo to list containers. Enable sudo access for this server to see them.")
            Button {
                viewModel.openSelectedServerSettings()
            } label: {
                Label("Server settings", systemImage: "gearshape")
            }
        }
    }

    private var contentView: some View {
        List {
            if !viewModel.dockerContainers.isEmpty {
                filterSection
            }
            if let failure = listedActionFailure {
                actionFailureBanner(failure)
            }
            if let error = viewModel.dockerError {
                errorBanner(error)
            }
            switch screenState {
            case .firstLoad:
                firstLoadRow
            case .firstLoadFailed, .noContainersAfterError:
                EmptyView()
            case .noContainers:
                emptyState(title: "No containers", subtitle: "No \(runtimeName) containers found on this server.")
            case .noMatches:
                emptyState(title: "No matching containers", subtitle: "Try a different search or filter.")
            default:
                containerSections
            }
        }
        .listStyle(.insetGrouped)
        .animation(DS.springSnappy, value: filter)
        .animation(DS.springSnappy, value: viewModel.dockerError)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search containers")
    }

    private var filterSection: some View {
        DSSegmentedControl(
            selection: $filter,
            options: DockerContainerFilter.allCases,
            label: { $0.title }
        )
        .plainListRow()
    }

    private var containerSections: some View {
        let containersByID = Dictionary(viewModel.dockerContainers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        return ForEach(containerGroups) { group in
            let containers = group.visibleMemberIDs.compactMap { containersByID[$0] }
            containerGroupSection(group, containers: containers)
        }
    }

    private func containerGroupSection(_ group: ContainerGroupSummary, containers: [DockerContainer]) -> some View {
        let stateColor = groupHealthColor(group.health)

        return Section {
            LabeledContent {
                Text("\(group.runningCount)/\(group.totalCount) running")
                    .monospacedDigit()
                    .foregroundStyle(stateColor)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: group.runningCount)
            } label: {
                HStack(spacing: AppSpacing.m) {
                    DSChip(
                        text: groupHealthText(group.health),
                        style: groupHealthStyle(group.health),
                        icon: groupHealthIcon(group.health)
                    )
                    if group.attentionCount > 0 {
                        DSChip(
                            text: "\(group.attentionCount) need look",
                            style: .statusWarning,
                            icon: "exclamationmark.triangle"
                        )
                    }
                }
            }
            ForEach(containers) { container in
                containerRow(container)
            }
        } header: {
            Label(group.title, systemImage: groupBadgeIcon(group.kind))
        } footer: {
            Text(groupFooter(group))
        }
    }

    /// The group's description once, plus how many of its containers the search or filter shows.
    private func groupFooter(_ group: ContainerGroupSummary) -> String {
        var parts = [group.subtitle]
        if group.isFiltered {
            parts.append("Showing \(group.visibleCount) of \(group.totalCount) containers")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func containerRow(_ container: DockerContainer) -> some View {
        Button {
            selectedContainer = container
        } label: {
            LabeledContent {
                VStack(alignment: .trailing, spacing: AppSpacing.xxs) {
                    if let stats = viewModel.dockerStats[container.id] ?? viewModel.dockerStats[container.shortID] {
                        Text(String(format: "%.1f%%", stats.cpuPercent))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .animation(DS.valueChange, value: stats.cpuPercent)
                    }
                    Text(container.isUnhealthy ? "Unhealthy" : container.status.displayName)
                        .font(.footnote)
                        .foregroundStyle(container.isUnhealthy ? DS.warning : statusColor(container.status))
                        .animation(DS.microFade, value: container.status)
                        .animation(DS.microFade, value: container.isUnhealthy)
                }
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                        Text(container.name)
                            .foregroundStyle(DS.textPrimary)
                        Text(containerSubtitle(for: container))
                            .font(.subheadline)
                            .foregroundStyle(DS.textSecondary)
                            .lineLimit(1)
                    }
                } icon: {
                    StatusPulseDot(
                        isRunning: container.isRunning, status: container.status, isUnhealthy: container.isUnhealthy)
                }
            }
        }
    }

    private func containerSubtitle(for container: DockerContainer) -> String {
        if let service = normalizedContainerLabel(container.composeService) {
            return "\(service) • \(container.image)"
        }
        if let pod = normalizedContainerLabel(container.podName) {
            return "Pod \(pod) • \(container.image)"
        }
        return container.image
    }

    private func normalizedContainerLabel(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    private func groupBadgeText(_ kind: ContainerGroupKind) -> String {
        switch kind {
        case .compose:
            return "Compose"
        case .pod:
            return "Pod"
        case .standalone:
            return "Standalone"
        }
    }

    private func groupBadgeIcon(_ kind: ContainerGroupKind) -> String {
        switch kind {
        case .compose:
            return "square.stack.3d.down.right"
        case .pod:
            return "shippingbox.circle"
        case .standalone:
            return "shippingbox"
        }
    }

    private func groupHealthText(_ health: ContainerGroupHealth) -> String {
        switch health {
        case .healthy:
            return "Healthy"
        case .running:
            return "Running"
        case .partial:
            return "Attention"
        case .stopped:
            return "Stopped"
        }
    }

    private func groupHealthIcon(_ health: ContainerGroupHealth) -> String {
        switch health {
        case .healthy:
            return "checkmark.circle"
        case .running:
            return "play.circle"
        case .partial:
            return "exclamationmark.triangle"
        case .stopped:
            return "pause.circle"
        }
    }

    private func groupHealthStyle(_ health: ContainerGroupHealth) -> DSChipStyle {
        switch health {
        case .healthy, .running:
            return .statusSuccess
        case .partial:
            return .statusWarning
        case .stopped:
            return .statusNeutral
        }
    }

    private func groupHealthColor(_ health: ContainerGroupHealth) -> Color {
        switch health {
        case .healthy, .running:
            return DS.success
        case .partial:
            return DS.warning
        case .stopped:
            return DS.textSecondary
        }
    }

    private var firstLoadRow: some View {
        LabeledContent("Loading containers…") {
            ProgressView()
        }
    }

    private func emptyState(title: String, subtitle: String) -> some View {
        Card {
            CardRow(
                title: title,
                subtitle: subtitle,
                leadingIcon: "shippingbox",
                leadingIconColor: DS.textSecondary
            )
        }
    }

    private func actionFailureBanner(_ failure: ActionTranscriptEntry) -> some View {
        let name = viewModel.dockerContainers.first { $0.id == failure.target }?.name
            ?? String(failure.target.prefix(12))
        return Card {
            CardRow(
                title: "Container action failed",
                subtitle: "\(name): \(failure.summary)",
                leadingIcon: "exclamationmark.triangle",
                leadingIconColor: DS.destructive,
                accessory: {
                    Button("Dismiss") { dismissedActionFailures.insert(failure.id) }
                        .buttonStyle(.borderless)
                }
            )
        }
    }

    private func errorBanner(_ message: String) -> some View {
        Card {
            CardRow(
                title: "\(runtimeName) refresh failed",
                subtitle: errorSubtitle(message),
                leadingIcon: "exclamationmark.triangle",
                leadingIconColor: DS.destructive
            )
        }
    }

    /// A failed refresh keeps the last list and statistics, so say how old they are.
    private func errorSubtitle(_ message: String) -> String {
        guard let updated = viewModel.dockerStatsUpdatedAt, !viewModel.dockerStats.isEmpty else { return message }
        return "\(message)\nStatistics shown are from \(updated.formatted(date: .omitted, time: .standard))."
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
    let isUnhealthy: Bool

    var dotColor: Color {
        if isUnhealthy { return DS.warning }
        switch status {
        case .running: return DS.success
        case .paused: return DS.warning
        case .restarting: return DS.textSecondary
        default: return DS.textTertiary
        }
    }

    var body: some View {
        Image(systemName: "circle.fill")
            .imageScale(.small)
            .foregroundStyle(dotColor)
            .accessibilityHidden(true)
    }
}
