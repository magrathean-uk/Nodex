import NodexCore
import Observation
import SwiftUI

/// The server a sudo password is asked for, captured when the prompt opens.
private struct JournalRootPrompt: Identifiable {
    let id: UUID
    let serverName: String
}

/// A row that opened a sheet, with the server it came from: the selection can change while the sheet is open.
private struct ServerBound<Item: Identifiable>: Identifiable {
    let item: Item
    let serverID: UUID
    var id: Item.ID { item.id }
}

struct AlertsView: View {
    @Environment(AppViewModel.self) private var viewModel
    /// One per view: with two windows, closing one must not stop the poll of the other.
    @State private var pollOwner = UUID().uuidString
    @State private var selectedAlert: ServerBound<AlertItem>?
    @State private var selectedService: ServerBound<ServiceInfo>?
    @State private var searchText = ""
    @State private var alertFilter: AlertsFilter = .all
    @State private var rootPrompt: JournalRootPrompt?
    @State private var showRootError = false
    @State private var rootErrorMessage = ""
    @State private var isEnablingRoot = false

    var body: some View {
        List {
            if viewModel.connectionState != .connected {
                connectionBanner
            }

            AppSegmentedControl(selection: $alertFilter, options: AlertsFilter.allCases) { $0.rawValue }
                .plainListRow()

            alertSections

            Card { InspectionLink(kind: .logs) }

            journalAccessCard

            serviceJournalSection
        }
        .screenList()
        .animation(DS.springSnappy, value: viewModel.connectionState)
        .animation(DS.springSnappy, value: alertFilter)
        .navigationTitle("Alerts")
        .searchable(text: $searchText, prompt: "Search services")
        .sheet(item: $selectedAlert) { selection in
            AlertDetailView(alert: selection.item, serverID: selection.serverID)
        }
        .sheet(item: $selectedService) { selection in
            ServiceJournalView(service: selection.item, serverID: selection.serverID)
        }
        .sheet(item: $rootPrompt) { prompt in
            PasswordPromptSheet(
                title: "Enter Sudo Password",
                message: "Use sudo on \(prompt.serverName) to read system journal entries for alerts and services.",
                confirmTitle: "Enable",
                onConfirm: { password in
                    isEnablingRoot = true
                    Task {
                        let success = await viewModel.enableJournalRoot(
                            password: password, passwordIsTyped: true, expectedServerID: prompt.id)
                        if !success {
                            await MainActor.run {
                                rootErrorMessage = viewModel.hostConfig.id == prompt.id
                                    ? "Sudo authentication failed. Try again."
                                    : "The active server changed. Sudo was not enabled."
                                showRootError = true
                            }
                        }
                        await viewModel.refreshAlertsNow()
                        await MainActor.run {
                            isEnablingRoot = false
                        }
                    }
                },
                onCancel: {
                    isEnablingRoot = false
                }
            )
            .presentationDetents([.medium])
        }
        .onChange(of: viewModel.selectedServerID) { _, _ in
            rootPrompt = nil
            selectedAlert = nil
            selectedService = nil
        }
        .alert("Sudo Error", isPresented: $showRootError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(rootErrorMessage)
        }
        .outcomeRefreshable { await viewModel.refreshOrConnect(scope: .alerts) }
        .onAppear {
            viewModel.requestAlertsPolling(owner: pollOwner)
            viewModel.requestServicesPolling(owner: pollOwner)
        }
        .onDisappear {
            viewModel.releaseAlertsPolling(owner: pollOwner)
            viewModel.releaseServicesPolling(owner: pollOwner)
        }
    }

    // MARK: - Connection Banner

    @ViewBuilder
    private var connectionBanner: some View {
        if case .error(let message) = viewModel.connectionState {
            banner(
                title: "Connection Error",
                subtitle: message,
                color: DS.destructive,
                icon: "exclamationmark.triangle.fill",
                action: viewModel.isReconnecting
                    ? nil : { Task { [serverID = viewModel.hostConfig.id] in await viewModel.retryConnection(serverID: serverID) } }
            )
        } else if viewModel.connectionState == .disconnected {
            banner(
                title: "Not connected",
                subtitle: "Connect to view alerts",
                color: DS.textSecondary,
                icon: "wifi.slash",
                action: { Task { [serverID = viewModel.hostConfig.id] in await viewModel.connect(releasingHoldFor: serverID) } }
            )
        }
    }

    func banner(
        title: String, subtitle: String, color: Color, icon: String, action: (() -> Void)? = nil
    ) -> some View {
        Card {
            CardRow(
                title: title,
                subtitle: subtitle,
                leadingIcon: icon,
                leadingIconColor: color,
                accessory: {
                    if let action {
                        Button("Retry", action: action)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            )
        }
    }

    // MARK: - Alerts Section

    /// Both cards show one reading, so that the counts, the empty text and the rows agree when a snooze ends meanwhile.
    @ViewBuilder
    private var alertSections: some View {
        let reading = viewModel.alertsBySnooze
        alertsSection(reading.listed, snoozedCount: reading.snoozed.count)
        snoozedSection(reading.snoozed)
    }

    private func alertsSection(_ listed: [AlertItem], snoozedCount: Int) -> some View {
        let shown = filteredAlerts(listed)
        return Card(title: "Alerts", footer: countsFooter(listed, snoozedCount: snoozedCount)) {
            AlertsCheckNotices()
            if shown.isEmpty {
                emptyAlertsView(listed, snoozedCount: snoozedCount)
            } else {
                alertCards(shown)
            }
        }
    }

    /// Snoozed alerts still count as open, and a snooze tapped by mistake can be cleared here.
    @ViewBuilder
    private func snoozedSection(_ snoozed: [AlertItem]) -> some View {
        if !snoozed.isEmpty {
            Card(title: "Snoozed", footer: "Still open, but hidden on this device until the snooze ends. Open one to clear it.") {
                alertCards(snoozed)
            }
        }
    }

    private func alertCards(_ alerts: [AlertItem]) -> some View {
        ForEach(alerts) { alert in
            AlertCard(alert: alert) {
                selectedAlert = ServerBound(item: alert, serverID: viewModel.hostConfig.id)
            }
        }
    }

    private func emptyAlertsView(_ listed: [AlertItem], snoozedCount: Int) -> some View {
        let state = emptyState(listed, snoozedCount: snoozedCount)
        return ContentUnavailableView {
            Label {
                Text(state.title)
            } icon: {
                Image(systemName: state.isAllClear ? "checkmark.shield.fill" : "questionmark.circle")
                    .foregroundStyle(state.isAllClear ? DS.success : DS.textSecondary)
            }
        } description: {
            Text(state.subtitle)
        }
    }

    // MARK: - Journal Access Card

    private var journalAccessCard: some View {
        Card(title: "Journal") {
            CardRow(
                title: "Journal Access",
                subtitle: rootAccessSubtitle,
                leadingIcon: "doc.text.fill",
                leadingIconColor: DS.textSecondary,
                accessory: {
                    if isEnablingRoot {
                        ProgressView()
                            .controlSize(.small)
                    } else if effectiveRootAccess && !isRootUser {
                        Button("Disable") {
                            viewModel.disableJournalRoot()
                            Task { await viewModel.refreshAlertsNow() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else if !isRootUser {
                        Button("Enable") {
                            attemptEnableRootAccess()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            )
            if journalNeedsPassword, !isEnablingRoot {
                CardRow(title: "Enter Sudo Password", leadingIcon: "key", action: { attemptEnableRootAccess() })
            }
        }
    }

    /// Journal access is on, but sudo has no password that works, as after a new connection when none is saved.
    private var journalNeedsPassword: Bool {
        !isRootUser && viewModel.journalUseRoot && viewModel.alertsCheck.needsSudoPassword
    }

    // MARK: - Service Journal Section

    private var serviceJournalSection: some View {
        Card(title: "Service Journals") {
            serviceJournalContent
        }
    }

    @ViewBuilder
    private var serviceJournalContent: some View {
        if viewModel.connectionState == .disconnected {
            EmptyStateCard(
                icon: "wifi.slash",
                title: "Not connected",
                subtitle: "Connect to view systemd services."
            )
        } else if viewModel.connectionState == .connecting {
            EmptyStateCard(
                icon: "bolt.horizontal",
                title: "Connecting…",
                subtitle: "Hang tight while we connect"
            )
        } else if viewModel.servicesError == nil && viewModel.services.isEmpty && !viewModel.hasServiceListing {
            EmptyStateCard(
                icon: "bolt.horizontal",
                title: "Loading services…",
                subtitle: "Waiting for the first listing"
            )
        } else {
            serviceJournalListing
        }
    }

    /// Only for a state that can show the listing: the services are filtered and sorted here, once per update.
    @ViewBuilder
    private var serviceJournalListing: some View {
        let units = filteredServiceUnits
        if let error = viewModel.servicesError, units.isEmpty {
            EmptyStateCard(
                icon: "exclamationmark.triangle.fill",
                title: "Services unavailable",
                subtitle: error
            )
        } else if units.isEmpty {
            EmptyStateCard(
                icon: "tray",
                title: "No services found",
                subtitle: searchText.isEmpty
                    ? "No systemd services detected." : "Try a different search."
            )
        } else {
            ForEach(units) { service in
                ServiceJournalRow(service: service) {
                    selectedService = ServerBound(item: service, serverID: viewModel.hostConfig.id)
                }
            }
        }
    }

    // MARK: - Computed Properties

    private func countsFooter(_ listed: [AlertItem], snoozedCount: Int) -> String? {
        guard let lastSuccess = viewModel.alertsCheck.lastSuccess else { return nil }
        let counts = AlertsDisclosurePolicy.counts(resolvedFlags: listed.map(\.isResolved))
        return "\(counts.active) active, \(counts.resolved) resolved"
            + (snoozedCount > 0 ? ", \(snoozedCount) snoozed" : "")
            + ". Checked \(lastSuccess.formatted(date: .omitted, time: .shortened))."
    }

    private func emptyState(_ listed: [AlertItem], snoozedCount: Int) -> AlertsEmptyState {
        AlertsEmptyState(
            filter: alertFilter,
            check: viewModel.alertsCheck,
            active: listed.filter { !$0.isResolved }.count,
            snoozed: snoozedCount
        )
    }

    private var isRootUser: Bool {
        viewModel.hostConfig.username.lowercased() == "root"
    }

    private var effectiveRootAccess: Bool {
        isRootUser || viewModel.journalUseRoot
    }

    private var rootAccessSubtitle: String {
        if isRootUser {
            return "Connected as root user"
        }
        if isEnablingRoot {
            return "Enabling sudo access…"
        }
        if journalNeedsPassword {
            return "Sudo needs its password before the journal can be read"
        }
        return viewModel.journalUseRoot
            ? "Using sudo for journal access"
            : "Enable to read system journal entries"
    }


    private func attemptEnableRootAccess() {
        isEnablingRoot = true
        let prompt = JournalRootPrompt(
            id: viewModel.hostConfig.id, serverName: viewModel.hostConfig.displayName)
        Task {
            if let saved = await viewModel.getSudoPassword() {
                let success = await viewModel.enableJournalRoot(
                    password: saved, passwordIsTyped: false, expectedServerID: prompt.id)
                await viewModel.refreshAlertsNow()
                await MainActor.run {
                    isEnablingRoot = false
                    if !success, viewModel.hostConfig.id == prompt.id {
                        rootPrompt = prompt
                    }
                }
            } else {
                await MainActor.run {
                    isEnablingRoot = false
                    if viewModel.hostConfig.id == prompt.id { rootPrompt = prompt }
                }
            }
        }
    }

    private func filteredAlerts(_ listed: [AlertItem]) -> [AlertItem] {
        listed.filter { alert in
            alertFilter.includes(
                isCritical: alert.severity == .critical,
                isWarning: alert.severity == .warning,
                isResolved: alert.isResolved
            )
        }
        .sorted { $0.lastSeen > $1.lastSeen }
    }

    private var filteredServiceUnits: [ServiceInfo] {
        let sorted = viewModel.services.sorted { $0.name < $1.name }
        guard !searchText.isEmpty else { return sorted }
        return sorted.filter {
            $0.name.localizedStandardContains(searchText)
                || $0.description.localizedStandardContains(searchText)
        }
    }
}

// MARK: - AlertCard

private struct AlertCard: View {
    let alert: AlertItem
    let onSelect: () -> Void

    var body: some View {
        CardRow(
            title: alert.title,
            subtitle: subtitle,
            leadingIcon: iconName,
            leadingIconColor: iconColor,
            action: onSelect,
            accessory: {
                DSChip(text: alert.statusLabel, style: statusChipStyle)
            }
        )
    }

    private var subtitle: String {
        let service = alert.serviceName ?? "System"
        let date = alert.lastSeen.formatted(date: .abbreviated, time: .shortened)
        return "\(service) • \(date)"
    }

    private var iconName: String {
        if alert.isResolved {
            return "checkmark.circle.fill"
        }
        if alert.isSnoozedAway {
            return "moon.zzz.fill"
        }
        if alert.localState?.isAcknowledged == true {
            return "hand.thumbsup.fill"
        }
        switch alert.severity {
        case .critical: return "xmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private var iconColor: Color {
        if alert.isResolved {
            return DS.success
        }
        if alert.isSnoozedAway {
            return DS.textSecondary
        }
        if alert.localState?.isAcknowledged == true {
            return DS.warning
        }
        switch alert.severity {
        case .critical: return DS.destructive
        case .warning: return DS.warning
        case .info: return DS.textSecondary
        }
    }

    private var statusChipStyle: DSChipStyle {
        if alert.isSnoozedAway {
            return .statusNeutral
        }
        if alert.localState?.isAcknowledged == true && !alert.isResolved {
            return .statusWarning
        }
        switch alert.currentServiceState {
        case .failed: return .statusDanger
        case .running: return .statusSuccess
        case .stopped: return .statusNeutral
        case .other: return alert.isResolved ? .statusNeutral : .statusWarning
        }
    }
}

// MARK: - AlertDetailView

private struct AlertDetailView: View {
    let alert: AlertItem
    let serverID: UUID
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss

    @State private var showRawLog = false

    var body: some View {
        NavigationStack {
            ScreenScaffold {
                header
                statusSection
                localStateSection
                timelineSection
                rawLogSection
            }
            .navigationTitle("Alerts")
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }

    private var localActionsAvailable: Bool {
        viewModel.selectedServerID == serverID
    }

    private var header: some View {
        Card {
            VStack(alignment: .leading, spacing: AppSpacing.s) {
                Text(alert.title)
                    .font(.headline)
                    .foregroundStyle(DS.textPrimary)
                HStack(spacing: AppSpacing.m) {
                    DSChip(text: alert.severity.rawValue.capitalized, style: severityStyle)
                    DSChip(text: alert.categoryText, style: .tagAccent)
                }
            }
        }
    }

    private var statusSection: some View {
        Card(title: "Status") {
            CardRow(
                title: "Current Status",
                accessory: { DSChip(text: alert.statusLabel, style: statusStyle) }
            )
            CardRow(title: "Service", value: alert.serviceName ?? "System")
            CardRow(title: "State", value: alert.currentServiceStateText)
            CardRow(
                title: "First Seen",
                value: alert.firstSeen.formatted(date: .abbreviated, time: .shortened))
            CardRow(
                title: "Last Seen",
                value: alert.lastSeen.formatted(date: .abbreviated, time: .shortened))
            CardRow(
                title: "Occurrences", value: "\(alert.occurrenceCount)", isMonospaced: true)
        }
    }

    private var localStateSection: some View {
        Card(title: "Local actions") {
            CardRow(title: "State", value: localStateSummary)
            localActionRow(title: "Acknowledge", subtitle: "Keep it listed as seen until it recovers, or for 7 days.", icon: "hand.thumbsup") {
                acknowledgeAlert()
            }
            localActionRow(title: "Snooze 1h", subtitle: "Hide for one hour on this device.", icon: "moon.zzz") {
                snoozeAlert(for: 3600)
            }
            localActionRow(title: "Snooze 24h", subtitle: "Hide for one day on this device.", icon: "moon.zzz") {
                snoozeAlert(for: 86_400)
            }
            if alert.localState != nil {
                localActionRow(title: "Clear", subtitle: "Remove the acknowledgement or snooze.", icon: "arrow.counterclockwise") {
                    clearAlertOverride()
                }
            }
        }
    }

    private func localActionRow(title: String, subtitle: String, icon: String, action: @escaping () -> Void) -> some View {
        CardRow(
            title: title,
            subtitle: subtitle,
            leadingIcon: icon,
            leadingIconColor: localActionsAvailable ? DS.accentPrimary : DS.textTertiary,
            action: action
        )
        .disabled(!localActionsAvailable)
    }

    private var timelineSection: some View {
        Card(title: "Recent log lines") {
            if alert.relatedLogs.isEmpty {
                Text("No related lines.")
                    .foregroundStyle(DS.textSecondary)
            } else {
                ForEach(Array(alert.relatedLogs.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(DS.codeFont)
                        .foregroundStyle(DS.textSecondary)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var rawLogSection: some View {
        Card(title: "Raw log") {
            DisclosureGroup("Raw log output", isExpanded: $showRawLog) {
                Text(alert.rawLog.isEmpty ? "(empty)" : alert.rawLog)
                    .font(DS.codeFont)
                    .textSelection(.enabled)
                    .foregroundStyle(DS.textSecondary)
            }
        }
    }

    private var severityStyle: DSChipStyle {
        switch alert.severity {
        case .critical: return .statusDanger
        case .warning: return .statusWarning
        case .info: return .tagAccent
        }
    }

    private var statusStyle: DSChipStyle {
        if alert.isSnoozedAway {
            return .statusNeutral
        }
        if alert.localState?.isAcknowledged == true && !alert.isResolved {
            return .statusWarning
        }
        switch alert.currentServiceState {
        case .failed: return .statusDanger
        case .running: return .statusSuccess
        case .stopped: return .statusNeutral
        case .other: return alert.isResolved ? .statusNeutral : .statusWarning
        }
    }

    private var localStateSummary: String {
        if let localState = alert.localState {
            if localState.isSnoozed(now: .now), let until = localState.snoozedUntil {
                return "Snoozed until \(until.formatted(date: .abbreviated, time: .shortened))"
            }
            if localState.isAcknowledged, let acknowledgedAt = localState.acknowledgedAt {
                return "Acknowledged at \(acknowledgedAt.formatted(date: .abbreviated, time: .shortened))"
            }
        }
        return "None"
    }

    private func acknowledgeAlert() {
        viewModel.acknowledgeAlert(alert, expectedServerID: serverID)
        dismiss()
    }

    private func snoozeAlert(for duration: TimeInterval) {
        viewModel.snoozeAlert(alert, duration: duration, expectedServerID: serverID)
        dismiss()
    }

    private func clearAlertOverride() {
        viewModel.clearAlertOverride(alert, expectedServerID: serverID)
        dismiss()
    }
}

extension AlertItem {
    fileprivate var categoryText: String {
        switch category {
        case .cpu: return "CPU"
        case .memory: return "Memory"
        case .disk: return "Disk"
        case .swap: return "Swap"
        case .network: return "Network"
        case .service: return "Service"
        case .system: return "System"
        case .other: return "Other"
        }
    }

    fileprivate var currentServiceStateText: String {
        switch currentServiceState {
        case .running: return "Running"
        case .failed: return "Failed"
        case .stopped: return "Stopped"
        case .other(let text): return text.capitalized
        }
    }
}
