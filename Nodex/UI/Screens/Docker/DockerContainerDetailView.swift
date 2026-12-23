import SwiftUI
import NodexCore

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
                Card(title: "Alerts") {
                    AlertRuleToggle(subject: .container(container.name), serverID: serverID)
                }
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
