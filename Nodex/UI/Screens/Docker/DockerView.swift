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

// MARK: - Container Detail View

struct DockerContainerDetailView: View {
    @Environment(AppViewModel.self) private var viewModel
    /// The container as it was when the detail opened. Facts shown come from the live list; this is the identity.
    let initialContainer: DockerContainer
    /// The server the detail was opened for. Every confirmation and action stays bound to it (issue #37).
    let serverID: UUID
    @State private var showingLogs = false
    @State private var lastSucceededAction: DockerCommandAction?
    @State private var actionInProgress: DockerCommandAction? = nil
    @State private var pendingDestructiveAction: DestructiveDockerAction?
    /// Events and timeline come from one read per refresh and are applied together (issue #51).
    @State private var recentEvents: [DockerContainerEvent] = []
    @State private var activitySelection = ActivitySelection()
    @State private var activityModel = ActivityTimelineModel()
    @State private var shortcutActionConfirmation: DockerCommandAction?
    @State private var actionFailure: String?
    @Environment(\.dismiss) private var dismiss

    init(container: DockerContainer, serverID: UUID) {
        self.initialContainer = container
        self.serverID = serverID
    }

    private var liveContainer: DockerContainer? {
        viewModel.dockerContainers.first { $0.id == initialContainer.id }
    }

    /// The listed container on the bound server, so state and actions follow the refreshed list.
    private var container: DockerContainer { liveContainer ?? initialContainer }

    private var binding: ContainerDetailBinding {
        .resolve(
            boundServerID: serverID, selectedServerID: viewModel.hostConfig.id,
            containerListed: liveContainer != nil)
    }

    private var isPendingVerification: Bool {
        guard let action = lastSucceededAction else { return false }
        return ContainerActionVerification.isPendingVerification(after: action, listedRunning: container.isRunning)
    }

    var stats: DockerContainerStats? {
        viewModel.dockerStats[container.id] ?? viewModel.dockerStats[container.shortID]
    }

    var body: some View {
        NavigationStack {
            ScreenScaffold {
                statusCard
                if let s = stats { statsCard(s) }
                if !container.ports.isEmpty { portsCard }
                actionsCard
                eventsCard
                activityTimelineCard
            }
            .navigationTitle(container.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
            // Logs push onto this detail's stack, so Back returns to the same activity selection.
            .navigationDestination(isPresented: $showingLogs) {
                DockerLogsView(container: container)
            }
            // A server change or a removed container invalidates any pending confirmation (issue #37).
            .onChange(of: binding, initial: true) { _, state in
                guard !state.allowsAction else { return }
                pendingDestructiveAction = nil
                shortcutActionConfirmation = nil
                dismiss()
            }
            .task(id: container.id) {
                armPendingShortcutActionIfNeeded()
            }
            // Each selection change reads its own frozen interval; the newest request wins.
            .task(id: ActivityLoadKey(containerID: container.id, selection: activitySelection)) {
                await loadActivity()
            }
            // A repeated Shortcut for a detail that is already open sets a new route: arm it again.
            .onChange(of: viewModel.pendingContainerRoute) { _, _ in
                armPendingShortcutActionIfNeeded()
            }
            .alert(item: $pendingDestructiveAction) { request in
                Alert(
                    title: Text(request.confirmation.title),
                    message: Text(request.confirmation.message),
                    primaryButton: .destructive(Text(request.confirmation.confirmLabel)) {
                        Task { await runAction(request.action, serverID: request.serverID, containerID: request.containerID) }
                    },
                    secondaryButton: .cancel()
                )
            }
            .alert(
                "Container action failed",
                isPresented: Binding(
                    get: { actionFailure != nil },
                    set: { if !$0 { actionFailure = nil } }
                )
            ) {
                Button("OK", role: .cancel) { actionFailure = nil }
            } message: {
                Text(actionFailure ?? "")
            }
            .confirmationDialog(
                shortcutActionConfirmationTitle,
                isPresented: Binding(
                    get: { shortcutActionConfirmation != nil },
                    set: { if !$0 { shortcutActionConfirmation = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let action = shortcutActionConfirmation {
                    Button(shortcutActionDisplayName(action), role: action == .removeForce ? .destructive : nil) {
                        shortcutActionConfirmation = nil
                        Task { await runAction(action, serverID: serverID, containerID: container.id) }
                    }
                }
                Button("Cancel", role: .cancel) {
                    shortcutActionConfirmation = nil
                }
            } message: {
                Text(shortcutActionConfirmationMessage)
            }
        }
    }

    private var statusCard: some View {
        Card(title: "Status") {
            CardRow(
                title: "State",
                value: container.status.displayName,
                leadingIcon: "circle.fill",
                leadingIconColor: container.isUnhealthy
                    ? DS.warning : (container.isRunning ? DS.success : DS.textSecondary)
            )
            if container.isRunning, let health = container.health {
                CardRow(title: "Health check", value: healthText(health))
            }
            CardRow(title: "Image", subtitle: container.image)
            CardRow(title: "Uptime", subtitle: container.statusString)
            CardRow(title: "ID", value: container.shortID)
            if let project = container.composeProject {
                CardRow(title: "Compose", subtitle: project)
            }
            if let service = normalizedContainerLabel(container.composeService) {
                CardRow(title: "Service", subtitle: service)
            }
            if let pod = normalizedContainerLabel(container.podName) {
                CardRow(title: "Pod", subtitle: pod)
            }
        }
    }

    private func healthText(_ health: ContainerHealthCheck) -> String {
        switch health {
        case .starting:
            return "Starting"
        case .healthy:
            return "Healthy"
        case .unhealthy:
            return "Unhealthy"
        }
    }

    private func statsCard(_ s: DockerContainerStats) -> some View {
        Card(title: "Resources") {
            CardRow(
                title: "CPU",
                value: String(format: "%.2f%%", s.cpuPercent),
                isMonospaced: true
            )
            CardRow(
                title: "Memory",
                value: String(format: "%.1f%%", s.memPercent0to100),
                isMonospaced: true
            )
            CardRow(
                title: "Net I/O",
                value: "\(formatBytes(s.netRxBytes)) / \(formatBytes(s.netTxBytes))",
                isMonospaced: true
            )
            CardRow(title: "PIDs", value: "\(s.pids)", isMonospaced: true)
        }
        .animation(DS.valueChange, value: s.cpuPercent)
        .animation(DS.valueChange, value: s.memPercent0to100)
    }

    private var portsCard: some View {
        Card(title: "Ports") {
            ForEach(Array(container.ports.enumerated()), id: \.offset) { index, port in
                CardRow(title: port, leadingIcon: "network", leadingIconColor: DS.textSecondary)
            }
        }
    }

    private var eventsCard: some View {
        let shown = activityModel.presentation
        let rows = Array(zip(ActivityIdentity.disambiguate(recentEvents.map(\.id)), recentEvents))
        return Card(title: "Events", footer: activitySummary(shown.shownWindow ?? shown.requestedWindow)) {
            eventsControls(isLoading: shown.status == .loading)
            switch shown.status {
            case .loading where recentEvents.isEmpty:
                LabeledContent("Loading events…") { ProgressView() }
            case .interrupted where recentEvents.isEmpty:
                interruptedRow(shown)
            case .empty:
                CardRow(
                    title: "No events in this period",
                    subtitle: activitySummary(shown.shownWindow),
                    leadingIcon: "clock.arrow.circlepath",
                    leadingIconColor: DS.textSecondary
                )
            default:
                activityNotice(shown)
                ForEach(rows, id: \.0) { _, event in
                    CardRow(
                        title: event.action.capitalized,
                        subtitle: eventSubtitle(event),
                        leadingIcon: eventIcon(event.action),
                        leadingIconColor: eventColor(event.action)
                    )
                }
            }
        }
    }

    private func interruptedRow(_ shown: ActivityTimelineModel.Presentation) -> some View {
        CardRow(
            title: "Could not read activity",
            subtitle: "The read for \(activitySummary(shown.requestedWindow)) did not finish. This is not an empty period.",
            leadingIcon: "exclamationmark.triangle",
            leadingIconColor: DS.warning
        )
    }

    @ViewBuilder
    private func activityNotice(_ shown: ActivityTimelineModel.Presentation) -> some View {
        if shown.isCachedAfterFailure {
            CardRow(
                title: "Showing an earlier read",
                subtitle: "The latest read for \(activitySummary(shown.requestedWindow)) failed. Entries are from \(activitySummary(shown.shownWindow)).",
                leadingIcon: "externaldrive.badge.exclamationmark",
                leadingIconColor: DS.warning
            )
        } else if shown.isShowingEarlierSelection {
            CardRow(
                title: "Updating",
                subtitle: "Entries are from \(activitySummary(shown.shownWindow)) until the new selection loads.",
                leadingIcon: "arrow.triangle.2.circlepath",
                leadingIconColor: DS.textSecondary
            )
        }
    }

    @ViewBuilder
    private func eventsControls(isLoading: Bool) -> some View {
        HStack(spacing: AppSpacing.s) {
            Button("Older") {
                activitySelection = activitySelection.older(now: Date())
            }

            Button("Latest") {
                activitySelection.end = nil
            }
            .disabled(activitySelection.isLatest)

            Button("Newer") {
                activitySelection = activitySelection.newer(now: Date())
            }
            .disabled(activitySelection.isLatest)

            Spacer()

            if isLoading {
                ProgressView()
            } else {
                Button {
                    activitySelection = activitySelection.reloaded()
                } label: {
                    Label("Refresh container activity", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)

        Stepper(
            "Window \(activitySelection.minutes) minutes",
            value: $activitySelection.minutes,
            in: ActivitySelection.minuteRange,
            step: ActivitySelection.minuteStep
        )
            .contentTransition(.numericText())
            .animation(DS.valueChange, value: activitySelection.minutes)
    }

    private var activityTimelineCard: some View {
        let shown = activityModel.presentation
        return Card(title: "Activity Timeline", footer: activitySummary(shown.shownWindow ?? shown.requestedWindow)) {
            switch shown.status {
            case .loading where shown.entries.isEmpty:
                LabeledContent("Loading activity…") { ProgressView() }
            case .interrupted where shown.entries.isEmpty:
                interruptedRow(shown)
            case .empty:
                CardRow(
                    title: "No activity in this period",
                    subtitle: activitySummary(shown.shownWindow),
                    leadingIcon: "clock.arrow.circlepath",
                    leadingIconColor: DS.textSecondary
                )
            default:
                activityNotice(shown)
                ForEach(shown.entries) { entry in
                    CardRow(
                        title: entry.title,
                        subtitle: entry.detail,
                        leadingIcon: timelineIcon(entry.kind),
                        leadingIconColor: timelineColor(entry.kind, title: entry.title)
                    )
                }
            }
        }
    }

    private var actionsCard: some View {
        Card(title: "Actions") {
            if isPendingVerification {
                CardRow(
                    title: "Waiting for the server to confirm the change",
                    subtitle: "The list still shows the previous state. It refreshes shortly.",
                    leadingIcon: "hourglass",
                    leadingIconColor: DS.warning
                )
            }
            if container.isRunning {
                actionRow(title: "Stop", icon: "stop.fill", color: DS.warning, action: .stop)
                actionRow(title: "Restart", icon: "arrow.clockwise", color: DS.accentPrimary, action: .restart)
            } else {
                actionRow(title: "Start", icon: "play.fill", color: DS.success, action: .start)
                actionRow(title: "Remove", icon: "trash.fill", color: DS.destructive, action: .removeForce)
            }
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

    private func actionRow(
        title: String,
        icon: String,
        color: Color,
        action: DockerCommandAction
    ) -> some View {
        CardRow(
            title: actionInProgress == action ? progressTitle(for: action, fallback: title) : title,
            leadingIcon: icon,
            leadingIconColor: color,
            role: action == .removeForce ? .destructive : nil,
            action: actionInProgress == nil ? { requestAction(action) } : nil,
            accessory: {
                if actionInProgress == action {
                    ProgressView().controlSize(.small)
                }
            }
        )
    }

    /// Stop, restart and remove require confirmation; start runs at once.
    private func requestAction(_ action: DockerCommandAction) {
        switch containerRoute(for: action) {
        case .confirm(let confirmation):
            pendingDestructiveAction = DestructiveDockerAction(
                confirmation: confirmation, action: action, serverID: serverID, containerID: container.id)
        case .run:
            Task { await runAction(action, serverID: serverID, containerID: container.id) }
        }
    }

    private func containerRoute(for action: DockerCommandAction) -> ActionConfirmationPolicy.Route {
        ActionConfirmationPolicy.containerRoute(
            action: action, container: container.name,
            server: viewModel.servers.first(where: { $0.id == serverID })?.displayName ?? viewModel.hostConfig.displayName)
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

    private func runAction(_ action: DockerCommandAction, serverID: UUID, containerID: String) async {
        actionInProgress = action
        actionFailure = nil
        lastSucceededAction = nil
        let result = await viewModel.performDockerAction(action, containerID: containerID, expectedServerID: serverID)
        // The result shows now; the activity read below can take up to a minute on a slow host.
        actionInProgress = nil
        switch result {
        case .success:
            if action == .removeForce { dismiss() }
        case .failure(let message):
            actionFailure = message
        }
        if case .success = result, action != .removeForce {
            // Show the refreshed state; if the list still lags, say so and look once more.
            lastSucceededAction = action
            if isPendingVerification {
                try? await Task.sleep(for: .seconds(2))
                await viewModel.refreshDockerNow()
            }
        }
        await loadActivity()
    }

    private var shortcutActionConfirmationTitle: String {
        guard let action = shortcutActionConfirmation else { return "Run Shortcut Action" }
        return "Run \(shortcutActionDisplayName(action))?"
    }

    private var shortcutActionConfirmationMessage: String {
        guard let action = shortcutActionConfirmation else { return "" }
        return "Shortcut opened Nodex. Run \(shortcutActionDisplayName(action).lowercased()) on \(container.name) now?"
    }

    private func shortcutActionDisplayName(_ action: DockerCommandAction) -> String {
        switch action {
        case .start:
            return "Start"
        case .stop:
            return "Stop"
        case .restart:
            return "Restart"
        case .removeForce:
            return "Remove"
        }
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

    private func normalizedContainerLabel(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    private func activitySummary(_ window: ActivityWindow?) -> String {
        guard let window else { return "the selected period" }
        let format = Date.FormatStyle(date: .abbreviated, time: .shortened)
        return "\(window.start.formatted(format)) to \(window.end.formatted(format))"
    }

    private func loadActivity() async {
        let window = activitySelection.window(now: Date())
        let request = activityModel.begin(window: window)
        let result = await viewModel.fetchDockerTimeline(containerID: container.id, window: window)
        guard !Task.isCancelled else {
            activityModel.abandon(request)
            return
        }
        // Events change only when their timeline is accepted, so the two cards never disagree.
        if activityModel.finish(request, outcome: result.outcome, now: Date()),
           case .loaded = result.outcome {
            recentEvents = result.events
        }
    }

    @MainActor
    private func armPendingShortcutActionIfNeeded() {
        guard let pending = viewModel.pendingContainerRoute else { return }
        guard IntentRouteArming.isCurrent(routeServerID: pending.serverID, selected: viewModel.selectedServerID) else { return }
        guard pending.containerID == container.id
            || pending.containerID == container.shortID
            || pending.containerID == container.name
        else { return }
        guard let actionIdentifier = pending.actionIdentifier,
              let action = DockerCommandAction(rawValue: actionIdentifier)
        else {
            return
        }
        viewModel.pendingContainerRoute = nil
        switch containerRoute(for: action) {
        case .confirm:
            requestAction(action)  // the same confirmation gate as a tap
        case .run:
            shortcutActionConfirmation = action
        }
    }

    private func eventSubtitle(_ event: DockerContainerEvent) -> String {
        let time = event.timestamp.formatted(date: .omitted, time: .shortened)
        if event.detail.isEmpty {
            return "\(time) • \(event.actorName)"
        }
        return "\(time) • \(event.actorName) • \(event.detail)"
    }

    private func eventIcon(_ action: String) -> String {
        let lower = action.lowercased()
        if lower.contains("die") || lower.contains("kill") || lower.contains("oom") { return "xmark.octagon" }
        if lower.contains("start") || lower.contains("unpause") { return "play.circle" }
        if lower.contains("stop") || lower.contains("pause") { return "pause.circle" }
        if lower.contains("health") { return "heart.text.square" }
        if lower.contains("restart") { return "arrow.clockwise.circle" }
        return "clock.arrow.circlepath"
    }

    private func eventColor(_ action: String) -> Color {
        let lower = action.lowercased()
        if lower.contains("die") || lower.contains("kill") || lower.contains("oom") { return DS.destructive }
        if lower.contains("health") && lower.contains("unhealthy") { return DS.warning }
        if lower.contains("start") || lower.contains("unpause") { return DS.success }
        return DS.textSecondary
    }

    private func timelineIcon(_ kind: ContainerActivityTimelineKind) -> String {
        switch kind {
        case .action:
            return "bolt.fill"
        case .event:
            return "clock.arrow.circlepath"
        case .log:
            return "doc.text"
        }
    }

    private func timelineColor(_ kind: ContainerActivityTimelineKind, title: String) -> Color {
        switch kind {
        case .action:
            return DS.accentPrimary
        case .log:
            return DS.textSecondary
        case .event:
            return eventColor(title)
        }
    }
}

private struct DestructiveDockerAction: Identifiable {
    let id = UUID()
    let confirmation: ActionConfirmation
    let action: DockerCommandAction
    /// The server and container the confirmation named; they travel with it to the action (issue #37).
    let serverID: UUID
    let containerID: String
}

// MARK: - Logs View

/// The window and search one log was read with. A log is labelled with these, never with controls changed since.
struct LogReadScope: Equatable {
    let minutes: Int
    let end: Date
    let search: String?

    var window: String {
        let start = end.addingTimeInterval(-Double(minutes * 60))
        return "\(Self.time(start)) to \(Self.time(end))"
    }

    var summary: String {
        guard let search else { return window }
        return "\(window), matching “\(search)”"
    }

    private static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

struct DockerLogsView: View {
    @Environment(AppViewModel.self) private var viewModel
    let container: DockerContainer
    @State private var logs: String = ""
    /// What the newest load asked for: the log shown, or the one being fetched in its place.
    @State private var readScope: LogReadScope?
    @State private var search = ""
    @State private var windowMinutes = 180
    @State private var windowEnd: Date?
    @State private var isLoading = true
    @State private var loadGeneration = 0

    var body: some View {
        // Pushed from the container detail: the navigation bar's Back button returns to the same selection.
        Group {
            ScreenScaffold {
                controlsCard
                savedSearchesCard
                if isLoading {
                    Card {
                        CardRow(
                            title: "Fetching logs…",
                            subtitle: readScope?.summary,
                            leadingIcon: "arrow.triangle.2.circlepath",
                            leadingIconColor: DS.textSecondary,
                            accessory: { ProgressView() }
                        )
                    }
                } else {
                    logsCard
                }
            }
            .navigationTitle("\(container.name) Logs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await loadLogs() }
                    } label: {
                        Label("Refresh container logs", systemImage: "arrow.clockwise")
                    }
                    .disabled(isLoading)
                }
            }
            .task {
                await loadLogs()
            }
            // A stepped window loads once the stepping stops, unless another load has already covered it.
            .task(id: windowMinutes) {
                guard isWindowUnread else { return }
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled, isWindowUnread else { return }
                // Its own task, so a further step never cancels a load that has started.
                Task { await loadLogs() }
            }
        }
    }

    private var isWindowUnread: Bool {
        guard let readScope else { return false }
        return readScope.minutes != windowMinutes
    }

    private func loadLogs() async {
        // Only the newest load may assign logs and end loading; a slower earlier one is dropped (issue #26 item 32).
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        let scope = LogReadScope(minutes: windowMinutes, end: effectiveWindowEnd, search: trimmedSearch)
        readScope = scope
        let loaded = await viewModel.fetchDockerLogExplorer(
            containerID: container.id,
            lines: 1_000,
            sinceMinutes: scope.minutes,
            search: scope.search,
            windowEnd: windowEnd
        )
        guard generation == loadGeneration else { return }
        logs = loaded
        isLoading = false
    }

    private var savedSearches: [SavedLogSearch] {
        viewModel.savedLogSearches(kind: .dockerLogs).filter { $0.containerID == container.id }
    }

    private var controlsCard: some View {
        Card {
            TextField("Search", text: $search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .dsInputField()
                .submitLabel(.search)
                .onSubmit { Task { await loadLogs() } }

            Stepper("Window \(windowMinutes) minutes", value: $windowMinutes, in: 30...720, step: 30)
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: windowMinutes)

            HStack(spacing: AppSpacing.s) {
                Button("Older") {
                    shiftOlder()
                    Task { await loadLogs() }
                }
                .disabled(isLoading)

                Button("Latest") {
                    windowEnd = nil
                    Task { await loadLogs() }
                }
                .disabled(isLoading || windowEnd == nil)

                Button("Newer") {
                    shiftNewer()
                    Task { await loadLogs() }
                }
                .disabled(isLoading || windowEnd == nil)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                Task { await loadLogs() }
            } label: {
                LabeledContent {
                    if isLoading {
                        ProgressView()
                    }
                } label: {
                    Label(isLoading ? "Loading…" : "Refresh", systemImage: "arrow.clockwise")
                }
            }
            .disabled(isLoading)
        }
    }

    private var savedSearchesCard: some View {
        Card(
            title: "Saved Searches",
            footer: savedSearches.isEmpty ? "Save common hunts for this container and rerun them fast." : nil
        ) {
            ForEach(savedSearches) { savedSearch in
                Button {
                    apply(savedSearch)
                } label: {
                    Label(savedSearch.name, systemImage: "magnifyingglass")
                }
                .swipeActions {
                    Button("Delete", role: .destructive) {
                        viewModel.deleteLogSearch(savedSearch.id)
                    }
                }
                .contextMenu {
                    Button("Delete", role: .destructive) {
                        viewModel.deleteLogSearch(savedSearch.id)
                    }
                }
            }
            Button {
                saveCurrentSearch()
            } label: {
                Label("Save Current Search", systemImage: "plus.circle")
            }
        }
    }

    private var logsCard: some View {
        Card(title: readScope?.summary) {
            if logs.isEmpty {
                CardRow(
                    title: "No logs",
                    subtitle: "No matching lines in this window.",
                    leadingIcon: "doc.text",
                    leadingIconColor: DS.textSecondary
                )
            } else {
                Text(logs)
                    .font(DS.codeFont)
                    .foregroundStyle(DS.textSecondary)
                    .textSelection(.enabled)
            }
        }
        // The header names the search as it was typed.
        .textCase(nil)
    }

    private var trimmedSearch: String? {
        let value = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private var effectiveWindowEnd: Date {
        windowEnd ?? Date()
    }

    private func shiftOlder() {
        windowEnd = effectiveWindowEnd.addingTimeInterval(-Double(windowMinutes * 60))
    }

    private func shiftNewer() {
        guard let windowEnd else { return }
        let candidate = windowEnd.addingTimeInterval(Double(windowMinutes * 60))
        self.windowEnd = candidate >= Date() ? nil : candidate
    }

    private func saveCurrentSearch() {
        guard
            let savedSearch = try? SavedLogSearchPolicy.makeDocker(
                name: nil,
                minutesBack: windowMinutes,
                containerID: container.id,
                search: trimmedSearch
            )
        else { return }
        viewModel.saveLogSearch(savedSearch)
    }

    private func apply(_ savedSearch: SavedLogSearch) {
        search = savedSearch.search ?? ""
        windowMinutes = savedSearch.minutesBack
        windowEnd = nil
        Task { await loadLogs() }
    }
}

/// Identifies one activity read so the task restarts on any selection change.
private struct ActivityLoadKey: Hashable {
    let containerID: String
    let selection: ActivitySelection
}
