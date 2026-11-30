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
            return terms.localizedStandardContains(searchText)
        }
    }

    private var runningCount: Int {
        viewModel.dockerContainers.filter(\.isRunning).count
    }

    private var stoppedCount: Int {
        viewModel.dockerContainers.count - runningCount
    }

    private var containerGroups: [ContainerGroupSummary] {
        ContainerGroupingPolicy.summarize(
            filteredContainers.map {
                ContainerGroupMember(
                    id: $0.id,
                    name: $0.name,
                    image: $0.image,
                    composeProject: $0.composeProject,
                    composeService: $0.composeService,
                    podName: $0.podName,
                    isRunning: $0.isRunning
                )
            }
        )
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
        .onChange(of: viewModel.dockerContainers) { _, _ in
            consumePendingContainerRoute()
        }
        .onChange(of: viewModel.pendingContainerRoute) { _, _ in
            consumePendingContainerRoute()
        }
        .hapticRefreshable {
            await viewModel.refreshDockerNow()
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
                if let error = viewModel.dockerError {
                    errorBanner(error)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if !isPremiumUnlocked {
                    premiumUpsellCard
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

    private var isPremiumUnlocked: Bool {
        subscriptionManager.isSubscribed || viewModel.isDemoMode || BuildGate.isDevUnlocked
    }

    private func presentPaywall(_ action: PremiumFeaturePaywallAction?) {
        guard action != nil else { return }
        showPaywall = true
    }

    private var premiumUpsellCard: some View {
        Card {
            VStack(alignment: .leading, spacing: AppSpacing.m) {
                HStack(alignment: .top, spacing: AppSpacing.s) {
                    VStack(alignment: .leading, spacing: AppSpacing.xs) {
                        Text("Container reads stay free")
                            .font(DS.sectionFont)
                            .foregroundStyle(DS.textPrimary)
                        Text("Inventory, one-shot stats, and logs stay open. Premium unlocks start, stop, restart, and remove.")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: AppSpacing.s)
                    DSChip(text: "Premium", style: .tagAccent, icon: "lock.fill")
                }

                Button("Unlock Container Actions") {
                    presentPaywall(.presentPaywall(feature: .dockerActions))
                }
                .buttonStyle(DSPrimaryButtonStyle())
            }
            .padding(DS.cardPadding)
        }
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
        let containersByID = Dictionary(uniqueKeysWithValues: filteredContainers.map { ($0.id, $0) })

        return Group {
            ForEach(Array(containerGroups.enumerated()), id: \.element.id) { index, group in
                let containers = group.memberIDs.compactMap { containersByID[$0] }
                containerGroupSection(group, containers: containers)
                    .staggeredReveal(index: index, trigger: filteredContainers.count)
            }
        }
    }

    private func containerGroupSection(_ group: ContainerGroupSummary, containers: [DockerContainer]) -> some View {
        let stateColor = groupHealthColor(group.health)

        return VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack {
                DSSectionHeader(title: group.title)
                Spacer()
                DSChip(text: groupBadgeText(group.kind), style: .statusNeutral, icon: groupBadgeIcon(group.kind))
                Chip(
                    text: "\(group.runningCount)/\(group.totalCount)",
                    color: stateColor
                )
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: group.runningCount)
            }
            Text(group.subtitle)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
            groupSummaryChips(group)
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

    private func groupSummaryChips(_ group: ContainerGroupSummary) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppSpacing.xs + 2) {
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
                DSChip(
                    text: "\(group.distinctImages) images",
                    style: .tagSecondary,
                    icon: "square.stack.3d.up"
                )
                if group.kind == .compose {
                    DSChip(
                        text: "\(group.totalCount) containers",
                        style: .tagSecondary,
                        icon: "shippingbox"
                    )
                } else if group.kind == .pod {
                    DSChip(
                        text: "\(group.totalCount) containers",
                        style: .tagSecondary,
                        icon: "shippingbox.circle"
                    )
                }
            }
            .padding(.vertical, 1)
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
                    Text(containerSubtitle(for: container))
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
        case .partial:
            return "exclamationmark.triangle"
        case .stopped:
            return "pause.circle"
        }
    }

    private func groupHealthStyle(_ health: ContainerGroupHealth) -> DSChipStyle {
        switch health {
        case .healthy:
            return .statusSuccess
        case .partial:
            return .statusWarning
        case .stopped:
            return .statusNeutral
        }
    }

    private func groupHealthColor(_ health: ContainerGroupHealth) -> Color {
        switch health {
        case .healthy:
            return DS.success
        case .partial:
            return DS.warning
        case .stopped:
            return DS.textSecondary
        }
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
    @State private var recentEvents: [DockerContainerEvent] = []
    @State private var activityTimeline: [ContainerActivityTimelineEntry] = []
    @State private var eventWindowMinutes = 180
    @State private var eventWindowEnd: Date?
    @State private var isLoadingEvents = true
    @State private var isLoadingTimeline = true
    @State private var showPaywall = false
    @State private var shortcutActionConfirmation: DockerCommandAction?
    @State private var actionFailure: String?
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
                        eventsCard
                        activityTimelineCard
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
            .task(id: container.id) {
                await loadActivity()
                armPendingShortcutActionIfNeeded()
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
                        Task { await runAction(request.action) }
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
                        Task { await runAction(action) }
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
                    if let service = normalizedContainerLabel(container.composeService) {
                        CardDivider()
                        CardRow(title: "Service", subtitle: service)
                    }
                    if let pod = normalizedContainerLabel(container.podName) {
                        CardDivider()
                        CardRow(title: "Pod", subtitle: pod)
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

    private var eventsCard: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack {
                DSSectionHeader(title: "Events")
                Spacer()
                if isLoadingEvents {
                    ProgressView().controlSize(.small)
                }
            }
            Card {
                VStack(spacing: 0) {
                    eventsControls
                    if recentEvents.isEmpty && !isLoadingEvents {
                        CardDivider()
                        CardRow(
                            title: "No recent events",
                            subtitle: eventWindowSummary,
                            leadingIcon: "clock.arrow.circlepath",
                            leadingIconColor: DS.textSecondary
                        )
                    } else if !recentEvents.isEmpty {
                        CardDivider()
                        ForEach(Array(recentEvents.enumerated()), id: \.element.id) { index, event in
                            CardRow(
                                title: event.action.capitalized,
                                subtitle: eventSubtitle(event),
                                leadingIcon: eventIcon(event.action),
                                leadingIconColor: eventColor(event.action)
                            )
                            if index < recentEvents.count - 1 { CardDivider() }
                        }
                    }
                }
            }
        }
    }

    private var eventsControls: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack(spacing: AppSpacing.s) {
                Button("Older") {
                    shiftEventsOlder()
                    Task { await loadActivity() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoadingEvents)

                Button("Latest") {
                    eventWindowEnd = nil
                    Task { await loadActivity() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoadingEvents || eventWindowEnd == nil)

                Button("Newer") {
                    shiftEventsNewer()
                    Task { await loadActivity() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoadingEvents || eventWindowEnd == nil)

                Spacer()

                Button {
                    Task { await loadActivity() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Refresh container activity")
                .disabled(isLoadingEvents)
            }

            Stepper("Window \(eventWindowMinutes) minutes", value: $eventWindowMinutes, in: 30...720, step: 30)
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: eventWindowMinutes)

            Text(eventWindowSummary)
                .font(DS.captionWeakFont)
                .foregroundStyle(DS.textTertiary)
        }
        .padding(DS.cardPadding)
    }

    private var activityTimelineCard: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack {
                DSSectionHeader(title: "Activity Timeline")
                Spacer()
                if isLoadingTimeline {
                    ProgressView().controlSize(.small)
                }
            }
            Card {
                if activityTimeline.isEmpty && !isLoadingTimeline {
                    CardRow(
                        title: "No recent activity",
                        subtitle: eventWindowSummary,
                        leadingIcon: "clock.arrow.circlepath",
                        leadingIconColor: DS.textSecondary
                    )
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(activityTimeline.enumerated()), id: \.element.id) { index, entry in
                            CardRow(
                                title: entry.title,
                                subtitle: entry.detail,
                                leadingIcon: timelineIcon(entry.kind),
                                leadingIconColor: timelineColor(entry.kind, title: entry.title)
                            )
                            if index < activityTimeline.count - 1 { CardDivider() }
                        }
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
                            actionRow(title: "Remove", icon: "trash.fill", color: DS.destructive, action: .removeForce)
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
        action: DockerCommandAction
    ) -> some View {
        CardRow(
            title: actionInProgress == action ? progressTitle(for: action, fallback: title) : title,
            leadingIcon: icon,
            leadingIconColor: color,
            action: actionInProgress == nil ? { requestAction(action) } : nil,
            accessory: {
                if actionInProgress == action {
                    ProgressView().controlSize(.small)
                }
            }
        )
    }

    /// Stop, restart and remove only ask here; start runs at once. The Shortcut route uses the same gate.
    private func requestAction(_ action: DockerCommandAction) {
        switch containerRoute(for: action) {
        case .paywall:
            presentPaywall(dockerActionGate.paywallAction)
        case .confirm(let confirmation):
            pendingDestructiveAction = DestructiveDockerAction(confirmation: confirmation, action: action)
        case .run:
            Task { await runAction(action) }
        }
    }

    private func containerRoute(for action: DockerCommandAction) -> ActionConfirmationPolicy.Route {
        ActionConfirmationPolicy.containerRoute(
            entitled: canManageContainers, action: action, container: container.name,
            server: viewModel.hostConfig.displayName)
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
        actionFailure = nil
        let result = await viewModel.performDockerAction(action, containerID: container.id)
        await loadActivity()
        actionInProgress = nil
        switch result {
        case .success:
            if action == .removeForce { dismiss() }
        case .failure(let message):
            actionFailure = message
        }
    }

    private func presentPaywall(_ action: PremiumFeaturePaywallAction?) {
        guard action != nil else { return }
        showPaywall = true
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

    private var effectiveEventWindowEnd: Date {
        eventWindowEnd ?? Date()
    }

    private var eventWindowSummary: String {
        let end = effectiveEventWindowEnd
        let start = end.addingTimeInterval(-Double(eventWindowMinutes * 60))
        return "\(eventTime(start)) to \(eventTime(end))"
    }

    private func eventTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private func shiftEventsOlder() {
        eventWindowEnd = effectiveEventWindowEnd.addingTimeInterval(-Double(eventWindowMinutes * 60))
    }

    private func shiftEventsNewer() {
        guard let eventWindowEnd else { return }
        let candidate = eventWindowEnd.addingTimeInterval(Double(eventWindowMinutes * 60))
        self.eventWindowEnd = candidate >= Date() ? nil : candidate
    }

    private func loadActivity() async {
        isLoadingEvents = true
        isLoadingTimeline = true
        recentEvents = await viewModel.fetchDockerEvents(
            containerID: container.id,
            sinceMinutes: eventWindowMinutes,
            windowEnd: eventWindowEnd
        )
        activityTimeline = await viewModel.fetchDockerTimeline(
            containerID: container.id,
            sinceMinutes: eventWindowMinutes,
            windowEnd: eventWindowEnd
        )
        isLoadingEvents = false
        isLoadingTimeline = false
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
        case .paywall:
            presentPaywall(dockerActionGate.paywallAction)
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
}

// MARK: - Logs View

struct DockerLogsView: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    let container: DockerContainer
    @State private var logs: String = ""
    @State private var search = ""
    @State private var windowMinutes = 180
    @State private var windowEnd: Date?
    @State private var isLoading = true
    @State private var loadGeneration = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.sectionSpacing) {
                        controlsCard
                        savedSearchesCard
                        if isLoading {
                            Card {
                                CardRow(
                                    title: "Fetching logs...",
                                    subtitle: logWindowSummary,
                                    leadingIcon: "arrow.triangle.2.circlepath",
                                    leadingIconColor: DS.textSecondary
                                )
                            }
                        } else {
                            logsCard
                        }
                    }
                    .contentColumn(maxWidth: sizeClass == .regular ? DS.contentMaxWidth : .infinity)
                    .padding(.horizontal, DS.screenPadding)
                    .padding(.vertical, DS.screenPadding)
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
                    .disabled(isLoading)
                    .accessibilityLabel("Refresh container logs")
                }
            }
            .task {
                await loadLogs()
            }
        }
        .presentationDetents([.large])
    }

    private func loadLogs() async {
        // Only the newest load may assign logs and end loading; a slower earlier one is dropped (issue #26 item 32).
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        let loaded = await viewModel.fetchDockerLogExplorer(
            containerID: container.id,
            lines: 1_000,
            sinceMinutes: windowMinutes,
            search: trimmedSearch,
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
            VStack(alignment: .leading, spacing: AppSpacing.m) {
                TextField("Search", text: $search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .dsInputField()

                Stepper("Window \(windowMinutes) minutes", value: $windowMinutes, in: 30...720, step: 30)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: windowMinutes)

                HStack(spacing: AppSpacing.s) {
                    Button("Older") {
                        shiftOlder()
                        Task { await loadLogs() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isLoading)

                    Button("Latest") {
                        windowEnd = nil
                        Task { await loadLogs() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isLoading || windowEnd == nil)

                    Button("Newer") {
                        shiftNewer()
                        Task { await loadLogs() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isLoading || windowEnd == nil)

                    Spacer()

                    Text(logWindowSummary)
                        .font(DS.captionWeakFont)
                        .foregroundStyle(DS.textTertiary)
                }

                Button {
                    Task { await loadLogs() }
                } label: {
                    HStack(spacing: AppSpacing.s) {
                        if isLoading {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(.white)
                                .scaleEffect(0.85)
                        }
                        Text(isLoading ? "Loading…" : "Refresh")
                    }
                }
                .buttonStyle(DSPrimaryButtonStyle())
                .disabled(isLoading)
            }
            .padding(DS.cardPadding)
        }
    }

    private var savedSearchesCard: some View {
        Card {
            VStack(alignment: .leading, spacing: AppSpacing.m) {
                HStack(spacing: AppSpacing.s) {
                    DSSectionHeader(title: "Saved Searches")
                    Spacer()
                    Button("Save Current") {
                        saveCurrentSearch()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if savedSearches.isEmpty {
                    Text("Save common hunts for this container and rerun them fast.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: AppSpacing.s) {
                            ForEach(savedSearches) { savedSearch in
                                Button(savedSearch.name) {
                                    apply(savedSearch)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .contextMenu {
                                    Button("Delete", role: .destructive) {
                                        viewModel.deleteLogSearch(savedSearch.id)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(DS.cardPadding)
        }
    }

    private var logsCard: some View {
        Card {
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
                    .padding(DS.cardPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var trimmedSearch: String? {
        let value = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private var effectiveWindowEnd: Date {
        windowEnd ?? Date()
    }

    private var logWindowSummary: String {
        let end = effectiveWindowEnd
        let start = end.addingTimeInterval(-Double(windowMinutes * 60))
        return "\(logTime(start)) to \(logTime(end))"
    }

    private func logTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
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
