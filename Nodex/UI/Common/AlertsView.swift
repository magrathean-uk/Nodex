import Observation
import SwiftUI

struct AlertsView: View {
    @Environment(AppViewModel.self) private var viewModel
    @State private var selectedAlert: AlertItem?
    @State private var selectedService: ServiceInfo?
    @State private var searchText = ""
    @State private var alertFilter: AlertFilter = .all
    @State private var showRootPrompt = false
    @State private var sudoPassword = ""
    @State private var showRootError = false
    @State private var rootErrorMessage = ""
    @State private var isEnablingRoot = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: AppSpacing.sectionSpacing) {
                // 1. Title row
                titleRow

                // Connection banner (when not connected)
                if viewModel.connectionState != .connected {
                    connectionBanner
                }

                // 2. Alerts filter
                AppSegmentedControl(selection: $alertFilter, options: AlertFilter.allCases) { $0.label }

                // 3. Alerts card (or empty state)
                alertsSection

                // 4. Journal section header
                DSSectionHeader(title: "Journal")

                // 5. Journal access banner
                journalAccessCard

                // 6. Journal search
                journalSearchField

                // 7. Journal entries
                serviceJournalSection
            }
            .contentColumn()
            .padding(.horizontal, AppSpacing.screenPadding)
            .padding(.top, AppSpacing.screenPadding)
            .padding(.bottom, AppSpacing.screenPadding)
            .animation(DS.springSnappy, value: viewModel.connectionState)
            .animation(DS.springSnappy, value: alertFilter)
        }
        .background(AppBackground().ignoresSafeArea())
        .navigationTitle("Alerts")
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
        .sheet(item: $selectedAlert) { alert in
            AlertDetailView(alert: alert)
        }
        .sheet(item: $selectedService) { service in
            ServiceJournalView(service: service)
        }
        .sheet(isPresented: $showRootPrompt) {
            PasswordPromptSheet(
                title: "Enter Sudo Password",
                message: "Use sudo to read system journal entries for alerts and services.",
                confirmTitle: "Enable",
                password: $sudoPassword,
                onConfirm: { password in
                    isEnablingRoot = true
                    Task {
                        let success = await viewModel.enableJournalRoot(password: password)
                        if !success {
                            await MainActor.run {
                                rootErrorMessage = "Sudo authentication failed. Try again."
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
            .presentationDetents([.height(280)])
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
            viewModel.startAlertsPolling()
            viewModel.startServicesPolling()
        }
        .onDisappear {
            viewModel.stopAlertsPolling()
            viewModel.stopServicesPolling()
        }
    }

    // MARK: - Title Row

    private var titleRow: some View {
        Text("Alerts")
            .font(DS.titleFont)
            .foregroundStyle(DS.textPrimary)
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
            .transition(.opacity.combined(with: .move(edge: .top)))
        } else if viewModel.connectionState == .disconnected {
            banner(
                title: "Not connected",
                subtitle: "Connect to view alerts",
                color: DS.textSecondary,
                icon: "wifi.slash",
                action: { Task { [serverID = viewModel.hostConfig.id] in await viewModel.connect(releasingHoldFor: serverID) } }
            )
            .transition(.opacity.combined(with: .move(edge: .top)))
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
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(color)
                    }
                }
            )
        }
    }

    // MARK: - Alerts Section

    private var alertsSection: some View {
        Group {
            if filteredAlerts.isEmpty {
                Card {
                    VStack(spacing: AppSpacing.m) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 40, weight: .semibold))
                            .foregroundStyle(DS.success)
                        Text("No Active Alerts")
                            .font(DS.titleFont)
                            .foregroundStyle(DS.textPrimary)
                        Text(emptyAlertsSubtitle)
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(AppSpacing.l)
                    .frame(maxWidth: .infinity)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            } else {
                Card {
                    VStack(spacing: 0) {
                        ForEach(filteredAlerts) { alert in
                            AlertCard(alert: alert) { selectedAlert = alert }
                            if alert.id != filteredAlerts.last?.id {
                                CardDivider()
                            }
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(DS.springSnappy, value: filteredAlerts.map(\.id))
    }

    // MARK: - Journal Access Card

    private var journalAccessCard: some View {
        Card {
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
                        .font(DS.rowSubtitleFont.weight(.medium))
                        .foregroundStyle(DS.textTertiary)
                        .buttonStyle(.plain)
                    } else if !isRootUser {
                        Button("Enable") {
                            attemptEnableRootAccess()
                        }
                        .font(DS.rowSubtitleFont.weight(.semibold))
                        .foregroundStyle(DS.textSecondary)
                        .buttonStyle(.plain)
                    }
                }
            )
        }
    }

    // MARK: - Journal Search

    private var journalSearchField: some View {
        HStack(spacing: AppSpacing.s + 2) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(DS.textTertiary)
                .font(.system(size: 16, weight: .semibold))
            TextField("Search services...", text: $searchText)
                .font(DS.inputFont)
                .foregroundStyle(DS.textPrimary)
            if !searchText.isEmpty {
                Button {
                    withAnimation(DS.springSnappy) { searchText = "" }
                } label: {
                    Label("Clear search", systemImage: "xmark.circle.fill")
                        .foregroundStyle(DS.textTertiary)
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                }
                .transition(.opacity.combined(with: .scale))
            }
        }
        .padding(.horizontal, AppSpacing.l - 2)
        .frame(height: 48)
        .background(
            DS.surfaceSecondary,
            in: RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppCornerRadius.control, style: .continuous)
                .stroke(DS.strokeSubtle, lineWidth: 1)
        )
        .animation(DS.springSnappy, value: searchText.isEmpty)
    }

    // MARK: - Service Journal Section

    @ViewBuilder
    private var serviceJournalSection: some View {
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
            Card {
                VStack(spacing: 0) {
                    ForEach(filteredServiceUnits) { service in
                        ServiceJournalRow(service: service) {
                            selectedService = service
                        }
                        if service.id != filteredServiceUnits.last?.id {
                            CardDivider()
                        }
                    }
                }
            }
        }
    }

    // MARK: - Computed Properties

    private var emptyAlertsSubtitle: String {
        switch alertFilter {
        case .all: return "Your system is running normally"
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
        Task {
            if let saved = await viewModel.getSudoPassword() {
                let success = await viewModel.enableJournalRoot(password: saved)
                await viewModel.refreshAlertsNow()
                await MainActor.run {
                    isEnablingRoot = false
                    if !success {
                        sudoPassword = ""
                        showRootPrompt = true
                    }
                }
            } else {
                await MainActor.run {
                    isEnablingRoot = false
                    showRootPrompt = true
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
        .frame(minHeight: DS.rowMinHeight)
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
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private var localActionsAvailable: Bool {
        viewModel.selectedServerID != nil
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: AppSpacing.m) {
            Text(alert.title)
                .font(DS.titleFont)
                .foregroundStyle(DS.textPrimary)
                .multilineTextAlignment(.leading)

            HStack(spacing: AppSpacing.s) {
                DSChip(text: alert.severity.rawValue.capitalized, style: severityStyle)
                DSChip(text: alert.categoryText, style: .tagAccent)
            }
        }
    }

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Status")
            Card {
                VStack(spacing: 0) {
                    CardRow(
                        title: "Current Status",
                        accessory: { DSChip(text: alert.statusLabel, style: statusStyle) }
                    )
                    CardDivider()
                    CardRow(title: "Service", value: alert.serviceName ?? "System")
                    CardDivider()
                    CardRow(title: "State", value: alert.currentServiceStateText)
                    CardDivider()
                    CardRow(
                        title: "First Seen",
                        value: alert.firstSeen.formatted(date: .abbreviated, time: .shortened))
                    CardDivider()
                    CardRow(
                        title: "Last Seen",
                        value: alert.lastSeen.formatted(date: .abbreviated, time: .shortened))
                    CardDivider()
                    CardRow(
                        title: "Occurrences", value: "\(alert.occurrenceCount)", isMonospaced: true)
                }
            }
        }
    }

    private var localStateSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Local actions")
            Card {
                VStack(spacing: 0) {
                    CardRow(title: "State", value: localStateSummary)
                    CardDivider()
                    CardRow(
                        title: "Acknowledge",
                        subtitle: "Keep visible, stop shouting.",
                        action: localActionsAvailable ? { acknowledgeAlert() } : nil,
                        accessory: {
                            if localActionsAvailable {
                                Image(systemName: "hand.thumbsup")
                                    .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                    .foregroundStyle(DS.accentPrimary)
                            }
                        }
                    )
                    CardDivider()
                    CardRow(
                        title: "Snooze 1h",
                        subtitle: "Hide for one hour on this phone.",
                        action: localActionsAvailable ? { snoozeAlert(for: 3600) } : nil,
                        accessory: {
                            if localActionsAvailable {
                                Image(systemName: "moon.zzz")
                                    .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                    .foregroundStyle(DS.accentPrimary)
                            }
                        }
                    )
                    CardDivider()
                    CardRow(
                        title: "Snooze 24h",
                        subtitle: "Hide for one day on this phone.",
                        action: localActionsAvailable ? { snoozeAlert(for: 86_400) } : nil,
                        accessory: {
                            if localActionsAvailable {
                                Image(systemName: "moon.zzz")
                                    .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                    .foregroundStyle(DS.accentPrimary)
                            }
                        }
                    )
                    if alert.localState != nil {
                        CardDivider()
                        CardRow(
                            title: "Clear",
                            subtitle: "Remove local ack or snooze.",
                            action: localActionsAvailable ? { clearAlertOverride() } : nil,
                            accessory: {
                                if localActionsAvailable {
                                    Image(systemName: "arrow.counterclockwise")
                                        .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                        .foregroundStyle(DS.textSecondary)
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    private var timelineSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Recent log lines")
            Card {
                VStack(alignment: .leading, spacing: AppSpacing.s) {
                    if alert.relatedLogs.isEmpty {
                        Text("No related lines.")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .padding(AppSpacing.l)
                    } else {
                        ForEach(alert.relatedLogs, id: \.self) { line in
                            Text(line)
                                .font(DS.codeFont)
                                .foregroundStyle(DS.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(AppSpacing.s + 2)
                                .background(
                                    DS.cardFillElevated,
                                    in: RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)
                                )
                        }
                        .padding(AppSpacing.l)
                    }
                }
            }
        }
    }

    private var rawLogSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Raw log")
            Card {
                VStack(alignment: .leading, spacing: AppSpacing.m) {
                    CardRow(
                        title: "Raw log output",
                        accessory: {
                            Button(showRawLog ? "Hide" : "Show") {
                                withAnimation(DS.springSnappy) {
                                    showRawLog.toggle()
                                }
                            }
                            .font(DS.rowSubtitleFont.weight(.semibold))
                            .foregroundStyle(DS.accentPrimary)
                        }
                    )
                    if showRawLog {
                        CardDivider()
                            .transition(.opacity)
                    }

                    if showRawLog {
                        Text(alert.rawLog.isEmpty ? "(empty)" : alert.rawLog)
                            .font(DS.codeFont)
                            .textSelection(.enabled)
                            .foregroundStyle(DS.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(AppSpacing.m)
                            .background(
                                DS.cardFillElevated,
                                in: RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous)
                            )
                            .padding(.horizontal, AppSpacing.l)
                            .padding(.bottom, AppSpacing.l)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .animation(DS.springSnappy, value: showRawLog)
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
                HStack(spacing: 6) {
                    DSChip(text: statusLabel, style: statusStyle)
                    Image(systemName: "chevron.right")
                        .font(.system(size: DS.trailingIconSize, weight: .semibold))
                        .foregroundStyle(DS.textTertiary)
                }
            }
        )
        .frame(minHeight: DS.rowMinHeight)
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DS.rowHorizontalPadding)
            .padding(.vertical, DS.rowVerticalPadding)
            .contentShape(Rectangle())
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
                    Button("Close") { dismiss() }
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
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            if !service.description.isEmpty {
                Text(service.description)
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
            }
            HStack(spacing: AppSpacing.s) {
                DSChip(text: statusLabel, style: statusStyle)
                Text(windowSummary)
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
            }
        }
    }

    private var journalSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Journal")
            pagingControls
            if isLoading {
                Card {
                    HStack(spacing: AppSpacing.s) {
                        ProgressView().controlSize(.small)
                        Text("Loading logs…")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                        Spacer()
                    }
                    .padding(AppSpacing.l)
                }
                .transition(.opacity)
            } else if let errorMessage {
                EmptyStateCard(
                    icon: "exclamationmark.triangle.fill",
                    title: "Unable to load logs",
                    subtitle: errorMessage
                )
                .transition(.opacity)
            } else if logs.isEmpty {
                EmptyStateCard(
                    icon: "doc.text.magnifyingglass",
                    title: "No recent logs",
                    subtitle: "No journal entries found for this service."
                )
                .transition(.opacity)
            } else {
                Card {
                    VStack(spacing: 0) {
                        ForEach(logs.indices, id: \.self) { index in
                            JournalLineRow(line: logs[index])
                            if index != logs.indices.last {
                                CardDivider()
                            }
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(DS.springSnappy, value: isLoading)
        .animation(DS.springSnappy, value: logs.count)
    }

    private var pagingControls: some View {
        HStack(spacing: AppSpacing.s) {
            Button("Older") {
                Task { await loadOlder() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isLoading)

            Button("Latest") {
                Task { await jumpToLatest() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isLoading || windowEnd == nil)

            Button("Newer") {
                Task { await loadNewer() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isLoading || windowEnd == nil)

            Spacer()

            Text(windowSummary)
                .font(DS.captionWeakFont)
                .foregroundStyle(DS.textTertiary)
        }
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
