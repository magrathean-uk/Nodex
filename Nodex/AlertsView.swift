import SwiftUI

struct AlertsView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var selectedAlert: AlertItem?
    @State private var selectedSSHLog: SSHLogEntry?
    @State private var selectedService: ServiceInfo?
    @State private var searchText = ""
    @State private var severityFilter: AlertSeverity?
    @State private var statusFilter: AlertStatusFilter = .active
    @State private var showRootPrompt = false
    @State private var sudoPassword = ""
    @State private var showRootError = false
    @State private var rootErrorMessage = ""
    @State private var isEnablingRoot = false
    
    var body: some View {
        ScreenScaffold {
            header
            if viewModel.connectionState != .connected {
                connectionBanner
            }
            rootAccessCard
            SearchField(placeholder: "Search alerts, services, commands", text: $searchText)
            filters
            alertsSection
            sshSection
            serviceJournalSection
        }
        .navigationTitle("Alerts")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selectedAlert) { alert in
            AlertDetailView(alert: alert)
        }
        .sheet(item: $selectedSSHLog) { log in
            SSHLogDetailView(entry: log)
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
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("All severities") { severityFilter = nil }
                    Divider()
                    Button("Critical") { severityFilter = .critical }
                    Button("Warning") { severityFilter = .warning }
                    Button("Info") { severityFilter = .info }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
            }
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
    
    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Failed services and critical system warnings")
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
        }
    }

    private var rootAccessCard: some View {
        Card {
            CardRow(
                title: "Journal access",
                subtitle: rootAccessSubtitle,
                leadingIcon: effectiveRootAccess ? "lock.shield.fill" : "lock.fill",
                leadingIconColor: effectiveRootAccess ? DS.accent : DS.textSecondary,
                accessory: {
                    if isEnablingRoot {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Toggle("", isOn: rootToggleBinding)
                            .labelsHidden()
                            .tint(DS.accent)
                            .disabled(isRootUser || isEnablingRoot)
                    }
                }
            )
        }
    }
    
    @ViewBuilder
    private var connectionBanner: some View {
        Group {
            if case .error(let message) = viewModel.connectionState {
                banner(
                    title: "Connection Error",
                    subtitle: message,
                    color: DS.destructive,
                    icon: "exclamationmark.triangle.fill",
                    action: viewModel.isReconnecting ? nil : { Task { await viewModel.retryConnection() } }
                )
            } else if viewModel.connectionState == .disconnected {
                banner(
                    title: "Not connected",
                    subtitle: "Connect to view alerts",
                    color: .secondary,
                    icon: "wifi.slash",
                    action: { Task { await viewModel.connect() } }
                )
            }
        }
    }
    
    func banner(title: String, subtitle: String, color: Color, icon: String, action: (() -> Void)? = nil) -> some View {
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
    
    private var filters: some View {
        DSSegmentedControl(selection: $statusFilter, options: AlertStatusFilter.allCases) { filter in
            switch filter {
            case .active: return "Active \(alertCounts.active)"
            case .resolved: return "Resolved \(alertCounts.resolved)"
            case .all: return "All \(alertCounts.all)"
            }
        }
    }
    
    private var alertsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Alerts \(alertCounts.active) active • \(alertCounts.resolved) resolved")
            if filteredAlerts.isEmpty {
                EmptyStateCard(
                    icon: "checkmark.seal.fill",
                    title: emptyAlertsTitle,
                    subtitle: emptyAlertsSubtitle
                )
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
            }
        }
    }
    
    private var sshSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Recent Commands")
            if filteredSSHLogs.isEmpty {
                EmptyStateCard(
                    icon: "terminal",
                    title: "No SSH commands recorded",
                    subtitle: "Commands you run over SSH will appear here."
                )
            } else {
                Card {
                    VStack(spacing: 0) {
                        ForEach(filteredSSHLogs) { entry in
                            SSHLogRow(entry: entry)
                                .contentShape(Rectangle())
                                .onTapGesture { selectedSSHLog = entry }

                            if entry.id != filteredSSHLogs.last?.id {
                                CardDivider()
                            }
                        }
                    }
                }
            }
        }
    }
    
    private var serviceJournalSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Service Journal")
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
                subtitle: searchText.isEmpty ? "No systemd services detected." : "Try a different search."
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
    
    private var alertCounts: (active: Int, resolved: Int, all: Int) {
        let active = viewModel.alerts.filter { !$0.isResolved }.count
        let resolved = viewModel.alerts.filter { $0.isResolved }.count
        return (active, resolved, viewModel.alerts.count)
    }

    private var emptyAlertsTitle: String {
        switch statusFilter {
        case .active: return "No active alerts"
        case .resolved: return "No resolved alerts yet"
        case .all: return "No alerts found"
        }
    }

    private var emptyAlertsSubtitle: String {
        switch statusFilter {
        case .active: return "Everything looks healthy right now."
        case .resolved: return "Resolved alerts stay here for 72 hours."
        case .all: return "Nothing to show in the last 72 hours."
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

    private var rootToggleBinding: Binding<Bool> {
        Binding(
            get: { effectiveRootAccess },
            set: { newValue in
                if newValue {
                    if isRootUser {
                        Task { await viewModel.refreshAlertsNow() }
                    } else {
                        showRootPrompt = true
                    }
                } else {
                    if isRootUser {
                        return
                    }
                    viewModel.disableJournalRoot()
                    Task { await viewModel.refreshAlertsNow() }
                }
            }
        )
    }
    
    private var filteredAlerts: [AlertItem] {
        viewModel.alerts.filter { alert in
            let matchesSeverity = severityFilter == nil || alert.severity == severityFilter
            let matchesSearch = searchText.isEmpty ||
            alert.title.localizedCaseInsensitiveContains(searchText) ||
            (alert.serviceName?.localizedCaseInsensitiveContains(searchText) ?? false) ||
            alert.message.localizedCaseInsensitiveContains(searchText)
            let matchesStatus: Bool
            switch statusFilter {
            case .all: matchesStatus = true
            case .active: matchesStatus = !alert.isResolved
            case .resolved: matchesStatus = alert.isResolved
            }
            return matchesSeverity && matchesSearch && matchesStatus
        }
        .sorted { $0.lastSeen > $1.lastSeen }
    }
    
    private var filteredServiceUnits: [ServiceInfo] {
        let sorted = viewModel.services.sorted { $0.name < $1.name }
        guard !searchText.isEmpty else { return sorted }
        return sorted.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            $0.description.localizedCaseInsensitiveContains(searchText)
        }
    }
    
    private var filteredSSHLogs: [SSHLogEntry] {
        let filtered = viewModel.sshLogs.filter { entry in
            guard !searchText.isEmpty else { return true }
            return entry.command.localizedCaseInsensitiveContains(searchText) ||
            entry.content.localizedCaseInsensitiveContains(searchText)
        }
        return filtered.sorted { $0.timestamp > $1.timestamp }.prefix(10).map { $0 }
    }
}

private enum AlertStatusFilter: CaseIterable {
    case active
    case resolved
    case all
}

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
        switch alert.severity {
        case .critical: return "exclamationmark.triangle.fill"
        case .warning: return "exclamationmark.circle.fill"
        case .info: return "info.circle.fill"
        }
    }
    
    private var iconColor: Color {
        switch alert.severity {
        case .critical: return DS.destructive
        case .warning: return DS.warning
        case .info: return DS.accent
        }
    }

    private var statusChipStyle: DSChipStyle {
        switch alert.currentServiceState {
        case .failed: return .statusDanger
        case .running: return .statusSuccess
        case .stopped: return .statusNeutral
        case .other: return alert.isResolved ? .statusNeutral : .statusWarning
        }
    }
}

private struct AlertDetailView: View {
    let alert: AlertItem
    @Environment(\.dismiss) private var dismiss
    
    @State private var showRawLog = false
    
    var body: some View {
        NavigationStack {
            ScreenScaffold {
                header
                statusSection
                timelineSection
                rawLogSection
            }
            .navigationTitle("Alert Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
    
    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(alert.title)
                .font(DS.titleFont)
                .foregroundStyle(DS.textPrimary)
                .multilineTextAlignment(.leading)
            
            HStack(spacing: 8) {
                DSChip(text: alert.severity.rawValue.capitalized, style: severityStyle)
                DSChip(text: alert.categoryText, style: .tagAccent)
            }
        }
    }
    
    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 8) {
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
                    CardRow(title: "First Seen", value: alert.firstSeen.formatted(date: .abbreviated, time: .shortened))
                    CardDivider()
                    CardRow(title: "Last Seen", value: alert.lastSeen.formatted(date: .abbreviated, time: .shortened))
                    CardDivider()
                    CardRow(title: "Occurrences", value: "\(alert.occurrenceCount)", isMonospaced: true)
                }
            }
        }
    }
    
    private var timelineSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Recent log lines")
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    if alert.relatedLogs.isEmpty {
                        Text("No related lines.")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .padding(DS.cardPadding)
                    } else {
                        ForEach(alert.relatedLogs, id: \.self) { line in
                            Text(line)
                                .font(DS.codeFont)
                                .foregroundStyle(DS.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(DS.cardFillElevated, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .padding(DS.cardPadding)
                    }
                }
            }
        }
    }
    
    private var rawLogSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Raw log")
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    CardRow(
                        title: "Raw log output",
                        accessory: {
                            Button(showRawLog ? "Hide" : "Show") {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    showRawLog.toggle()
                                }
                            }
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.accent)
                        }
                    )
                    if showRawLog {
                        CardDivider()
                    }
                    
                    if showRawLog {
                        Text(alert.rawLog.isEmpty ? "(empty)" : alert.rawLog)
                            .font(DS.codeFont)
                            .textSelection(.enabled)
                            .foregroundStyle(DS.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(DS.cardFillElevated, in: RoundedRectangle(cornerRadius: 10))
                            .padding(.horizontal, DS.cardPadding)
                            .padding(.bottom, DS.cardPadding)
                    }
                }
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
        switch alert.currentServiceState {
        case .failed: return .statusDanger
        case .running: return .statusSuccess
        case .stopped: return .statusNeutral
        case .other: return alert.isResolved ? .statusNeutral : .statusWarning
        }
    }
}

private extension AlertItem {
    var categoryText: String {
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
    
    var currentServiceStateText: String {
        switch currentServiceState {
        case .running: return "Running"
        case .failed: return "Failed"
        case .stopped: return "Stopped"
        case .other(let text): return text.capitalized
        }
    }
}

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

private struct SSHLogRow: View {
    let entry: SSHLogEntry

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            directionBadge
            
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.command)
                    .font(DS.codeEmphasisFont)
                    .foregroundStyle(DS.textPrimary)
                    .lineLimit(1)
                
                if !entry.content.isEmpty {
                    Text(entry.content)
                        .font(DS.codeFont)
                        .foregroundStyle(DS.textSecondary)
                        .lineLimit(1)
                }
                
                HStack(spacing: 6) {
                    Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                    if let duration = entry.duration {
                        Text("• \(String(format: "%.2fs", duration))")
                    }
                    if let error = entry.error {
                        Text("• \(error)")
                            .foregroundStyle(DS.destructive)
                    }
                }
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
            }
            
            Spacer()
            
            Image(systemName: "chevron.right")
                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                .foregroundStyle(DS.textTertiary)
                .padding(.top, 4)
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
        .contentShape(Rectangle())
    }

    private var directionBadge: some View {
        Text(entry.direction.rawValue)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(badgeColor.opacity(0.2), in: RoundedRectangle(cornerRadius: 5))
            .foregroundStyle(badgeColor)
    }

    private var badgeColor: Color {
        switch entry.direction {
        case .sent: return DS.accent
        case .received: return DS.success
        case .error: return DS.destructive
        }
    }
}

private struct ServiceJournalView: View {
    let service: ServiceInfo
    @EnvironmentObject private var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var logs: [String] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScreenScaffold {
                header
                journalSection
            }
            .navigationTitle(service.name)
            .navigationBarTitleDisplayMode(.inline)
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
        VStack(alignment: .leading, spacing: 8) {
            if !service.description.isEmpty {
                Text(service.description)
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
            }
            HStack(spacing: 8) {
                DSChip(text: statusLabel, style: statusStyle)
                Text("Last 200 journal entries")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
            }
        }
    }

    private var journalSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Journal")
            if isLoading {
                Card {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading logs…")
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                        Spacer()
                    }
                    .padding(DS.cardPadding)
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
            }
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
            logs = try await viewModel.fetchServiceJournal(serviceName: service.name, lines: 200)
        } catch {
            logs = []
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

private struct SSHLogDetailView: View {
    let entry: SSHLogEntry
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScreenScaffold {
                commandSection
                outputSection
            }
            .navigationTitle("Command Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: formattedEntry)
                }
            }
        }
    }

    private var commandSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Command Details")
            Card {
                VStack(spacing: 0) {
                    commandRow(label: "Command", value: entry.command, isMonospaced: true)
                    CardDivider()
                    CardRow(title: "Direction", value: entry.direction.rawValue)
                    CardDivider()
                    CardRow(title: "Time", value: entry.timestamp.formatted(date: .abbreviated, time: .standard))
                    if let duration = entry.duration {
                        CardDivider()
                        CardRow(title: "Duration", value: String(format: "%.3f seconds", duration), isMonospaced: true)
                    }
                    if let error = entry.error {
                        CardDivider()
                        CardRow(
                            title: "Error",
                            accessory: {
                                Text(error)
                                    .font(DS.rowTitleFont)
                                    .foregroundStyle(DS.destructive)
                            }
                        )
                    }
                }
            }
        }
    }
    
    private var outputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Output")
            Card {
                    Text(entry.content.isEmpty ? "(no output)" : entry.content)
                    .font(DS.codeFont)
                    .textSelection(.enabled)
                    .foregroundStyle(DS.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DS.cardPadding)
            }
        }
    }
    
    private func commandRow(label: String, value: String, isMonospaced: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
            Text(value)
                .font(isMonospaced ? DS.codeFont : DS.rowTitleFont)
                .foregroundStyle(DS.textPrimary)
                .lineLimit(2)
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
    }

    private var formattedEntry: String {
        """
        SSH Log Entry
        Command: \(entry.command)
        Direction: \(entry.direction.rawValue)
        Timestamp: \(entry.timestamp.formatted())
        Duration: \(entry.duration.map { String(format: "%.3fs", $0) } ?? "N/A")
        Error: \(entry.error ?? "None")
        
        Output:
        \(entry.content)
        """
    }
}
