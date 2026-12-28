import NodexCore
import SwiftUI

private struct ServiceActionLogEntry: Identifiable {
    enum Status {
        case running
        case success
        case failure
        /// Sent, but the answer was lost: it may have worked.
        case unknown
    }

    let id: UUID
    let action: ServiceAction
    let command: String
    let startedAt: Date
    var status: Status
    var output: String?

    /// The check worked, and its output is the answer: "failed" there must not stand in green.
    var isStatusAnswer: Bool { action == .status && status == .success }

    var outputText: String {
        if let output, !output.isEmpty {
            return output
        }
        switch status {
        case .running:
            return "Running..."
        case .success:
            return "Done"
        case .failure:
            return "Failed"
        case .unknown:
            return "Outcome unknown"
        }
    }
}

private struct PendingServiceConfirmation {
    let action: ServiceAction
    let confirmation: ActionConfirmation
    /// The server that was active when the confirmation was created; the command runs only there.
    let serverID: UUID
}

struct ServiceDetailView: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    /// The row the detail was opened from. What is shown comes from the live list; this is the identity.
    let openedService: ServiceInfo
    /// The server the detail was opened for. Every read and action stays bound to it, because the next server
    /// can have a unit of the same name.
    let serverID: UUID

    /// The last listed row and the time of that listing, for a unit that has left the list.
    @State private var lastListedRow: ServiceInfo?
    @State private var lastListedAt: Date?
    @State private var details: SystemdServiceDetails?
    /// When `details` were read. A failed reload keeps both, so the age shown stays true.
    @State private var detailsReadAt: Date?
    @State private var detailsError: String?
    @State private var isLoadingDetails = false
    /// The newest details read; an older one that finishes later is dropped.
    @State private var detailsRequest = 0
    /// One owner per open detail, so closing one never stops the services poll of another.
    @State private var servicesPollOwner = "serviceDetail-\(UUID().uuidString)"
    @State private var showPasswordPrompt = false
    @State private var selectedAction: ServiceAction?
    @State private var shortcutActionConfirmation: ServiceAction?
    /// The server active when the Shortcut confirmation was created, and when the sudo prompt was opened.
    @State private var shortcutConfirmationServerID: UUID?
    @State private var passwordPromptServerID: UUID?
    /// Why the sheet asks although a password was saved or entered before.
    @State private var passwordPromptNotice: String?
    @State private var pendingActionConfirmation: PendingServiceConfirmation?
    @State private var isPerformingAction = false
    @State private var actionHistory: [ServiceActionLogEntry] = []
    @State private var timelineSelection = ActivitySelection()
    @State private var timelineModel = ActivityTimelineModel()
    private let maxActionHistory = 12

    init(service: ServiceInfo, serverID: UUID) {
        self.openedService = service
        self.serverID = serverID
    }

    private var isOnSelectedServer: Bool { viewModel.hostConfig.id == serverID }

    /// The row in the current list, or nil when the unit is not in it.
    private var listedService: ServiceInfo? {
        guard isOnSelectedServer else { return nil }
        return viewModel.services.first { $0.id == openedService.id }
    }

    private var service: ServiceInfo { listedService ?? lastListedRow ?? openedService }

    /// When the row in `service` was listed.
    private var rowListedAt: Date? {
        listedService == nil ? lastListedAt : viewModel.lastServicesListed
    }

    /// A listing was read and the unit is not in it. Without a listing nothing is known about that.
    private var hasLeftTheList: Bool {
        isOnSelectedServer && viewModel.hasServiceListing && listedService == nil
    }

    private var serverName: String {
        (viewModel.servers.first { $0.id == serverID } ?? viewModel.hostConfig).displayName
    }

    var body: some View {
        ScreenScaffold {
            if isOnSelectedServer {
                statusSection
                // Actions come before the facts and the timeline, whose length grows with a failing service.
                quickActionsSection
                Card(title: "Alerts") {
                    AlertRuleToggle(subject: .service(service.name), serverID: serverID)
                }
                commandOutputSection
                detailFactsSection
                activityTimelineSection
            } else {
                EmptyStateCard(
                    icon: "server.rack",
                    title: "Another server is selected",
                    subtitle: "This page belongs to \(serverName)."
                )
            }
        }
        .screenTitle(openedService.name, subtitle: serverName)
        .toolbarTitleDisplayMode(.inline)
        // The next server can have a unit of the same name, so the page closes instead of moving to it.
        .onChange(of: isOnSelectedServer, initial: true) { _, isSelected in
            guard !isSelected else { return }
            pendingActionConfirmation = nil
            shortcutActionConfirmation = nil
            showPasswordPrompt = false
            dismiss()
        }
        .onChange(of: viewModel.lastServicesListed, initial: true) { _, listedAt in
            guard let listedService else { return }
            lastListedRow = listedService
            lastListedAt = listedAt
        }
        // The list releases the services poll once this screen covers it, so the detail holds the poll itself.
        .onAppear { viewModel.requestServicesPolling(owner: servicesPollOwner) }
        .onDisappear { viewModel.releaseServicesPolling(owner: servicesPollOwner) }
        // Reads again when the app returns or the server reconnects, then on the services cadence.
        .task(id: detailRefreshKey) {
            guard scenePhase == .active else { return }
            // Offline there is nothing to read: what was read before stays, with its age.
            guard details == nil || viewModel.connectionState == .connected else { return }
            await loadDetails()
            armPendingShortcutActionIfNeeded()
            await reloadDetailsOnCadence()
        }
        .outcomeRefreshable {
            let list = await viewModel.refreshServices().refreshFeedback
            await loadDetails()
            return .combined([list, detailsError == nil ? .skipped : .failed])
        }
        // Every selection change (including a repeat refresh) reads its own frozen interval; the newest wins.
        .task(id: TimelineLoadKey(serviceID: openedService.id, selection: timelineSelection)) {
            await loadTimeline()
        }
        // A repeated Shortcut for a detail that is already open sets a new route: arm it again.
        .onChange(of: viewModel.pendingServiceRoute) { _, _ in
            armPendingShortcutActionIfNeeded()
        }
        .sheet(isPresented: $showPasswordPrompt) {
            PasswordPromptSheet(
                title: "Enter Sudo Password",
                message: passwordPromptMessage,
                confirmTitle: "Execute",
                onConfirm: { password in
                    if let action = selectedAction, let serverID = passwordPromptServerID {
                        performAction(action, expectedServerID: serverID, sudoPassword: password, passwordIsTyped: true)
                    }
                },
                onCancel: {
                    selectedAction = nil
                }
            )
            .presentationDetents([.medium])
        }
        .confirmationDialog(
            shortcutConfirmationTitle,
            isPresented: Binding(
                get: { shortcutActionConfirmation != nil },
                set: { if !$0 { shortcutActionConfirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let action = shortcutActionConfirmation, let serverID = shortcutConfirmationServerID {
                Button(shortcutConfirmation?.confirmLabel ?? action.displayName) {
                    shortcutActionConfirmation = nil
                    beginAction(action, serverID: serverID)
                }
            }
            Button("Cancel", role: .cancel) {
                shortcutActionConfirmation = nil
            }
        } message: {
            Text(shortcutConfirmation?.message ?? "")
        }
        .confirmationDialog(
            pendingActionConfirmation?.confirmation.title ?? "",
            isPresented: Binding(
                get: { pendingActionConfirmation != nil },
                set: { if !$0 { pendingActionConfirmation = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingActionConfirmation
        ) { pending in
            Button(pending.confirmation.confirmLabel, role: .destructive) {
                beginAction(pending.action, serverID: pending.serverID)
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(pending.confirmation.message)
        }
    }

    private var detailRefreshKey: DetailRefreshKey {
        DetailRefreshKey(
            serviceID: openedService.id,
            isSceneActive: scenePhase == .active,
            isConnected: viewModel.connectionState == .connected)
    }

    private var statusSection: some View {
        Card(title: "Status") {
            CardRow(title: "Name", value: service.name)
            if hasLeftTheList {
                CardRow(
                    title: "No longer listed",
                    subtitle: "The latest listing of this server does not hold this service. The last known state is shown.",
                    leadingIcon: "exclamationmark.triangle",
                    leadingIconColor: DS.warning
                )
            }
            CardRow(title: "Load", accessory: {
                DSChip(text: effectiveDetails?.loadState ?? service.loadState, style: stateChipStyle(effectiveDetails?.loadState ?? service.loadState))
            })
            CardRow(title: "Active", accessory: {
                DSChip(text: effectiveDetails?.activeState ?? service.activeState, style: stateChipStyle(effectiveDetails?.activeState ?? service.activeState))
            })
            CardRow(title: "Sub", accessory: {
                DSChip(text: effectiveDetails?.subState ?? service.subState, style: stateChipStyle(effectiveDetails?.subState ?? service.subState))
            })
            if let stateReadAt {
                CardRow(title: "Read at", accessory: {
                    Text("\(stateReadAt.formatted(date: .omitted, time: .standard)), \(stateReadAt, style: .relative) ago")
                        .font(DS.captionWeakFont)
                        .foregroundStyle(DS.textTertiary)
                })
            }
            CardRow(
                title: "Description",
                subtitle: effectiveDescription
            )
        }
    }

    private var detailFactsSection: some View {
        Card(title: "Unit Facts") {
            if isLoadingDetails && details == nil {
                LabeledContent("Loading systemd facts…") {
                    ProgressView()
                }
            } else if let details {
                if let detailsError, let detailsReadAt {
                    CardRow(
                        title: "Showing an earlier read",
                        subtitle: "These facts are from \(detailsReadAt.formatted(date: .abbreviated, time: .standard)). The latest read failed: \(detailsError)",
                        leadingIcon: "exclamationmark.triangle",
                        leadingIconColor: DS.warning
                    )
                }
                if detailIsPendingVerification {
                    CardRow(title: "Pending verification", subtitle: "The list shows \(service.activeState) (\(service.subState)); this detail was read earlier.")
                }
                detailRow("Unit File", value: details.unitFileState)
                detailRow("Result", value: details.result)
                detailRow("Main PID", value: details.mainPID.map(String.init))
                detailRow("Exit", value: details.exitSummary)
                detailRow("User", value: details.user)
                detailRow("Unit Path", value: details.fragmentPath, multiline: true)
                detailRow("Active Since", value: details.activeEnterTimestamp, multiline: true)
                detailRow("Last Start", value: details.execMainStartTimestamp, multiline: true)
                detailRow("Last Exit", value: details.execMainExitTimestamp, multiline: true)
            } else if let detailsError {
                EmptyStateCard(
                    icon: "exclamationmark.triangle.fill",
                    title: "Unit facts unavailable",
                    subtitle: detailsError
                )
            } else {
                EmptyStateCard(
                    icon: "wifi.slash",
                    title: "Unit facts not read",
                    subtitle: "They are read while the server is connected."
                )
            }
        }
    }

    private func stateChipStyle(_ state: String) -> DSChipStyle {
        switch state.lowercased() {
        case "loaded", "active", "running", "enabled": return .statusSuccess
        case "failed": return .statusDanger
        case "activating", "deactivating", "reloading": return .statusWarning
        default: return .statusNeutral
        }
    }
    
    private var quickActionsSection: some View {
        Card(title: "Quick Actions") {
            quickActionsGrid
        }
    }

    private var activityTimelineSection: some View {
        let shown = timelineModel.presentation
        return Card(title: "Activity Timeline", footer: timelineFooter(shown)) {
            timelineControls(isLoading: shown.status == .loading)
            switch shown.status {
            case .loading where shown.entries.isEmpty:
                LabeledContent("Loading activity…") { ProgressView() }
            case .interrupted where shown.entries.isEmpty:
                CardRow(
                    title: "Could not read activity",
                    subtitle: "The read for \(timelineSummary(shown.requestedWindow)) did not finish. This is not an empty period.",
                    leadingIcon: "exclamationmark.triangle",
                    leadingIconColor: DS.warning
                )
            case .unreadable:
                journalAccessNotice
            case .empty:
                CardRow(
                    title: "No activity in this period",
                    subtitle: timelineSummary(shown.shownWindow),
                    leadingIcon: "clock.arrow.circlepath",
                    leadingIconColor: DS.textSecondary
                )
            default:
                if shown.logWasUnreadable { journalAccessNotice }
                if shown.isCachedAfterFailure {
                    CardRow(
                        title: "Showing an earlier read",
                        subtitle: "The latest read for \(timelineSummary(shown.requestedWindow)) failed. Entries are from \(timelineSummary(shown.shownWindow)).",
                        leadingIcon: "externaldrive.badge.exclamationmark",
                        leadingIconColor: DS.warning
                    )
                } else if shown.isShowingEarlierSelection {
                    CardRow(
                        title: "Updating",
                        subtitle: "Entries are from \(timelineSummary(shown.shownWindow)) until the new selection loads.",
                        leadingIcon: "arrow.triangle.2.circlepath",
                        leadingIconColor: DS.textSecondary
                    )
                }
                ForEach(shown.entries) { entry in
                    CardRow(
                        title: entry.title,
                        subtitle: entry.detail,
                        leadingIcon: timelineIcon(entry.kind),
                        leadingIconColor: timelineColor(entry.kind)
                    )
                }
            }
        }
    }

    /// The journal answered with a notice and no entry, as it does for an account that may not read it.
    @ViewBuilder
    private var journalAccessNotice: some View {
        CardRow(
            title: "The journal could not be read",
            subtitle: "The server returned a notice and no entries. This account may not be allowed to read the system journal, so this is not a quiet period.",
            leadingIcon: "exclamationmark.triangle",
            leadingIconColor: DS.warning
        )
        NavigationLink {
            AlertsView()
        } label: {
            Label("Journal Access in Alerts", systemImage: "doc.text")
        }
    }

    private func timelineFooter(_ shown: ActivityTimelineModel.Presentation) -> String {
        let summary = timelineSummary(shown.shownWindow ?? shown.requestedWindow ?? timelineSelection.window(now: Date()))
        return shown.isCut ? "\(summary). \(ActivityTimelineContent.cutNotice)" : summary
    }

    @ViewBuilder
    private func timelineControls(isLoading: Bool) -> some View {
        HStack(spacing: AppSpacing.s) {
            Button("Older") {
                timelineSelection = timelineSelection.older(now: Date())
            }

            Button("Latest") {
                timelineSelection.end = nil
            }
            .disabled(timelineSelection.isLatest)

            Button("Newer") {
                timelineSelection = timelineSelection.newer(now: Date())
            }
            .disabled(timelineSelection.isLatest)

            Spacer()

            if isLoading {
                ProgressView()
            } else {
                Button {
                    timelineSelection = timelineSelection.reloaded()
                } label: {
                    Label("Refresh service timeline", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)

        Stepper(
            "Window \(timelineSelection.minutes) minutes",
            value: $timelineSelection.minutes,
            in: ActivitySelection.minuteRange,
            step: ActivitySelection.minuteStep
        )
            .contentTransition(.numericText())
            .animation(DS.valueChange, value: timelineSelection.minutes)
    }

    private var commandOutputSection: some View {
        Card(title: "Command Output") {
            if actionHistory.isEmpty && recordedEvidence.isEmpty {
                EmptyStateCard(
                    icon: "terminal",
                    title: "No commands yet",
                    subtitle: "Run a quick action to see the command output here."
                )
            } else {
                ForEach(actionHistory) { entry in
                    actionHistoryRow(entry)
                }
                ForEach(recordedEvidence) { entry in
                    recordedEvidenceRow(entry)
                }
            }
        }
    }

    /// The action that waits for its outcome on this server, also one that was sent before this page opened.
    private var runningAction: RunningAction? { viewModel.runningActions.action(on: serverID) }

    @ViewBuilder
    private var quickActionsGrid: some View {
        if let runningAction { RunningActionRow(running: runningAction) }
        ForEach([ServiceAction.start, .stop, .restart, .enable, .disable, .status], id: \.self) { action in
            actionButton(for: action)
        }
    }

    private func actionButton(for action: ServiceAction) -> some View {
        Button(role: action.isDestructive ? .destructive : nil) {
            handleActionTap(action)
        } label: {
            LabeledContent {
                if isPerformingAction && selectedAction == action {
                    ProgressView()
                }
            } label: {
                Label(action.displayName, systemImage: action.icon)
            }
        }
        .disabled(
            isPerformingAction || (runningAction != nil && action != .status) || viewModel.connectionState != .connected)
    }
    
    private func actionHistoryRow(_ entry: ServiceActionLogEntry) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack(spacing: AppSpacing.s) {
                Text(entry.action.displayName)
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.textPrimary)
                Text(entry.startedAt.formatted(date: .omitted, time: .shortened))
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textTertiary)
                Spacer()
                actionStatusIndicator(entry)
                    .animation(DS.springSnappy, value: entry.status)
            }
            Text(entry.command)
                .font(DS.codeEmphasisFont)
                .foregroundStyle(DS.textSecondary)
                .lineLimit(2)
                .truncationMode(.middle)
            Text(entry.outputText)
                .font(DS.codeFont)
                .foregroundStyle(entry.isStatusAnswer ? DS.textSecondary : statusColor(entry.status))
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(DS.microFade, value: entry.status)
        }
    }

    @ViewBuilder
    private func actionStatusIndicator(_ entry: ServiceActionLogEntry) -> some View {
        switch entry.status {
        case .running:
            ProgressView()
                .controlSize(.small)
        case .success:
            DSChip(
                text: entry.isStatusAnswer ? "Checked" : "Success",
                style: entry.isStatusAnswer ? .statusNeutral : .statusSuccess)
        case .failure:
            DSChip(text: "Failed", style: .statusDanger)
        case .unknown:
            DSChip(text: "Outcome unknown", style: .statusWarning)
        }
    }

    private func statusColor(_ status: ServiceActionLogEntry.Status) -> Color {
        switch status {
        case .running:
            return DS.textSecondary
        case .success:
            return DS.success
        case .failure:
            return DS.destructive
        case .unknown:
            return DS.textSecondary
        }
    }

    private var recordedEvidence: [ActionTranscriptEntry] {
        viewModel.recentActionTranscripts(for: service.name, serverID: serverID)
    }

    private func recordedEvidenceRow(_ entry: ActionTranscriptEntry) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack(spacing: AppSpacing.s) {
                Text(entry.feature.replacingOccurrences(of: "service.", with: "").capitalized)
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.textPrimary)
                Text(entry.timestamp.formatted(date: .omitted, time: .shortened))
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textTertiary)
                Spacer()
                recordedOutcomeChip(entry.outcome)
            }
            Text(entry.command)
                .font(DS.codeEmphasisFont)
                .foregroundStyle(DS.textSecondary)
                .lineLimit(2)
                .truncationMode(.middle)
            Text(entry.summary)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
            Text(entry.evidence)
                .font(DS.codeFont)
                .foregroundStyle(DS.textTertiary)
                .lineLimit(4)
            Text("\(entry.privilege) \(String(format: "%.2fs", entry.duration))")
                .font(DS.captionWeakFont)
                .foregroundStyle(DS.textTertiary)
        }
    }
    
    private func recordedOutcomeChip(_ outcome: ActionTranscriptOutcome) -> DSChip {
        switch outcome {
        case .success: return DSChip(text: "Recorded", style: .statusSuccess)
        case .failure: return DSChip(text: "Recorded Fail", style: .statusDanger)
        case .unknown: return DSChip(text: "Outcome unknown", style: .statusWarning)
        }
    }

    /// Stop, restart and disable only ask here; every other action starts at once. The Shortcut route uses the same
    /// gate.
    private func handleActionTap(_ action: ServiceAction) {
        // `serverID` is the server this page was opened for, never the one selected now.
        switch serviceRoute(for: action) {
        case .confirm(let confirmation):
            pendingActionConfirmation = PendingServiceConfirmation(action: action, confirmation: confirmation, serverID: serverID)
        case .run:
            beginAction(action, serverID: serverID)
        }
    }

    private func serviceRoute(for action: ServiceAction) -> ActionConfirmationPolicy.Route {
        ActionConfirmationPolicy.serviceRoute(
            action: action.rawValue, service: service.name, server: serverName)
    }

    /// Runs the action; reached only from a one-tap action or after a confirmation.
    private func beginAction(_ action: ServiceAction, serverID: UUID) {
        viewModel.triggerHaptic(.selection)
        selectedAction = action
        passwordPromptServerID = serverID

        if action.requiresSudo {
            Task {
                if let saved = await viewModel.getSudoPassword() {
                    performAction(action, expectedServerID: serverID, sudoPassword: saved, passwordIsTyped: false)
                } else {
                    let notice = await viewModel.sudoPromptNotice()
                    await MainActor.run {
                        passwordPromptNotice = notice
                        showPasswordPrompt = true
                    }
                }
            }
        } else {
            performAction(action, expectedServerID: serverID, sudoPassword: nil, passwordIsTyped: false)
        }
    }

    private func performAction(
        _ action: ServiceAction,
        expectedServerID: UUID,
        sudoPassword: String?,
        passwordIsTyped: Bool
    ) {
        isPerformingAction = true
        let entryID = appendActionHistory(for: action, sudoPassword: sudoPassword)
        if !viewModel.isDemoMode { NodexTelemetry.recordServiceAction(action) }

        Task {
            let result = await viewModel.manageService(
                service.name,
                action: action,
                expectedServerID: expectedServerID,
                sudoPassword: sudoPassword,
                passwordIsTyped: passwordIsTyped
            )
            // The sheet opens again only when another password can help; every other refusal stays a plain error.
            var asksForPassword = false
            var notice: String?
            if !passwordIsTyped, case .sudoRefused(let failure, _) = result,
                SudoPasswordPolicy.passwordCanHelp(failure)
            {
                asksForPassword = true
                notice = await viewModel.sudoPromptNotice(afterRejection: true)
            }
            finalizeActionHistory(entryID, result: result)
            isPerformingAction = false
            // The page closes when another server is selected, and its sheet must not open there.
            if asksForPassword, isOnSelectedServer {
                passwordPromptNotice = notice
                showPasswordPrompt = true
                selectedAction = action
            } else {
                selectedAction = nil
            }
            // Re-read the row and the detail so both describe the state after the action. The action outlives the page,
            // so each read first checks that its server is still the selected one.
            if action.refreshesServices {
                if isOnSelectedServer { await viewModel.refreshServices() }
                await loadDetails()
            }
            await loadTimeline()
        }
    }

    /// The dialog for an action that a tap runs at once, when it comes from a Shortcut.
    private var shortcutConfirmation: ActionConfirmation? {
        shortcutActionConfirmation.map {
            ActionConfirmationPolicy.shortcut(action: $0.displayName, target: service.name, server: serverName)
        }
    }

    private var shortcutConfirmationTitle: String { shortcutConfirmation?.title ?? "Run Shortcut Action" }

    private var passwordPromptMessage: String {
        let request = "Enter your sudo password to \(selectedAction?.rawValue ?? "perform this action") on \(service.name)."
        return [passwordPromptNotice, request].compactMap { $0 }.joined(separator: " ")
    }

    /// The detail read while it is the newest one. Once a later listing is newer (a reload failed or is still
    /// due), this is nil and the status chips show the list row instead.
    private var effectiveDetails: SystemdServiceDetails? {
        guard let detailsReadAt else { return nil }
        if let rowListedAt, rowListedAt > detailsReadAt { return nil }
        return details
    }

    /// When the state in the status chips was read.
    private var stateReadAt: Date? {
        effectiveDetails == nil ? rowListedAt : detailsReadAt
    }

    /// True while a newer listing disagrees with the detail facts, until a read catches up.
    private var detailIsPendingVerification: Bool {
        guard let details, effectiveDetails == nil else { return false }
        return !ServicesListingPolicy.detailAgreesWithRow(
            rowActiveState: service.activeState, rowSubState: service.subState,
            detailActiveState: details.activeState, detailSubState: details.subState
        )
    }

    private var effectiveDescription: String {
        let text = details?.description ?? service.description
        return text.isEmpty ? "—" : text
    }

    @ViewBuilder
    private func detailRow(_ title: String, value: String?, multiline: Bool = false) -> some View {
        if let value, !value.isEmpty {
            if multiline {
                CardRow(title: title, subtitle: value)
            } else {
                CardRow(title: title, value: value)
            }
        }
    }

    @MainActor
    private func loadDetails() async {
        // Without a connection no request reaches the server, so there is no failed read to report either.
        guard isOnSelectedServer, viewModel.connectionState == .connected else { return }
        detailsRequest += 1
        let request = detailsRequest
        isLoadingDetails = true
        defer { if request == detailsRequest { isLoadingDetails = false } }
        do {
            let read = try await viewModel.fetchServiceDetails(serviceName: service.name)
            guard request == detailsRequest, isOnSelectedServer else { return }
            details = read
            detailsReadAt = Date()
            detailsError = nil
        } catch {
            // A read cut short because the screen left or the app went inactive is not a failed one.
            guard request == detailsRequest, !Task.isCancelled else { return }
            detailsError = error.localizedDescription
        }
    }

    /// Reads the detail again at the services cadence until the screen leaves or the connection ends.
    @MainActor
    private func reloadDetailsOnCadence() async {
        while !Task.isCancelled {
            let interval = PollingCadencePolicy.servicesInterval(viewModel.pollingPolicyInput)
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled, viewModel.connectionState == .connected else { return }
            await loadDetails()
        }
    }

    private func timelineSummary(_ window: ActivityWindow?) -> String {
        guard let window else { return "the selected period" }
        let format = Date.FormatStyle(date: .abbreviated, time: .shortened)
        return "\(window.start.formatted(format)) to \(window.end.formatted(format))"
    }

    private func timelineIcon(_ kind: ContainerActivityTimelineKind) -> String {
        switch kind {
        case .action:
            return "bolt.fill"
        case .log:
            return "doc.text"
        case .event:
            return "clock.arrow.circlepath"
        }
    }

    private func timelineColor(_ kind: ContainerActivityTimelineKind) -> Color {
        switch kind {
        case .action:
            return DS.accentPrimary
        case .log:
            return DS.textSecondary
        case .event:
            return DS.warning
        }
    }

    private func loadTimeline() async {
        guard isOnSelectedServer else { return }
        let window = timelineSelection.window(now: Date())
        let request = timelineModel.begin(window: window)
        let outcome = await viewModel.fetchServiceTimeline(serviceName: service.name, window: window)
        // A cancelled task is a superseded selection: leave the shown result alone.
        guard !Task.isCancelled else {
            timelineModel.abandon(request)
            return
        }
        timelineModel.finish(request, outcome: outcome, now: Date())
    }

    @MainActor
    private func armPendingShortcutActionIfNeeded() {
        guard isOnSelectedServer, let pending = viewModel.pendingServiceRoute else { return }
        guard IntentRouteArming.isCurrent(routeServerID: pending.serverID, selected: viewModel.selectedServerID) else { return }
        guard pending.serviceID == service.id || pending.serviceID == service.name else { return }
        guard let actionIdentifier = pending.actionIdentifier,
              let action = ServiceAction(rawValue: actionIdentifier)
        else {
            return
        }
        viewModel.pendingServiceRoute = nil
        switch serviceRoute(for: action) {
        case .confirm:
            handleActionTap(action)  // the same confirmation gate as a tap
        case .run:
            shortcutActionConfirmation = action
            shortcutConfirmationServerID = serverID
        }
    }

    private func appendActionHistory(for action: ServiceAction, sudoPassword: String?) -> UUID {
        let command = try? action.command(for: service.name)
        let displayCommand = command.map {
            action.requiresSudo && sudoPassword?.isEmpty == false ? "sudo \($0)" : $0
        } ?? "No command for this name"
        let entry = ServiceActionLogEntry(
            id: UUID(),
            action: action,
            command: displayCommand,
            startedAt: Date(),
            status: .running,
            output: nil
        )
        actionHistory.insert(entry, at: 0)
        if actionHistory.count > maxActionHistory {
            actionHistory.removeLast(actionHistory.count - maxActionHistory)
        }
        return entry.id
    }

    private func finalizeActionHistory(_ id: UUID, result: QuickActionResult) {
        guard let index = actionHistory.firstIndex(where: { $0.id == id }) else { return }
        let status: ServiceActionLogEntry.Status
        let message: String
        switch result {
        case .success(let output):
            status = .success
            message = output
        case .failure(let error), .sudoRefused(_, let error):
            status = .failure
            message = error
        case .unknown(let error):
            status = .unknown
            message = error
        }
        actionHistory[index].status = status
        actionHistory[index].output = message.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Restarts the detail reads when the app returns to the foreground or the server reconnects.
private struct DetailRefreshKey: Hashable {
    let serviceID: String
    let isSceneActive: Bool
    let isConnected: Bool
}

/// Identifies one timeline read so the view's task restarts on any selection change.
private struct TimelineLoadKey: Hashable {
    let serviceID: String
    let selection: ActivitySelection
}
