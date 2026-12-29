//
//  DockerView.swift
//  Nodex

import SwiftUI
import NodexCore

struct DockerView: View {
    @Environment(AppViewModel.self) private var viewModel
    @State private var selectedContainer: DockerContainer? = nil
    /// One owner per open list, so closing one never stops the containers poll of another window.
    @State private var pollOwner = "docker-\(UUID().uuidString)"
    @State private var searchText = ""
    @State private var filter: DockerContainerFilter = .all
    @State private var dismissedActionFailures: Set<UUID> = []
    /// Why the last detail closed while a confirmation was open.
    @State private var closedDetailNotice: String?
    /// The server a sudo password is being typed for; nil while the prompt is closed.
    @State private var sudoPromptServer: SudoPromptServer?
    @State private var sudoPrompt = PasswordPromptTracker()

    /// The newest container action on this server that failed or whose outcome is unknown, until it is dismissed or
    /// a later action on the same container replaces it. Read from the view model's record, so closing the detail
    /// early does not lose it.
    private var listedActionFailure: ActionTranscriptEntry? {
        var seenTargets: Set<String> = []
        for entry in viewModel.actionTranscripts.reversed()
        where entry.serverID == viewModel.hostConfig.id && entry.feature.hasPrefix("docker.") {
            guard seenTargets.insert(entry.target).inserted else { continue }
            if entry.outcome != .success, !dismissedActionFailures.contains(entry.id) { return entry }
        }
        return nil
    }

    private var runtimeName: String {
        ContainerScreenStatePolicy.runtimeName(
            isPodman: viewModel.isDemoMode ? false : viewModel.hostConfig.capabilities?.isPodman)
    }

    private var screenState: ContainerScreenState {
        ContainerScreenStatePolicy.state(
            isConnected: viewModel.connectionState == .connected,
            capabilitiesKnown: viewModel.dockerCapabilitiesKnown,
            isCheckingCapabilities: viewModel.capabilitiesCheckInFlight,
            checkError: viewModel.capabilityDetectionError,
            hasRuntime: viewModel.hasDockerRuntime,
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
                    health: $0.health,
                    isFailing: $0.status == .dead || $0.status == .restarting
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
            case .checkFailed(let message):
                checkFailedView(message)
            case .notConnected:
                notConnectedView
            case .runtimeUnreachable(let message):
                runtimeUnreachableView(message)
            case .runtimeAbsent:
                runtimeAbsentView
            case .permissionUnavailable:
                permissionView
            default:
                contentView
            }
        }
        .monitoringTitle(RootDestination.containers.title)
        .onAppear {
            updateDockerPollingAccess()
        }
        .onDisappear {
            viewModel.releaseDockerPolling(owner: pollOwner)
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
        // A prompt and its error belong to the server they were opened for.
        .onChange(of: viewModel.selectedServerID) { _, _ in
            sudoPromptServer = nil
            sudoPrompt.reset()
        }
        .outcomeRefreshable { await viewModel.refreshOrConnect(scope: .docker) }
        .sheet(item: $selectedContainer) { container in
            DockerContainerDetailView(container: container, serverID: viewModel.hostConfig.id) { message in
                closedDetailNotice = message
            }
        }
        .sheet(item: $sudoPromptServer) { server in
            sudoPasswordSheet(for: server)
        }
    }

    private func sudoPasswordSheet(for server: SudoPromptServer) -> some View {
        PasswordPromptSheet(
            title: "Enter Sudo Password",
            message: "Nodex uses it to list containers on \(server.name) until the connection ends. To keep it, save it in the server settings.",
            confirmTitle: "Use",
            onConfirm: { password in
                let attempt = sudoPrompt.begin(selection: viewModel.serverSelections)
                Task {
                    let error = await viewModel.useSudoPasswordForContainers(password, expectedServerID: server.id)
                    sudoPrompt.finish(attempt, message: error, selection: viewModel.serverSelections)
                }
            },
            onCancel: { sudoPrompt.cancel() }
        )
        .presentationDetents([.medium])
    }

    private func updateDockerPollingAccess() {
        if viewModel.hasDockerAccess {
            viewModel.requestDockerPolling(owner: pollOwner)
            consumePendingContainerRoute()
        } else {
            viewModel.releaseDockerPolling(owner: pollOwner)
        }
    }

    private func consumePendingContainerRoute() {
        guard let pending = viewModel.pendingContainerRoute else { return }
        guard IntentRouteArming.isCurrent(routeServerID: pending.serverID, selected: viewModel.selectedServerID) else {
            viewModel.pendingContainerRoute = nil
            return
        }
        guard let container = viewModel.dockerContainers.first(where: { $0.isMeant(by: pending.containerID) }) else {
            // It was listed when the route was armed. Kept, the route would open by itself once it is listed again.
            viewModel.pendingContainerRoute = nil
            viewModel.explainUnopenedRoute(
                to: pending.containerID, on: pending.serverID,
                target: viewModel.dockerContainersLoaded ? .notListed : .unreadable)
            return
        }
        closedDetailNotice = nil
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
                subtitle: "Looking for Docker or Podman on this server.")
        }
    }

    private func checkFailedView(_ message: String) -> some View {
        ScreenScaffold {
            EmptyStateCard(
                icon: "exclamationmark.triangle",
                title: "Could not check for a container runtime",
                subtitle: message)
            checkAgainButton
        }
    }

    private func runtimeUnreachableView(_ message: String) -> some View {
        ScreenScaffold {
            EmptyStateCard(
                icon: "exclamationmark.triangle",
                title: "\(runtimeName) is not answering",
                subtitle: "\(runtimeName) is installed, but its daemon does not respond, so its containers are unknown.\n\(message)")
            checkAgainButton
        }
    }

    private var notConnectedView: some View {
        let kind = viewModel.monitoringConnectionKind
        let isConnecting = kind == .connecting || kind == .reconnecting
        var reason = "Connect to this server to see its containers."
        if isConnecting {
            reason = "Containers are read once the connection is up."
        } else if case .failed(let message) = kind {
            reason = message
        }
        return ScreenScaffold {
            EmptyStateCard(
                icon: "network.slash",
                title: isConnecting ? "Connecting" : "Not connected",
                subtitle: reason)
            if viewModel.offersConnectionRetry {
                Button {
                    Task { [serverID = viewModel.hostConfig.id] in await viewModel.retryConnection(serverID: serverID) }
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
            } else if kind == .offline {
                Button {
                    Task { [serverID = viewModel.hostConfig.id] in await viewModel.connect(releasingHoldFor: serverID) }
                } label: {
                    Label("Connect", systemImage: "arrow.clockwise")
                }
            }
        }
    }

    private var checkAgainButton: some View {
        let isChecking = viewModel.capabilitiesCheckInFlight || viewModel.isRefreshingDocker
        return Button {
            Task { await viewModel.refreshNow(scope: .docker) }
        } label: {
            LabeledContent {
                if isChecking {
                    ProgressView()
                }
            } label: {
                Label("Check Again", systemImage: "arrow.clockwise")
            }
        }
        .disabled(isChecking || viewModel.connectionState != .connected)
    }

    private var runtimeAbsentView: some View {
        ScreenScaffold {
            EmptyStateCard(
                icon: "shippingbox",
                title: "\(runtimeName) not found",
                subtitle: viewModel.capabilityDetectionError.map { "The latest check failed: \($0)" }
                    ?? "Neither Docker nor Podman was found on this server.")
            checkAgainButton
        }
    }

    private var permissionView: some View {
        ScreenScaffold {
            EmptyStateCard(
                icon: "lock",
                title: "Permission needed",
                subtitle: viewModel.dockerRefusedSudoPassword == nil
                    ? "\(runtimeName) on this server needs sudo to list containers. Enable sudo access for this server to see them."
                    : "\(runtimeName) on this server needs sudo to list containers, and the server did not accept the sudo password.")
            sudoAccessButtons
        }
    }

    @ViewBuilder
    private var sudoAccessButtons: some View {
        if let message = sudoPrompt.message {
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(DS.destructive)
        }
        Button {
            sudoPrompt.open()
            sudoPromptServer = SudoPromptServer(id: viewModel.hostConfig.id, name: viewModel.hostConfig.displayName)
        } label: {
            Label("Enter sudo password", systemImage: "key")
        }
        .disabled(viewModel.connectionState != .connected)
        Button {
            viewModel.openSelectedServerSettings()
        } label: {
            Label("Server settings", systemImage: "gearshape")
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
            if let closedDetailNotice {
                closedDetailBanner(closedDetailNotice)
            }
            if let reason = viewModel.dockerStaleReason {
                staleBanner(reason)
            }
            if let statsError = viewModel.dockerStatsError, viewModel.dockerStaleReason == nil {
                statsBanner(statsError)
            }
            switch screenState {
            case .firstLoad:
                firstLoadRow
            case .firstLoadFailed, .noContainersAfterError:
                EmptyView()
            case .noContainers:
                emptyState(title: "No containers", subtitle: emptyListText)
            case .noMatches:
                emptyState(title: "No matching containers", subtitle: "Try a different search or filter.")
            default:
                containerSections
            }
            rootListingSection
        }
        .screenList()
        .animation(DS.springSnappy, value: filter)
        .animation(DS.springSnappy, value: viewModel.dockerError)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search containers")
    }

    private var emptyListText: String {
        ContainerScreenStatePolicy.emptyListText(
            runtimeName: runtimeName, rootListing: viewModel.dockerRootListing,
            username: viewModel.hostConfig.username)
    }

    /// Podman's list of the login user says nothing about root's containers, so an incomplete list says so.
    @ViewBuilder
    private var rootListingSection: some View {
        if viewModel.dockerContainersLoaded,
            let note = ContainerScreenStatePolicy.rootListingNote(
                viewModel.dockerRootListing, username: viewModel.hostConfig.username)
        {
            Section {
                sudoAccessButtons
            } header: {
                Text("Containers of root")
            } footer: {
                Text(note)
            }
        }
    }

    private var filterSection: some View {
        Section {
            DSSegmentedControl(
                selection: $filter,
                options: DockerContainerFilter.allCases,
                label: { $0.title }
            )
            .plainListRow()
        } header: {
            Text(runtimeName)
        }
    }

    private var containerSections: some View {
        let containersByID = Dictionary(viewModel.dockerContainers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        return ForEach(containerGroups) { group in
            let containers = group.visibleMemberIDs.compactMap { containersByID[$0] }
            containerGroupSection(group, containers: containers)
        }
    }

    private func containerGroupSection(_ group: ContainerGroupSummary, containers: [DockerContainer]) -> some View {
        let stateColor = group.attentionCount > 0 ? DS.warning : groupHealthColor(group.health)

        return Section {
            LabeledContent {
                Text("\(group.runningCount)/\(group.totalCount) running")
                    .monospacedDigit()
                    .foregroundStyle(stateColor)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: group.runningCount)
            } label: {
                if let attention = group.attentionText {
                    DSChip(text: attention, style: .statusWarning, icon: "exclamationmark.triangle")
                } else {
                    DSChip(
                        text: groupHealthText(group.health),
                        style: groupHealthStyle(group.health),
                        icon: groupHealthIcon(group.health)
                    )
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
            closedDetailNotice = nil
            selectedContainer = container
        } label: {
            LabeledContent {
                HStack(spacing: AppSpacing.s) {
                    containerReadings(container)
                    RowChevron()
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

    private func containerReadings(_ container: DockerContainer) -> some View {
        VStack(alignment: .trailing, spacing: AppSpacing.xxs) {
            if let stats = viewModel.dockerStats[container.id] ?? viewModel.dockerStats[container.shortID] {
                Text(stats.cpuPercent.map { String(format: "CPU %.1f%%", $0) } ?? "CPU unavailable")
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
    }

    private func containerSubtitle(for container: DockerContainer) -> String {
        container.runsAsRoot ? "root • \(placeAndImage(of: container))" : placeAndImage(of: container)
    }

    private func placeAndImage(of container: DockerContainer) -> String {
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
            return "Partly running"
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
            return "circle.lefthalf.filled"
        case .stopped:
            return "pause.circle"
        }
    }

    private func groupHealthStyle(_ health: ContainerGroupHealth) -> DSChipStyle {
        switch health {
        case .healthy, .running:
            return .statusSuccess
        case .partial, .stopped:
            return .statusNeutral
        }
    }

    private func groupHealthColor(_ health: ContainerGroupHealth) -> Color {
        switch health {
        case .healthy, .running:
            return DS.success
        case .partial, .stopped:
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
                title: failure.outcome == .unknown ? "Container action: outcome unknown" : "Container action failed",
                subtitle: "\(name): \(failure.summary)",
                leadingIcon: "exclamationmark.triangle",
                leadingIconColor: failure.outcome == .unknown ? DS.warning : DS.destructive,
                accessory: {
                    Button("Dismiss") { dismissedActionFailures.insert(failure.id) }
                        .buttonStyle(.borderless)
                }
            )
        }
    }

    private func closedDetailBanner(_ message: String) -> some View {
        Card {
            CardRow(
                title: "Action cancelled",
                subtitle: message,
                leadingIcon: "info.circle",
                leadingIconColor: DS.textSecondary,
                accessory: {
                    Button("Dismiss") { closedDetailNotice = nil }
                        .buttonStyle(.borderless)
                }
            )
        }
    }

    /// The last list and statistics stay on screen, so say how old they are.
    private func staleBanner(_ reason: String) -> some View {
        Card {
            CardRow(
                title: staleTitle(reason),
                subtitle: staleSubtitle(reason),
                leadingIcon: "exclamationmark.triangle",
                leadingIconColor: DS.destructive
            )
            if ContainerRuntimeFailure(message: reason) == .sudoRefused {
                sudoAccessButtons
            }
        }
    }

    private func staleTitle(_ reason: String) -> String {
        if viewModel.connectionState != .connected { return "Containers are not being updated" }
        return ContainerRuntimeFailure(message: reason) == .unreachable
            ? "\(runtimeName) is not answering" : "\(runtimeName) refresh failed"
    }

    private func staleSubtitle(_ reason: String) -> String {
        var lines = [reason]
        if let listed = viewModel.dockerListedAt {
            lines.append("The list is from \(readTime(listed)).")
        }
        if let updated = viewModel.dockerStatsUpdatedAt, !viewModel.dockerStats.isEmpty {
            lines.append("Statistics shown are from \(readTime(updated)).")
        }
        return lines.joined(separator: "\n")
    }

    private func statsBanner(_ message: String) -> some View {
        let lastRead = viewModel.dockerStatsUpdatedAt.map { "Last read at \(readTime($0)). " } ?? ""
        return Card {
            CardRow(
                title: "Statistics unavailable",
                subtitle: lastRead + message,
                leadingIcon: "chart.bar.xaxis",
                leadingIconColor: DS.warning
            )
        }
    }

    private func readTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .standard)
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

/// The server a sudo prompt was opened for; the password goes to that one or nowhere.
private struct SudoPromptServer: Identifiable {
    let id: UUID
    let name: String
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
