//
//  ServicesView.swift
//  Nodex
//

import NodexCore
import SwiftUI

struct ServicesView: View {
    @Environment(AppViewModel.self) private var viewModel
    var onScroll: (CGFloat) -> Void = { _ in }
    @State private var filter: Filter = .running
    @State private var searchText = ""
    @State private var isRefreshing = false
    @State private var selectedServiceID: String?

    enum Filter: String, CaseIterable, Identifiable {
        case all, running, failed
        var id: String { rawValue }
    }

    var filteredServices: [ServiceInfo] {
        let base: [ServiceInfo]
        switch filter {
        case .all:
            base = viewModel.services
        case .running:
            base = viewModel.services.filter { $0.state == .running }
        case .failed:
            base = viewModel.services.filter { $0.state == .failed }
        }
        guard !searchText.isEmpty else { return base }
        return base.filter {
            $0.name.localizedStandardContains(searchText) ||
            $0.description.localizedStandardContains(searchText)
        }
    }

    private var selectedService: ServiceInfo? {
        guard let selectedServiceID else { return nil }
        return viewModel.services.first(where: { $0.id == selectedServiceID })
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: DS.sectionSpacing) {
                servicesHero
                sudoSuggestionBanner
                connectionBanner
                filterControls
                errorBanner
                serviceList
            }
            .contentColumn()
            .padding(.horizontal, DS.screenPadding)
            .padding(.top, DS.screenPadding)
            .padding(.bottom, DS.screenPadding)
        }
        .background(AppBackground().ignoresSafeArea())
        .task {
            if viewModel.services.isEmpty && !isRefreshing {
                await refresh()
            }
            consumePendingServiceRoute()
        }
        .coordinateSpace(name: "servicesScroll")
        .onScrollOffset(in: "servicesScroll", perform: onScroll)
        .onAppear { viewModel.startServicesPolling() }
        .onDisappear { viewModel.stopServicesPolling() }
        .onChange(of: viewModel.services) { _, _ in
            consumePendingServiceRoute()
        }
        .onChange(of: viewModel.pendingServiceRoute) { _, _ in
            consumePendingServiceRoute()
        }
        .navigationDestination(
            isPresented: Binding(
                get: { selectedService != nil },
                set: { if !$0 { selectedServiceID = nil } }
            )
        ) {
            if let service = selectedService {
                ServiceDetailView(service: service)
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
            SudoSuggestionBanner {
                viewModel.shouldNavigateToSettings = true
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    // MARK: - Title Row

    private var servicesHero: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            ScreenHeroHeader(
                title: "Services",
                subtitle: "Inspect systemd units, failures, and quick status."
            ) {
                DSChip(
                    text: serviceStatusChipText,
                    style: serviceStatusChipStyle,
                    icon: serviceStatusChipIcon
                )
            }

            Card {
                HStack(spacing: AppSpacing.s) {
                    Chip(text: "\(viewModel.services.count) total", color: DS.textSecondary)
                    Chip(text: "\(runningCount) running", color: DS.success)
                    Chip(text: "\(failedCount) failed", color: failedCount == 0 ? DS.textSecondary : DS.destructive)
                }
                .padding(DS.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(DS.valueChange, value: viewModel.services.count)
                .animation(DS.valueChange, value: runningCount)
                .animation(DS.valueChange, value: failedCount)
            }
        }
    }

    // MARK: - Filter

    private var filterControls: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            SearchField(placeholder: "Search services", text: $searchText)

            AppSegmentedControl(selection: $filter, options: Filter.allCases) { option in
                option.rawValue.capitalized
            }
        }
    }

    // MARK: - Error Banner

    @ViewBuilder
    private var errorBanner: some View {
        if let error = viewModel.servicesError {
            VStack(spacing: AppSpacing.s) {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.warning)
                    .multilineTextAlignment(.center)
                Button {
                    Task { await refresh() }
                } label: {
                    if isRefreshing {
                        ProgressView()
                    } else {
                        Text("Retry")
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(DS.cardPadding)
            .glassCard(padding: 0)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    // MARK: - Service List

    private var serviceList: some View {
        Group {
            if filteredServices.isEmpty {
                emptyStateView
            } else {
                Card {
                    VStack(spacing: 0) {
                        ForEach(filteredServices) { service in
                            Button {
                                selectedServiceID = service.id
                            } label: {
                                ServiceRow(service: service)
                            }
                            .buttonStyle(.plain)

                            if service.id != filteredServices.last?.id {
                                CardDivider()
                            }
                        }
                    }
                }
            }
        }
        .animation(DS.springSnappy, value: filter)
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
        .transition(.opacity.combined(with: .move(edge: .top)))
        .animation(DS.springSnappy, value: viewModel.connectionState)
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
        } else if viewModel.connectionState == .connecting {
            Card {
                servicesEmptyContent(
                    icon: "bolt.horizontal",
                    title: "Connecting…",
                    subtitle: "Hang tight while we connect"
                )
            }
        } else {
            Card {
                servicesEmptyContent(
                    icon: "gearshape.2",
                    title: "No services",
                    subtitle: emptySubtitle
                )
            }
        }
    }

    private var emptySubtitle: String {
        if !searchText.isEmpty {
            return "No services match \"\(searchText)\""
        }
        switch filter {
        case .running: return "No running services found"
        case .failed:  return "No failed services found"
        case .all:     return "No services available"
        }
    }

    private var runningCount: Int {
        viewModel.services.filter { $0.state == .running }.count
    }

    private var failedCount: Int {
        viewModel.services.filter { $0.state == .failed }.count
    }

    private var serviceStatusChipText: String {
        switch viewModel.connectionState {
        case .connected:
            let freshness = viewModel.servicesFreshnessPresentation()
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

    private var serviceStatusChipStyle: DSChipStyle {
        switch viewModel.connectionState {
        case .connected:
            let freshness = viewModel.servicesFreshnessPresentation()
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

    private var serviceStatusChipIcon: String? {
        switch viewModel.connectionState {
        case .connected:
            let freshness = viewModel.servicesFreshnessPresentation()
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
        VStack(spacing: AppSpacing.m) {
            Image(systemName: icon)
                .font(.system(size: 40))
                .foregroundStyle(DS.textTertiary)
            Text(title)
                .font(DS.rowTitleFont)
                .foregroundStyle(DS.textSecondary)
            Text(subtitle)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppSpacing.xxxl)
        .padding(.horizontal, DS.cardPadding)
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
                Image(systemName: "chevron.right")
                    .font(.system(size: DS.trailingIconSize, weight: .semibold))
                    .foregroundStyle(DS.textTertiary)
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
    @EnvironmentObject private var subscriptionManager: SubscriptionManager
    let service: ServiceInfo

    @State private var details: SystemdServiceDetails?
    @State private var detailsError: String?
    @State private var isLoadingDetails = false
    @State private var showPasswordPrompt = false
    @State private var showPaywall = false
    @State private var sudoPassword = ""
    @State private var selectedAction: ServiceAction?
    @State private var shortcutActionConfirmation: ServiceAction?
    /// The server active when the Shortcut confirmation was created, and when the sudo prompt was opened.
    @State private var shortcutConfirmationServerID: UUID?
    @State private var passwordPromptServerID: UUID?
    @State private var pendingActionConfirmation: PendingServiceConfirmation?
    @State private var isPerformingAction = false
    @State private var actionHistory: [ServiceActionLogEntry] = []
    @State private var activityTimeline: [ContainerActivityTimelineEntry] = []
    @State private var timelineWindowMinutes = 180
    @State private var timelineWindowEnd: Date?
    @State private var isLoadingTimeline = true
    private let maxActionHistory = 12

    private var serviceActionGate: PremiumFeatureGateResult {
        PremiumFeatureAccessPolicy.evaluate(
            .serviceActions,
            status: subscriptionManager.status,
            isDemoMode: viewModel.isDemoMode,
            isDevUnlocked: BuildGate.isDevUnlocked
        )
    }

    private var canRunServiceActions: Bool {
        serviceActionGate.isUnlocked
    }
    
    var body: some View {
        ScreenScaffold {
            statusSection
            detailFactsSection
            activityTimelineSection
            quickActionsSection
            commandOutputSection
        }
        .navigationTitle(service.name)
        .task(id: service.id) {
            await loadDetails()
            await loadTimeline()
            armPendingShortcutActionIfNeeded()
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
            .presentationDetents([.height(280)])
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(onSubscribed: { showPaywall = false })
                .environmentObject(subscriptionManager)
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

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Status")
            Card {
                VStack(spacing: 0) {
                    CardRow(title: "Name", value: service.name)
                    CardDivider()
                    CardRow(title: "Load", accessory: {
                        DSChip(text: effectiveDetails?.loadState ?? service.loadState, style: stateChipStyle(effectiveDetails?.loadState ?? service.loadState))
                    })
                    CardDivider()
                    CardRow(title: "Active", accessory: {
                        DSChip(text: effectiveDetails?.activeState ?? service.activeState, style: stateChipStyle(effectiveDetails?.activeState ?? service.activeState))
                    })
                    CardDivider()
                    CardRow(title: "Sub", accessory: {
                        DSChip(text: effectiveDetails?.subState ?? service.subState, style: stateChipStyle(effectiveDetails?.subState ?? service.subState))
                    })
                    CardDivider()
                    CardRow(
                        title: "Description",
                        subtitle: effectiveDescription
                    )
                }
            }
        }
    }

    private var detailFactsSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Unit Facts")
            if isLoadingDetails && details == nil {
                Card {
                    HStack(spacing: AppSpacing.s) {
                        ProgressView().controlSize(.small)
                        Text("Loading systemd facts…")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                        Spacer()
                    }
                    .padding(AppSpacing.l)
                }
            } else if let details {
                Card {
                    VStack(spacing: 0) {
                        detailRow("Unit File", value: details.unitFileState)
                        detailDivider(after: details.unitFileState, or: details.result)
                        detailRow("Result", value: details.result)
                        detailDivider(after: details.result, or: details.mainPID.map(String.init))
                        detailRow("Main PID", value: details.mainPID.map(String.init))
                        detailDivider(after: details.mainPID.map(String.init), or: execStatusSummary)
                        detailRow("Exit", value: execStatusSummary)
                        detailDivider(after: execStatusSummary, or: details.user)
                        detailRow("User", value: details.user)
                        detailDivider(after: details.user, or: details.fragmentPath)
                        detailRow("Unit Path", value: details.fragmentPath, multiline: true)
                        detailDivider(after: details.fragmentPath, or: details.activeEnterTimestamp)
                        detailRow("Active Since", value: details.activeEnterTimestamp, multiline: true)
                        detailDivider(after: details.activeEnterTimestamp, or: details.execMainStartTimestamp)
                        detailRow("Last Start", value: details.execMainStartTimestamp, multiline: true)
                        detailDivider(after: details.execMainStartTimestamp, or: details.execMainExitTimestamp)
                        detailRow("Last Exit", value: details.execMainExitTimestamp, multiline: true)
                    }
                }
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
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Quick Actions")
            Card {
                if canRunServiceActions {
                    quickActionsGrid
                        .padding(DS.cardPadding)
                } else {
                    CardRow(
                        title: PremiumFeature.serviceActions.title,
                        subtitle: PremiumFeature.serviceActions.lockedMessage,
                        leadingIcon: "lock.fill",
                        leadingIconColor: DS.warning,
                        action: {
                            presentPaywall(serviceActionGate.paywallAction)
                        },
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
            }
        }
    }

    private var activityTimelineSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack {
                DSSectionHeader(title: "Activity Timeline")
                Spacer()
                if isLoadingTimeline {
                    ProgressView().controlSize(.small)
                }
            }
            Card {
                VStack(spacing: 0) {
                    timelineControls
                    if activityTimeline.isEmpty && !isLoadingTimeline {
                        CardDivider()
                        CardRow(
                            title: "No recent activity",
                            subtitle: timelineWindowSummary,
                            leadingIcon: "clock.arrow.circlepath",
                            leadingIconColor: DS.textSecondary
                        )
                    } else if !activityTimeline.isEmpty {
                        CardDivider()
                        ForEach(Array(activityTimeline.enumerated()), id: \.element.id) { index, entry in
                            CardRow(
                                title: entry.title,
                                subtitle: entry.detail,
                                leadingIcon: timelineIcon(entry.kind),
                                leadingIconColor: timelineColor(entry.kind)
                            )
                            if index < activityTimeline.count - 1 { CardDivider() }
                        }
                    }
                }
            }
        }
    }

    private var timelineControls: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack(spacing: AppSpacing.s) {
                Button("Older") {
                    shiftTimelineOlder()
                    Task { await loadTimeline() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoadingTimeline)

                Button("Latest") {
                    timelineWindowEnd = nil
                    Task { await loadTimeline() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoadingTimeline || timelineWindowEnd == nil)

                Button("Newer") {
                    shiftTimelineNewer()
                    Task { await loadTimeline() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoadingTimeline || timelineWindowEnd == nil)

                Spacer()

                Button {
                    Task { await loadTimeline() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Refresh service timeline")
                .disabled(isLoadingTimeline)
            }

            Stepper("Window \(timelineWindowMinutes) minutes", value: $timelineWindowMinutes, in: 30...720, step: 30)
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: timelineWindowMinutes)

            Text(timelineWindowSummary)
                .font(DS.captionWeakFont)
                .foregroundStyle(DS.textTertiary)
        }
        .padding(DS.cardPadding)
    }
    
    private var commandOutputSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Command Output")
            if actionHistory.isEmpty && recordedEvidence.isEmpty {
                EmptyStateCard(
                    icon: "terminal",
                    title: "No commands yet",
                    subtitle: "Run a quick action to see the command output here."
                )
            } else {
                if !actionHistory.isEmpty {
                    Card {
                        VStack(spacing: 0) {
                            ForEach(actionHistory) { entry in
                                actionHistoryRow(entry)
                                if entry.id != actionHistory.last?.id {
                                    CardDivider()
                                }
                            }
                        }
                    }
                }
                if !recordedEvidence.isEmpty {
                    Card {
                        VStack(spacing: 0) {
                            ForEach(recordedEvidence) { entry in
                                recordedEvidenceRow(entry)
                                if entry.id != recordedEvidence.last?.id {
                                    CardDivider()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    
    private var quickActionsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: AppSpacing.s + 2) {
            ForEach([ServiceAction.start, .stop, .restart, .enable, .disable, .status], id: \.self) { action in
                actionButton(for: action)
            }
        }
    }
    
    @ViewBuilder
    private func actionButton(for action: ServiceAction) -> some View {
        Button {
            handleActionTap(action)
        } label: {
            VStack(spacing: AppSpacing.xs + 2) {
                if isPerformingAction && selectedAction == action {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: action.icon)
                        .font(.system(size: 16, weight: .semibold))
                }
                Text(action.displayName)
                    .font(DS.rowSubtitleFont)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, AppSpacing.s + 2)
            .background(action.isDestructive ? DS.destructive.opacity(0.1) : DS.cardFillElevated)
            .foregroundStyle(action.isDestructive ? DS.destructive : DS.textPrimary)
            .clipShape(RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous)
                    .strokeBorder(action.isDestructive ? DS.destructive.opacity(0.3) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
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
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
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
        viewModel.recentActionTranscripts(for: service.name)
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
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
    }
    
    /// Stop and disable only ask here; every other action starts at once. The Shortcut route uses the same gate.
    private func handleActionTap(_ action: ServiceAction) {
        let serverID = viewModel.hostConfig.id  // captured now, not when the user confirms
        switch serviceRoute(for: action) {
        case .paywall:
            presentPaywall(serviceActionGate.paywallAction)
        case .confirm(let confirmation):
            pendingActionConfirmation = PendingServiceConfirmation(action: action, confirmation: confirmation, serverID: serverID)
        case .run:
            beginAction(action, serverID: serverID)
        }
    }

    private func serviceRoute(for action: ServiceAction) -> ActionConfirmationPolicy.Route {
        ActionConfirmationPolicy.serviceRoute(
            entitled: canRunServiceActions, action: action.rawValue, service: service.name,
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
        guard canRunServiceActions else {
            presentPaywall(serviceActionGate.paywallAction)
            return
        }
        isPerformingAction = true
        let entryID = appendActionHistory(for: action, sudoPassword: sudoPassword)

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
            await loadTimeline()
        }
    }

    private func presentPaywall(_ action: PremiumFeaturePaywallAction?) {
        guard action != nil else { return }
        showPaywall = true
    }

    private var shortcutActionConfirmationTitle: String {
        guard let action = shortcutActionConfirmation else { return "Run Shortcut Action" }
        return "Run \(action.displayName)?"
    }

    private var shortcutActionConfirmationMessage: String {
        guard let action = shortcutActionConfirmation else { return "" }
        return "Shortcut opened Nodex. Run \(action.displayName.lowercased()) on \(service.name) now?"
    }

    private var effectiveDetails: SystemdServiceDetails? {
        details
    }

    private var effectiveDescription: String {
        let text = effectiveDetails?.description ?? service.description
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

    @ViewBuilder
    private func detailDivider(after current: String?, or next: String?) -> some View {
        if current != nil, next != nil {
            CardDivider()
        }
    }

    @MainActor
    private func loadDetails() async {
        isLoadingDetails = true
        detailsError = nil
        do {
            details = try await viewModel.fetchServiceDetails(serviceName: service.name)
        } catch {
            details = nil
            detailsError = error.localizedDescription
        }
        isLoadingDetails = false
    }

    private var effectiveTimelineWindowEnd: Date {
        timelineWindowEnd ?? Date()
    }

    private var timelineWindowSummary: String {
        let end = effectiveTimelineWindowEnd
        let start = end.addingTimeInterval(-Double(timelineWindowMinutes * 60))
        return "\(timelineTime(start)) to \(timelineTime(end))"
    }

    private func timelineTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private func shiftTimelineOlder() {
        timelineWindowEnd = effectiveTimelineWindowEnd.addingTimeInterval(-Double(timelineWindowMinutes * 60))
    }

    private func shiftTimelineNewer() {
        guard let timelineWindowEnd else { return }
        let candidate = timelineWindowEnd.addingTimeInterval(Double(timelineWindowMinutes * 60))
        self.timelineWindowEnd = candidate >= Date() ? nil : candidate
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
        isLoadingTimeline = true
        activityTimeline = await viewModel.fetchServiceTimeline(
            serviceName: service.name,
            minutesBack: timelineWindowMinutes,
            windowEnd: timelineWindowEnd
        )
        isLoadingTimeline = false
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
        case .paywall:
            presentPaywall(serviceActionGate.paywallAction)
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
