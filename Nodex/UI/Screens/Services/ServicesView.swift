//
//  ServicesView.swift
//  Nodex
//

import NodexCore
import SwiftUI

struct ServicesView: View {
    @Environment(AppViewModel.self) private var viewModel
    /// One per view: with two windows, closing one must not stop the poll of the other.
    @State private var pollOwner = UUID().uuidString
    @State private var filter: Filter = .running
    /// Set once the person picks a filter, or once failures have opened the failed filter, so polls never override it.
    @State private var filterIsSettled = false
    @State private var searchText = ""
    @State private var isRefreshing = false
    @State private var selectedServiceID: String?
    @State private var derivationMemo = InputMemo<DerivationInput, ServiceListDerivation<ServiceInfo>>()

    enum Filter: String, CaseIterable, Identifiable {
        case all, running, failed
        var id: String { rawValue }
    }

    /// What the list derivation depends on. Equal input reuses the last rows and counts.
    private struct DerivationInput: Equatable {
        var services: [ServiceInfo]
        var filter: Filter
        var search: String
    }

    /// Filtered rows and counts, computed once per change of services, filter or search text rather than
    /// once per reader in every body pass (issue #63).
    private var derived: ServiceListDerivation<ServiceInfo> {
        derivationMemo.value(
            for: DerivationInput(services: viewModel.services, filter: filter, search: searchText)
        ) { input in
            ServiceListPolicy.derive(
                input.services,
                filter: {
                    switch input.filter {
                    case .all: .all
                    case .running: .running
                    case .failed: .failed
                    }
                }(),
                search: input.search,
                isRunning: { $0.state == .running },
                isFailed: { $0.state == .failed },
                matches: { $0.name.localizedStandardContains($1) || $0.description.localizedStandardContains($1) })
        }
    }

    var filteredServices: [ServiceInfo] { derived.rows }

    private var selectedService: ServiceInfo? {
        guard let selectedServiceID else { return nil }
        return viewModel.services.first(where: { $0.id == selectedServiceID })
    }

    var body: some View {
        List {
            filterControls
            servicesHero
            sudoSuggestionBanner
            connectionBanner
            errorBanner
            serviceList
        }
        .listStyle(.insetGrouped)
        .animation(DS.springSnappy, value: filter)
        .animation(DS.springSnappy, value: viewModel.connectionState)
        .monitoringTitle("Services")
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search services")
        .task {
            if viewModel.services.isEmpty && !isRefreshing {
                await refresh()
            }
            openFailedFilterIfNeeded()
            consumePendingServiceRoute()
        }
        .onAppear { viewModel.requestServicesPolling(owner: pollOwner) }
        .onDisappear { viewModel.releaseServicesPolling(owner: pollOwner) }
        .onChange(of: viewModel.services) { _, _ in
            consumePendingServiceRoute()
            openFailedFilterIfNeeded()
        }
        .onChange(of: viewModel.pendingServiceRoute) { _, _ in
            consumePendingServiceRoute()
        }
        .navigationDestination(for: ServiceDetailRoute.self) { route in
            if let service = viewModel.services.first(where: { $0.id == route.serviceID }) {
                ServiceDetailView(service: service)
            }
        }
        .navigationDestination(
            isPresented: Binding(
                get: { selectedService != nil },
                set: { if !$0 { selectedServiceID = nil } }
            )
        ) {
            if let service = selectedService {
                // A Shortcut can point an open detail at another unit, which must not inherit this one's reads.
                ServiceDetailView(service: service)
                    .id(service.id)
            }
        }
        .hapticRefreshable { await refresh() }
    }

    // MARK: - Sudo Suggestion Banner

    @ViewBuilder
    private var sudoSuggestionBanner: some View {
        if viewModel.connectionState == .connected
            && !viewModel.hasSudoAccess
            && viewModel.hostConfig.username.lowercased() != "root"
        {
            SudoSuggestionBanner(limitedMeasurements: viewModel.capabilityGuidance.restrictedMeasurements) {
                viewModel.openSelectedServerSettings()
            }
        }
    }

    // MARK: - Title Row

    private var servicesHero: some View {
        Card {
            LabeledContent {
                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(viewModel.services.count) total, \(runningCount) running")
                        .monospacedDigit()
                        .foregroundStyle(DS.textSecondary)
                    if failedCount > 0 {
                        // The failure count is the way to the failed units.
                        Button("\(failedCount) failed") {
                            filter = .failed
                            filterIsSettled = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(DS.destructive)
                    } else {
                        Text("0 failed")
                            .monospacedDigit()
                            .foregroundStyle(DS.textSecondary)
                    }
                    if let listed = viewModel.lastServicesListed {
                        Text("Listed \(listed, style: .relative) ago")
                            .font(DS.captionWeakFont)
                            .foregroundStyle(DS.textTertiary)
                    }
                }
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: viewModel.services.count)
                .animation(DS.valueChange, value: runningCount)
                .animation(DS.valueChange, value: failedCount)
            } label: {
                // The clock ages the chip even when no new listing arrives to redraw it.
                TimelineView(.periodic(from: .now, by: 5)) { context in
                    DSChip(
                        text: serviceStatusChipText(now: context.date),
                        style: serviceStatusChipStyle(now: context.date),
                        icon: serviceStatusChipIcon(now: context.date)
                    )
                }
            }
        }
    }

    // MARK: - Filter

    private var filterControls: some View {
        AppSegmentedControl(selection: Binding(
            get: { filter },
            set: { filter = $0; filterIsSettled = true }
        ), options: Filter.allCases) { option in
            option.rawValue.capitalized
        }
        .plainListRow()
    }

    // MARK: - Error Banner

    @ViewBuilder
    private var errorBanner: some View {
        if let error = viewModel.servicesError {
            Card {
                LabeledContent {
                    if isRefreshing {
                        ProgressView()
                    } else {
                        Button("Retry") {
                            Task { await refresh() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(error)
                            if let listed = viewModel.lastServicesListed {
                                Text("Showing the listing from \(listed, style: .relative) ago.")
                                    .font(DS.captionWeakFont)
                                    .foregroundStyle(DS.textTertiary)
                            }
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(DS.warning)
                    }
                }
            }
        }
    }

    // MARK: - Service List

    @ViewBuilder
    private var serviceList: some View {
        if filteredServices.isEmpty {
            emptyStateView
        } else {
            Card {
                ForEach(filteredServices) { service in
                    NavigationLink(value: ServiceDetailRoute(serviceID: service.id)) {
                        ServiceRow(service: service)
                    }
                }
            }
        }
    }

    // MARK: - Connection Banner

    @ViewBuilder
    private var connectionBanner: some View {
        Group {
            if case .error(let message) = viewModel.connectionState {
                Card {
                    CardRow(
                        title: "Connection Error",
                        subtitle: message,
                        leadingIcon: "exclamationmark.triangle.fill",
                        accessory: {
                            if viewModel.isReconnecting {
                                ProgressView().controlSize(.small)
                            } else {
                                Button("Retry") {
                                    Task { [serverID = viewModel.hostConfig.id] in await viewModel.retryConnection(serverID: serverID) }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                    )
                }
            } else if viewModel.connectionState == .disconnected {
                Card {
                    CardRow(
                        title: "Not connected",
                        leadingIcon: "wifi.slash",
                        accessory: {
                            Button("Connect") {
                                Task { [serverID = viewModel.hostConfig.id] in await viewModel.connect(releasingHoldFor: serverID) }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    )
                }
            }
        }
    }

    // MARK: - Empty State

    @ViewBuilder
    private var emptyStateView: some View {
        if viewModel.connectionState == .disconnected {
            Card {
                servicesEmptyContent(
                    icon: "wifi.slash",
                    title: "Not Connected",
                    subtitle: "Connect to a server to view services"
                )
            }
        } else {
            let content = ServicesListingPolicy.content(
                isConnecting: viewModel.connectionState == .connecting || isRefreshing,
                hasListedSuccessfully: viewModel.lastServicesListed != nil,
                hasFailure: viewModel.servicesError != nil,
                totalCount: viewModel.services.count,
                filteredCount: filteredServices.count,
                searchIsActive: !searchText.isEmpty
            )
            Card {
                switch content {
                case .pendingFirstListing, .rows:
                    servicesEmptyContent(icon: "bolt.horizontal", title: "Loading services…", subtitle: "Waiting for the first listing")
                case .fetchFailed:
                    servicesEmptyContent(icon: "exclamationmark.triangle", title: "Could not list services", subtitle: "Use Retry above to try again")
                case .emptyServer:
                    servicesEmptyContent(icon: "gearshape.2", title: "No services", subtitle: "This server reported no systemd services")
                case .noSearchMatches:
                    servicesEmptyContent(icon: "magnifyingglass", title: "No matches", subtitle: "No services match \"\(searchText)\"")
                case .emptyFilter:
                    servicesEmptyContent(icon: "gearshape.2", title: "No services", subtitle: emptySubtitle)
                }
            }
        }
    }

    private var emptySubtitle: String {
        switch filter {
        case .running: return "No running services found"
        case .failed:  return "No failed services found"
        case .all:     return "No services available"
        }
    }

    /// The first listing that contains failures opens the failed filter, unless a filter was already chosen.
    private func openFailedFilterIfNeeded() {
        guard !filterIsSettled, viewModel.lastServicesListed != nil else { return }
        filterIsSettled = true
        if failedCount > 0 { filter = .failed }
    }

    private var runningCount: Int {
        derived.running
    }

    private var failedCount: Int {
        derived.failed
    }

    private func serviceStatusChipText(now: Date) -> String {
        switch viewModel.connectionState {
        case .connected:
            let freshness = viewModel.servicesFreshnessPresentation(now: now)
            switch freshness.state {
            case .unavailable:
                return "Syncing"
            case .live:
                return failedCount > 0 ? "Needs attention" : freshness.title
            case .delayed, .stale:
                return freshness.title
            }
        case .connecting:
            return "Connecting"
        case .disconnected:
            return "Offline"
        case .error:
            return "Error"
        }
    }

    private func serviceStatusChipStyle(now: Date) -> DSChipStyle {
        switch viewModel.connectionState {
        case .connected:
            let freshness = viewModel.servicesFreshnessPresentation(now: now)
            switch freshness.state {
            case .unavailable:
                return .statusWarning
            case .live:
                return failedCount > 0 ? .statusDanger : .statusSuccess
            case .delayed:
                return .statusWarning
            case .stale:
                return .statusDanger
            }
        case .connecting:
            return .statusWarning
        case .disconnected, .error:
            return .statusNeutral
        }
    }

    private func serviceStatusChipIcon(now: Date) -> String? {
        switch viewModel.connectionState {
        case .connected:
            let freshness = viewModel.servicesFreshnessPresentation(now: now)
            switch freshness.state {
            case .unavailable:
                return "clock.badge.questionmark"
            case .live:
                return failedCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
            case .delayed:
                return "clock.badge.exclamationmark"
            case .stale:
                return "exclamationmark.triangle.fill"
            }
        case .connecting:
            return "bolt.horizontal"
        case .disconnected:
            return "wifi.slash"
        case .error:
            return "xmark.circle.fill"
        }
    }

    private func servicesEmptyContent(icon: String, title: String, subtitle: String) -> some View {
        EmptyStateCard(icon: icon, title: title, subtitle: subtitle)
    }

    // MARK: - Helpers

    @MainActor
    private func refresh() async {
        isRefreshing = true
        await viewModel.refreshServices()
        isRefreshing = false
    }

    private func consumePendingServiceRoute() {
        guard let pending = viewModel.pendingServiceRoute else { return }
        guard IntentRouteArming.isCurrent(routeServerID: pending.serverID, selected: viewModel.selectedServerID) else { return }
        guard let service = viewModel.services.first(where: {
            $0.id == pending.serviceID || $0.name == pending.serviceID
        }) else { return }
        selectedServiceID = service.id
        if pending.actionIdentifier == nil {
            viewModel.pendingServiceRoute = nil
        }
    }
}

/// A pushed service detail, resolved from the live service list on every update.
private struct ServiceDetailRoute: Hashable {
    let serviceID: String
}

private struct ServiceActionLogEntry: Identifiable {
    enum Status {
        case running
        case success
        case failure
    }

    let id: UUID
    let action: ServiceAction
    let command: String
    let startedAt: Date
    var status: Status
    var output: String?
    var finishedAt: Date?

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
        }
    }
}

private struct ServiceRow: View {
    let service: ServiceInfo

    var body: some View {
        CardRow(
            title: service.name,
            subtitle: service.description,
            accessory: {
                statusChip
            }
        )
    }

    private var statusChip: some View {
        let (text, style) = statusStyle(service.state)
        return DSChip(text: text, style: style)
    }

    private func statusStyle(_ status: ServiceState) -> (String, DSChipStyle) {
        switch status {
        case .running:
            return ("Running", .tagAccent)
        case .failed:
            return ("Failed", .statusDanger)
        case .stopped:
            return ("Stopped", .statusNeutral)
        case .other(let state):
            let lower = state.lowercased()
            if lower.contains("activat") || lower.contains("deactivat") {
                return (state.capitalized, .statusWarning)
            }
            return (state.capitalized, .statusNeutral)
        }
    }
}

private struct PendingServiceConfirmation {
    let action: ServiceAction
    let confirmation: ActionConfirmation
    /// The server that was active when the confirmation was created; the command runs only there.
    let serverID: UUID
}

private struct ServiceDetailView: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.scenePhase) private var scenePhase
    let service: ServiceInfo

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
    @State private var sudoPassword = ""
    @State private var selectedAction: ServiceAction?
    @State private var shortcutActionConfirmation: ServiceAction?
    /// The server active when the Shortcut confirmation was created, and when the sudo prompt was opened.
    @State private var shortcutConfirmationServerID: UUID?
    @State private var passwordPromptServerID: UUID?
    @State private var pendingActionConfirmation: PendingServiceConfirmation?
    @State private var isPerformingAction = false
    @State private var actionHistory: [ServiceActionLogEntry] = []
    @State private var timelineSelection = ActivitySelection()
    @State private var timelineModel = ActivityTimelineModel()
    private let maxActionHistory = 12

    var body: some View {
        ScreenScaffold {
            statusSection
            // Actions come before the facts and the timeline, whose length grows with a failing service.
            quickActionsSection
            commandOutputSection
            detailFactsSection
            activityTimelineSection
        }
        .navigationTitle(service.name)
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
        .hapticRefreshable {
            await viewModel.refreshServices()
            await loadDetails()
        }
        // Every selection change (including a repeat refresh) reads its own frozen interval; the newest wins.
        .task(id: TimelineLoadKey(serviceID: service.id, selection: timelineSelection)) {
            await loadTimeline()
        }
        // A repeated Shortcut for a detail that is already open sets a new route: arm it again.
        .onChange(of: viewModel.pendingServiceRoute) { _, _ in
            armPendingShortcutActionIfNeeded()
        }
        .sheet(isPresented: $showPasswordPrompt) {
            PasswordPromptSheet(
                title: "Enter Sudo Password",
                message: "Enter your sudo password to \(selectedAction?.rawValue ?? "perform this action") on \(service.name).",
                confirmTitle: "Execute",
                password: $sudoPassword,
                onConfirm: { password in
                    sudoPassword = password
                    if let action = selectedAction, let serverID = passwordPromptServerID {
                        performAction(action, expectedServerID: serverID, sudoPassword: password)
                    }
                },
                onCancel: {
                    selectedAction = nil
                }
            )
            .presentationDetents([.medium])
        }
        .confirmationDialog(
            shortcutActionConfirmationTitle,
            isPresented: Binding(
                get: { shortcutActionConfirmation != nil },
                set: { if !$0 { shortcutActionConfirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let action = shortcutActionConfirmation, let serverID = shortcutConfirmationServerID {
                Button(action.displayName) {
                    shortcutActionConfirmation = nil
                    beginAction(action, serverID: serverID)
                }
            }
            Button("Cancel", role: .cancel) {
                shortcutActionConfirmation = nil
            }
        } message: {
            Text(shortcutActionConfirmationMessage)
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
            serviceID: service.id,
            isSceneActive: scenePhase == .active,
            isConnected: viewModel.connectionState == .connected)
    }

    private var statusSection: some View {
        Card(title: "Status") {
            CardRow(title: "Name", value: service.name)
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
                detailRow("Exit", value: execStatusSummary)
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
            case .empty:
                CardRow(
                    title: "No activity in this period",
                    subtitle: timelineSummary(shown.shownWindow),
                    leadingIcon: "clock.arrow.circlepath",
                    leadingIconColor: DS.textSecondary
                )
            default:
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

    private func timelineFooter(_ shown: ActivityTimelineModel.Presentation) -> String {
        timelineSummary(shown.shownWindow ?? shown.requestedWindow ?? timelineSelection.window(now: Date()))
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

    private var quickActionsGrid: some View {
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
        .disabled(isPerformingAction || viewModel.connectionState != .connected)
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
                actionStatusIndicator(entry.status)
                    .animation(DS.springSnappy, value: entry.status)
            }
            Text(entry.command)
                .font(DS.codeEmphasisFont)
                .foregroundStyle(DS.textSecondary)
                .lineLimit(2)
                .truncationMode(.middle)
            Text(entry.outputText)
                .font(DS.codeFont)
                .foregroundStyle(statusColor(entry.status))
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(DS.microFade, value: entry.status)
        }
    }

    @ViewBuilder
    private func actionStatusIndicator(_ status: ServiceActionLogEntry.Status) -> some View {
        switch status {
        case .running:
            ProgressView()
                .controlSize(.small)
        case .success:
            DSChip(text: "Success", style: .statusSuccess)
        case .failure:
            DSChip(text: "Failed", style: .statusDanger)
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
        }
    }

    private var recordedEvidence: [ActionTranscriptEntry] {
        viewModel.recentActionTranscripts(for: service.name, serverID: viewModel.hostConfig.id)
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
                DSChip(
                    text: entry.outcome == .success ? "Recorded" : "Recorded Fail",
                    style: entry.outcome == .success ? .statusSuccess : .statusDanger
                )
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
    
    /// Stop and disable only ask here; every other action starts at once. The Shortcut route uses the same gate.
    private func handleActionTap(_ action: ServiceAction) {
        let serverID = viewModel.hostConfig.id  // captured now, not when the user confirms
        switch serviceRoute(for: action) {
        case .confirm(let confirmation):
            pendingActionConfirmation = PendingServiceConfirmation(action: action, confirmation: confirmation, serverID: serverID)
        case .run:
            beginAction(action, serverID: serverID)
        }
    }

    private func serviceRoute(for action: ServiceAction) -> ActionConfirmationPolicy.Route {
        ActionConfirmationPolicy.serviceRoute(
            action: action.rawValue, service: service.name,
            server: viewModel.hostConfig.displayName)
    }

    /// Runs the action; reached only from a one-tap action or after a confirmation.
    private func beginAction(_ action: ServiceAction, serverID: UUID) {
        viewModel.triggerHaptic(.selection)
        selectedAction = action
        passwordPromptServerID = serverID

        if action.requiresSudo {
            Task {
                if let saved = await viewModel.getSudoPassword() {
                    performAction(action, expectedServerID: serverID, sudoPassword: saved, allowPromptOnFailure: true)
                } else {
                    await MainActor.run {
                        showPasswordPrompt = true
                    }
                }
            }
        } else {
            performAction(action, expectedServerID: serverID, sudoPassword: nil)
        }
    }

    private func performAction(
        _ action: ServiceAction,
        expectedServerID: UUID,
        sudoPassword: String?,
        allowPromptOnFailure: Bool = false
    ) {
        isPerformingAction = true
        let entryID = appendActionHistory(for: action, sudoPassword: sudoPassword)
        if !viewModel.isDemoMode { NodexTelemetry.recordServiceAction(action) }

        Task {
            let result = await viewModel.manageService(
                service.name,
                action: action,
                expectedServerID: expectedServerID,
                sudoPassword: sudoPassword
            )
            
            await MainActor.run {
                var shouldClearSelection = true
                finalizeActionHistory(entryID, result: result)
                switch result {
                case .success:
                    shouldClearSelection = true
                case .failure(let error):
                    let shouldPrompt = allowPromptOnFailure && shouldPromptForSudo(error)
                    if shouldPrompt {
                        self.sudoPassword = ""
                        showPasswordPrompt = true
                        selectedAction = action
                        shouldClearSelection = false
                    } else {
                        shouldClearSelection = true
                    }
                }
                isPerformingAction = false
                self.sudoPassword = ""
                if shouldClearSelection {
                    selectedAction = nil
                }
            }
            // Re-read the row and the detail so both describe the state after the action.
            if action.refreshesServices {
                await viewModel.refreshServices()
                await loadDetails()
            }
            await loadTimeline()
        }
    }

    private var shortcutActionConfirmationTitle: String {
        guard let action = shortcutActionConfirmation else { return "Run Shortcut Action" }
        return "Run \(action.displayName)?"
    }

    private var shortcutActionConfirmationMessage: String {
        guard let action = shortcutActionConfirmation else { return "" }
        return "Shortcut opened Nodex. Run \(action.displayName.lowercased()) on \(service.name) now?"
    }

    /// The detail read while it is the newest one. Once a later listing is newer (a reload failed or is still
    /// due), this is nil and the status chips show the list row instead.
    private var effectiveDetails: SystemdServiceDetails? {
        guard let detailsReadAt else { return nil }
        if let listed = viewModel.lastServicesListed, listed > detailsReadAt { return nil }
        return details
    }

    /// When the state in the status chips was read.
    private var stateReadAt: Date? {
        effectiveDetails == nil ? viewModel.lastServicesListed : detailsReadAt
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

    private var execStatusSummary: String? {
        guard let details else { return nil }
        if let code = details.execMainCode, let status = details.execMainStatus {
            return "\(code) (\(status))"
        }
        if let status = details.execMainStatus {
            return String(status)
        }
        return details.execMainCode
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
        detailsRequest += 1
        let request = detailsRequest
        isLoadingDetails = true
        defer { if request == detailsRequest { isLoadingDetails = false } }
        do {
            let read = try await viewModel.fetchServiceDetails(serviceName: service.name)
            guard request == detailsRequest else { return }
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
            let interval = ServicesListingPolicy.expectedInterval(
                serverPollInterval: viewModel.hostConfig.pollIntervalSeconds)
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
        guard let pending = viewModel.pendingServiceRoute else { return }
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
            shortcutConfirmationServerID = viewModel.hostConfig.id
        }
    }

    private func appendActionHistory(for action: ServiceAction, sudoPassword: String?) -> UUID {
        let command = action.command(for: service.name)
        let displayCommand =
            (action.requiresSudo && (sudoPassword?.isEmpty == false)) ? "sudo \(command)" : command
        let entry = ServiceActionLogEntry(
            id: UUID(),
            action: action,
            command: displayCommand,
            startedAt: Date(),
            status: .running,
            output: nil,
            finishedAt: nil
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
        case .failure(let error):
            status = .failure
            message = error
        }
        actionHistory[index].status = status
        actionHistory[index].output = message.trimmingCharacters(in: .whitespacesAndNewlines)
        actionHistory[index].finishedAt = Date()
    }

    private func shouldPromptForSudo(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("sudo")
            || lower.contains("permission")
            || lower.contains("password")
            || lower.contains("authentication")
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
