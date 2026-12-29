import SwiftUI
import NodexCore

/// The container as one pass of the detail shows it, from one look through the list.
struct ContainerDetailPresentation {
    /// The listed container, so state and actions follow the refreshed list; the one that was opened when it is gone.
    let container: DockerContainer
    let binding: ContainerDetailBinding
    let stats: DockerContainerStats?

    init(
        initial: DockerContainer, boundServerID: UUID, selectedServerID: UUID,
        listed: some Sequence<DockerContainer>, stats: [String: DockerContainerStats]
    ) {
        let live = listed.first { $0.id == initial.id }
        container = live ?? initial
        binding = .resolve(
            boundServerID: boundServerID, selectedServerID: selectedServerID, containerListed: live != nil)
        self.stats = stats[container.id] ?? stats[container.shortID]
    }
}

// MARK: - Container Detail View

struct DockerContainerDetailView: View {
    @Environment(AppViewModel.self) private var viewModel
    /// The container as it was when the detail opened. Facts shown come from the live list; this is the identity.
    let initialContainer: DockerContainer
    /// The server the detail was opened for. Every confirmation and action stays bound to it (issue #37).
    let serverID: UUID
    /// Told why when the detail closes by itself while a confirmation is open; this screen is gone by then.
    let onConfirmationCancelled: (String) -> Void
    @State private var showingLogs = false
    @State private var lastSucceededAction: DockerCommandAction?
    @State private var actionInProgress: DockerCommandAction? = nil
    @State private var pendingDestructiveAction: DestructiveDockerAction?
    /// Events and timeline come from one read per refresh and are applied together (issue #51).
    @State private var recentEvents: [DockerContainerEvent] = []
    @State private var activitySelection = ActivitySelection()
    @State private var activityModel = ActivityTimelineModel()
    @State private var shortcutActionConfirmation: DockerCommandAction?
    @State private var actionFailure: ActionFailure?
    @Environment(\.dismiss) private var dismiss

    init(container: DockerContainer, serverID: UUID, onConfirmationCancelled: @escaping (String) -> Void) {
        self.initialContainer = container
        self.serverID = serverID
        self.onConfirmationCancelled = onConfirmationCancelled
    }

    /// Everything the screen shows of the container comes from one of these per pass. An action takes a new one when it
    /// is tapped, because the list may have changed since.
    private var current: ContainerDetailPresentation {
        ContainerDetailPresentation(
            initial: initialContainer, boundServerID: serverID, selectedServerID: viewModel.hostConfig.id,
            listed: viewModel.dockerContainers, stats: viewModel.dockerStats)
    }

    /// What the list says about the last action that succeeded here; confirmed while there is none.
    private func verification(of container: DockerContainer) -> ContainerActionVerification {
        guard let action = lastSucceededAction,
            let endedAt = viewModel.containerActionEnd(containerID: container.id, serverID: serverID)
        else { return .confirmed }
        return ContainerActionVerification.outcome(
            after: action, endedAt: endedAt, listReadAt: viewModel.dockerListedAt, listedRunning: container.isRunning)
    }

    var body: some View {
        let shown = current
        let container = shown.container
        let binding = shown.binding
        NavigationStack {
            ScreenScaffold {
                staleCard
                statusCard(container)
                if let s = shown.stats {
                    statsCard(s)
                } else if container.isRunning, let error = viewModel.dockerStatsError {
                    Card(title: "Resources") {
                        CardRow(title: "Statistics unavailable", subtitle: error)
                    }
                }
                if !container.ports.isEmpty { portsCard(container) }
                actionsCard(container)
                Card(title: "Alerts") {
                    AlertRuleToggle(
                        subject: .container(container.name), serverID: serverID, runsAsRoot: container.runsAsRoot)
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
                reportCancelledConfirmation(state)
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
                actionFailureTitle,
                isPresented: Binding(
                    get: { actionFailure != nil },
                    set: { if !$0 { actionFailure = nil } }
                )
            ) {
                Button("OK", role: .cancel) { actionFailure = nil }
            } message: {
                Text(actionFailure?.message ?? "")
            }
            .confirmationDialog(
                shortcutConfirmation(for: container)?.title ?? "Run Shortcut Action",
                isPresented: Binding(
                    get: { shortcutActionConfirmation != nil },
                    set: { if !$0 { shortcutActionConfirmation = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let action = shortcutActionConfirmation {
                    Button(action.displayName, role: action == .remove ? .destructive : nil) {
                        shortcutActionConfirmation = nil
                        Task { await runAction(action, serverID: serverID, containerID: container.id) }
                    }
                }
                Button("Cancel", role: .cancel) {
                    shortcutActionConfirmation = nil
                }
            } message: {
                Text(shortcutConfirmation(for: container)?.message ?? "")
            }
        }
    }

    private func reportCancelledConfirmation(_ state: ContainerDetailBinding) {
        guard pendingDestructiveAction != nil || shortcutActionConfirmation != nil,
            let message = state.invalidationMessage
        else { return }
        onConfirmationCancelled(message)
    }

    /// The facts below stay on screen when a refresh fails, so say that they are old.
    @ViewBuilder
    private var staleCard: some View {
        if let reason = viewModel.dockerStaleReason {
            Card {
                CardRow(
                    title: viewModel.dockerListedAt.map { "Not updated since \(readTime($0))" } ?? "Not updated",
                    subtitle: reason,
                    leadingIcon: "exclamationmark.triangle",
                    leadingIconColor: DS.warning
                )
            }
        }
    }

    private func readTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .standard)
    }

    private func statusCard(_ container: DockerContainer) -> some View {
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
            if container.runsAsRoot {
                CardRow(title: "Owner", value: "root")
            }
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
        Card(title: "Resources", footer: statsFooter) {
            CardRow(
                title: "CPU",
                value: reading(s.cpuPercent.map { String(format: "%.2f%%", $0) }),
                isMonospaced: true
            )
            CardRow(
                title: "Memory",
                value: reading(s.memPercent0to100.map { String(format: "%.1f%%", $0) }),
                isMonospaced: true
            )
            CardRow(title: "Net I/O", value: networkReading(s), isMonospaced: true)
            CardRow(title: "PIDs", value: reading(s.pids.map { "\($0)" }), isMonospaced: true)
        }
        .animation(DS.valueChange, value: s.cpuPercent)
        .animation(DS.valueChange, value: s.memPercent0to100)
    }

    private var statsFooter: String? {
        guard let updated = viewModel.dockerStatsUpdatedAt else { return nil }
        guard let error = viewModel.dockerStatsError else { return "Read at \(readTime(updated))" }
        return "Statistics unavailable, last read at \(readTime(updated)). \(error)"
    }

    private func reading(_ value: String?) -> String {
        value ?? "Unavailable"
    }

    private func networkReading(_ s: DockerContainerStats) -> String {
        guard s.netRxBytes != nil || s.netTxBytes != nil else { return reading(nil) }
        let received = s.netRxBytes.map { formatBytes($0) }
        let sent = s.netTxBytes.map { formatBytes($0) }
        return "\(reading(received)) / \(reading(sent))"
    }

    private func portsCard(_ container: DockerContainer) -> some View {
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
            // The status covers the whole timeline: a period with log lines and no events counts as loaded.
            case .loaded where recentEvents.isEmpty, .empty:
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
        let summary = activitySummary(shown.shownWindow ?? shown.requestedWindow)
        return Card(
            title: "Activity Timeline",
            footer: shown.isCut ? "\(summary). \(ActivityTimelineContent.cutNotice)" : summary
        ) {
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

    /// The action that waits for its outcome on this server, also one that was sent before this detail opened.
    private var runningAction: RunningAction? { viewModel.runningActions.action(on: serverID) }

    private func actionsCard(_ container: DockerContainer) -> some View {
        Card(title: "Actions") {
            if let runningAction, actionInProgress == nil { RunningActionRow(running: runningAction) }
            verificationRow(container)
            ForEach(DockerCommandPolicy.actions(forState: container.status.rawValue), id: \.self) { action in
                actionRow(
                    title: action.displayName, icon: actionIcon(action), color: actionColor(action),
                    action: action)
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

    @ViewBuilder
    private func verificationRow(_ container: DockerContainer) -> some View {
        if let action = lastSucceededAction {
            switch verification(of: container) {
            case .confirmed:
                EmptyView()
            case .waiting:
                CardRow(
                    title: "Waiting for the server to confirm the change",
                    subtitle: "The list still shows the state from before the action.",
                    leadingIcon: "hourglass",
                    leadingIconColor: DS.warning
                )
            case .differs:
                CardRow(
                    title: ContainerActionVerification.differenceText(
                        after: action, state: container.status.displayName),
                    subtitle: "Its logs may say why.",
                    leadingIcon: "exclamationmark.triangle",
                    leadingIconColor: DS.warning
                )
            }
        }
    }

    private func actionIcon(_ action: DockerCommandAction) -> String {
        switch action {
        case .start, .unpause: return "play.fill"
        case .stop: return "stop.fill"
        case .restart: return "arrow.clockwise"
        case .remove: return "trash.fill"
        }
    }

    private func actionColor(_ action: DockerCommandAction) -> Color {
        switch action {
        case .start, .unpause: return DS.success
        case .stop: return DS.warning
        case .restart: return DS.accentPrimary
        case .remove: return DS.destructive
        }
    }

    private func actionRow(
        title: String,
        icon: String,
        color: Color,
        action: DockerCommandAction
    ) -> some View {
        CardRow(
            title: actionInProgress == action ? progressTitle(for: action) : title,
            leadingIcon: icon,
            leadingIconColor: color,
            role: action == .remove ? .destructive : nil,
            action: actionInProgress == nil && runningAction == nil ? { requestAction(action) } : nil,
            accessory: {
                if actionInProgress == action {
                    ProgressView().controlSize(.small)
                }
            }
        )
    }

    /// Stop, restart and remove require confirmation; start and resume run at once.
    private func requestAction(_ action: DockerCommandAction) {
        let container = current.container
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
            action: action, container: current.container.ownedName, server: serverName)
    }

    private var serverName: String {
        viewModel.servers.first(where: { $0.id == serverID })?.displayName ?? viewModel.hostConfig.displayName
    }

    private func progressTitle(for action: DockerCommandAction) -> String {
        switch action {
        case .start:
            return "Starting…"
        case .stop:
            return "Stopping…"
        case .restart:
            return "Restarting…"
        case .unpause:
            return "Resuming…"
        case .remove:
            return "Removing…"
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
            if action == .remove { dismiss() }
        case .failure(let message), .sudoRefused(_, let message):
            actionFailure = ActionFailure(title: "Container action failed", message: message)
        case .unknown(let message):
            actionFailure = ActionFailure(title: "Container action: outcome unknown", message: message)
        }
        if case .success = result, action != .remove {
            // Show the refreshed state; if the list does not show the change yet, look once more.
            lastSucceededAction = action
            if verification(of: current.container) != .confirmed {
                try? await Task.sleep(for: .seconds(2))
                await viewModel.refreshDockerNow()
            }
        }
        await loadActivity()
    }

    /// The dialog for an action that a tap runs at once, when it comes from a Shortcut.
    private func shortcutConfirmation(for container: DockerContainer) -> ActionConfirmation? {
        shortcutActionConfirmation.map {
            ActionConfirmationPolicy.shortcut(
                action: $0.displayName, target: container.ownedName, server: serverName)
        }
    }

    private var actionFailureTitle: String { actionFailure?.title ?? "Container action failed" }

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
        let result = await viewModel.fetchDockerTimeline(containerID: initialContainer.id, window: window)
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
        guard current.container.isMeant(by: pending.containerID) else { return }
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

/// What the alert says after an action that did not end with an answer of success.
private struct ActionFailure {
    let title: String
    let message: String
}

private struct DestructiveDockerAction: Identifiable {
    let id = UUID()
    let confirmation: ActionConfirmation
    let action: DockerCommandAction
    /// The server and container the confirmation named; they travel with it to the action (issue #37).
    let serverID: UUID
    let containerID: String
}
