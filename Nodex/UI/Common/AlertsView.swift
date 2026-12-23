import NodexCore
import Observation
import SwiftUI

/// The server a sudo password is asked for, captured when the prompt opens.
private struct JournalRootPrompt: Identifiable {
    let id: UUID
    let serverName: String
}

struct AlertsView: View {
    @Environment(AppViewModel.self) private var viewModel
    /// One per view: with two windows, closing one must not stop the poll of the other.
    @State private var pollOwner = UUID().uuidString
    @State private var selectedAlert: AlertItem?
    @State private var selectedService: ServiceInfo?
    @State private var searchText = ""
    @State private var alertFilter: AlertFilter = .all
    @State private var rootPrompt: JournalRootPrompt?
    @State private var sudoPassword = ""
    @State private var showRootError = false
    @State private var rootErrorMessage = ""
    @State private var isEnablingRoot = false

    var body: some View {
        List {
            if viewModel.connectionState != .connected {
                connectionBanner
            }

            AppSegmentedControl(selection: $alertFilter, options: AlertFilter.allCases) { $0.label }
                .plainListRow()

            alertsSection

            journalAccessCard

            serviceJournalSection
        }
        .listStyle(.insetGrouped)
        .animation(DS.springSnappy, value: viewModel.connectionState)
        .animation(DS.springSnappy, value: alertFilter)
        .navigationTitle("Alerts")
        .searchable(text: $searchText, prompt: "Search services")
        .sheet(item: $selectedAlert) { alert in
            AlertDetailView(alert: alert)
        }
        .sheet(item: $selectedService) { service in
            ServiceJournalView(service: service)
        }
        .sheet(item: $rootPrompt) { prompt in
            PasswordPromptSheet(
                title: "Enter Sudo Password",
                message: "Use sudo on \(prompt.serverName) to read system journal entries for alerts and services.",
                confirmTitle: "Enable",
                password: $sudoPassword,
                onConfirm: { password in
                    isEnablingRoot = true
                    Task {
                        let success = await viewModel.enableJournalRoot(
                            password: password, expectedServerID: prompt.id)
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
            sudoPassword = ""
        }
        .alert("Sudo Error", isPresented: $showRootError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(rootErrorMessage)
        }
        .hapticRefreshable {
            await viewModel.refreshAlertsNow()
            await viewModel.refreshServices()
        }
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

    private var alertsSection: some View {
        Card(title: "Alerts", footer: countsFooter) {
            if filteredAlerts.isEmpty {
                ContentUnavailableView {
                    Label {
                        Text(emptyAlertsTitle)
                    } icon: {
                        Image(systemName: alertsCheckIsCurrent ? "checkmark.shield.fill" : "questionmark.circle")
                            .foregroundStyle(alertsCheckIsCurrent ? DS.success : DS.textSecondary)
                    }
                } description: {
                    Text(emptyAlertsSubtitle)
                }
            } else {
                ForEach(filteredAlerts) { alert in
                    AlertCard(alert: alert) { selectedAlert = alert }
                }
            }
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
        }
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
        } else if let error = viewModel.servicesError, filteredServiceUnits.isEmpty {
            EmptyStateCard(
                icon: "exclamationmark.triangle.fill",
                title: "Services unavailable",
                subtitle: error
            )
        } else if filteredServiceUnits.isEmpty {
            EmptyStateCard(
                icon: "tray",
                title: "No services found",
                subtitle: searchText.isEmpty
                    ? "No systemd services detected." : "Try a different search."
            )
        } else {
            ForEach(filteredServiceUnits) { service in
                ServiceJournalRow(service: service) {
                    selectedService = service
                }
            }
        }
    }

    // MARK: - Computed Properties

    private var countsFooter: String? {
        guard viewModel.alertsCheck.lastSuccess != nil else { return nil }
        let counts = AlertsDisclosurePolicy.counts(resolvedFlags: viewModel.alerts.map(\.isResolved))
        return "\(counts.active) active, \(counts.resolved) resolved"
    }

    /// An earlier reading does not vouch for a check that has failed since.
    private var alertsCheckIsCurrent: Bool {
        viewModel.alertsCheck.lastSuccess != nil && viewModel.alertsCheck.failure == nil
    }

    private var emptyAlertsTitle: String {
        if alertsCheckIsCurrent { return "No Active Alerts" }
        return viewModel.alertsCheck.isChecking ? "Checking…" : "Not Checked"
    }

    private var emptyAlertsSubtitle: String {
        guard alertsCheckIsCurrent else {
            // The last failure stays stored until a check succeeds, so a running check comes first.
            if viewModel.alertsCheck.isChecking { return "Checking the server journal…" }
            if let failure = viewModel.alertsCheck.failure { return "Alerts could not be checked: \(failure)" }
            return "Alerts have not been checked yet."
        }
        switch alertFilter {
        case .all: return "Nothing found in the checked window."
        case .critical: return "No critical alerts detected"
        case .warning: return "No warnings at this time"
        case .resolved: return "No resolved alerts found"
        }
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
                    password: saved, expectedServerID: prompt.id)
                await viewModel.refreshAlertsNow()
                await MainActor.run {
                    isEnablingRoot = false
                    if !success, viewModel.hostConfig.id == prompt.id {
                        sudoPassword = ""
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

    private var filteredAlerts: [AlertItem] {
        viewModel.alerts.filter { alert in
            switch alertFilter {
            case .all:
                return true
            case .critical:
                return alert.severity == .critical
            case .warning:
                return alert.severity == .warning
            case .resolved:
                return alert.isResolved
            }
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

// MARK: - AlertFilter

private enum AlertFilter: String, CaseIterable {
    case all = "All"
    case critical = "Critical"
    case warning = "Warning"
    case resolved = "Resolved"

    var label: String { rawValue }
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
        if alert.localState?.isSnoozed(now: .now) == true {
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
        if alert.localState?.isSnoozed(now: .now) == true {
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
        if alert.localState?.isSnoozed(now: .now) == true {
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
        viewModel.selectedServerID != nil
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
            localActionRow(title: "Acknowledge", subtitle: "Keep visible, stop shouting.", icon: "hand.thumbsup") {
                acknowledgeAlert()
            }
            localActionRow(title: "Snooze 1h", subtitle: "Hide for one hour on this phone.", icon: "moon.zzz") {
                snoozeAlert(for: 3600)
            }
            localActionRow(title: "Snooze 24h", subtitle: "Hide for one day on this phone.", icon: "moon.zzz") {
                snoozeAlert(for: 86_400)
            }
            if alert.localState != nil {
                localActionRow(title: "Clear", subtitle: "Remove local ack or snooze.", icon: "arrow.counterclockwise") {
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
        if alert.localState?.isSnoozed(now: .now) == true {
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
        viewModel.acknowledgeAlert(alert)
        dismiss()
    }

    private func snoozeAlert(for duration: TimeInterval) {
        viewModel.snoozeAlert(alert, duration: duration)
        dismiss()
    }

    private func clearAlertOverride() {
        viewModel.clearAlertOverride(alert)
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

// MARK: - ServiceJournalRow

private struct ServiceJournalRow: View {
    let service: ServiceInfo
    let onSelect: () -> Void

    var body: some View {
        CardRow(
            title: service.name,
            subtitle: service.description.isEmpty ? nil : service.description,
            action: onSelect,
            accessory: {
                DSChip(text: statusLabel, style: statusStyle)
            }
        )
    }

    private var statusLabel: String {
        switch service.state {
        case .running: return "Running"
        case .failed: return "Failed"
        case .stopped: return "Stopped"
        case .other(let state): return state.capitalized
        }
    }

    private var statusStyle: DSChipStyle {
        switch service.state {
        case .running: return .statusSuccess
        case .failed: return .statusDanger
        case .stopped: return .statusNeutral
        case .other: return .statusNeutral
        }
    }
}

// MARK: - JournalLineRow

private struct JournalLineRow: View {
    let line: String

    var body: some View {
        Text(line)
            .font(DS.codeFont)
            .foregroundStyle(DS.textSecondary)
            .textSelection(.enabled)
    }
}

// MARK: - ServiceJournalView

private struct ServiceJournalView: View {
    let service: ServiceInfo
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss

    @State private var logs: [String] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var windowMinutes = 120
    @State private var windowEnd: Date?

    var body: some View {
        NavigationStack {
            ScreenScaffold {
                header
                journalSection
            }
            .navigationTitle(service.name)
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
            .task(id: service.name) {
                await refresh()
            }
            .hapticRefreshable {
                await refresh()
            }
        }
    }

    private var header: some View {
        Card(footer: service.description.isEmpty ? nil : service.description) {
            LabeledContent {
                DSChip(text: statusLabel, style: statusStyle)
            } label: {
                Text(windowSummary)
                    .monospacedDigit()
            }
        }
    }

    private var journalSection: some View {
        Card(title: "Journal") {
            pagingControls
            if isLoading {
                LabeledContent("Loading logs…") {
                    ProgressView()
                }
            } else if let errorMessage {
                EmptyStateCard(
                    icon: "exclamationmark.triangle.fill",
                    title: "Unable to load logs",
                    subtitle: errorMessage
                )
            } else if logs.isEmpty {
                EmptyStateCard(
                    icon: "doc.text.magnifyingglass",
                    title: "No recent logs",
                    subtitle: "No journal entries found for this service."
                )
            } else {
                ForEach(logs.indices, id: \.self) { index in
                    JournalLineRow(line: logs[index])
                }
            }
        }
    }

    private var pagingControls: some View {
        HStack(spacing: AppSpacing.s) {
            Button("Older") {
                Task { await loadOlder() }
            }
            .disabled(isLoading)

            Button("Latest") {
                Task { await jumpToLatest() }
            }
            .disabled(isLoading || windowEnd == nil)

            Button("Newer") {
                Task { await loadNewer() }
            }
            .disabled(isLoading || windowEnd == nil)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var statusLabel: String {
        switch service.state {
        case .running: return "Running"
        case .failed: return "Failed"
        case .stopped: return "Stopped"
        case .other(let state): return state.capitalized
        }
    }

    private var statusStyle: DSChipStyle {
        switch service.state {
        case .running: return .statusSuccess
        case .failed: return .statusDanger
        case .stopped: return .statusNeutral
        case .other: return .statusNeutral
        }
    }

    @MainActor
    private func refresh() async {
        isLoading = true
        errorMessage = nil
        do {
            logs = try await viewModel.fetchServiceJournal(
                serviceName: service.name,
                lines: 200,
                minutesBack: windowMinutes,
                windowEnd: windowEnd
            )
        } catch {
            logs = []
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private var windowSummary: String {
        let end = effectiveWindowEnd
        let start = end.addingTimeInterval(-Double(windowMinutes * 60))
        return "\(timeLabel(start)) to \(timeLabel(end))"
    }

    private var effectiveWindowEnd: Date {
        windowEnd ?? Date()
    }

    private func timeLabel(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    @MainActor
    private func loadOlder() async {
        windowEnd = effectiveWindowEnd.addingTimeInterval(-Double(windowMinutes * 60))
        await refresh()
    }

    @MainActor
    private func jumpToLatest() async {
        windowEnd = nil
        await refresh()
    }

    @MainActor
    private func loadNewer() async {
        guard let windowEnd else { return }
        let candidate = windowEnd.addingTimeInterval(Double(windowMinutes * 60))
        self.windowEnd = candidate >= Date() ? nil : candidate
        await refresh()
    }
}
