import SwiftUI

struct AlertsView: View {
    @EnvironmentObject private var viewModel: AppViewModel
    @State private var selectedAlert: AlertItem?
    @State private var selectedSSHLog: SSHLogEntry?
    @State private var searchText = ""
    @State private var severityFilter: AlertSeverity?
    @State private var statusFilter: AlertStatusFilter = .active
    
    var body: some View {
        AppShell {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    header
                    
                    if viewModel.connectionState != .connected {
                        connectionBanner
                    }
                    
                    filters
                    
                    alertsSection
                    
                    sshSection
                    
                    logsSection
                }
                .padding(.horizontal, 16)
            }
        }
        .navigationTitle("Alerts")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search alerts, logs")
        .sheet(item: $selectedAlert) { alert in
            AlertDetailView(alert: alert)
        }
        .sheet(item: $selectedSSHLog) { log in
            SSHLogDetailView(entry: log)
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
        .hapticRefreshable { await viewModel.refreshAlertsNow() }
        .onAppear { viewModel.startAlertsPolling() }
        .onDisappear { viewModel.stopAlertsPolling() }
    }
    
    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Failed services and critical system warnings")
                .font(AppTypography.subheadline)
                .foregroundStyle(.secondary)
        }
    }
    
    @ViewBuilder
    private var connectionBanner: some View {
        Group {
            if case .error(let message) = viewModel.connectionState {
                banner(
                    title: "Connection Error",
                    subtitle: message,
                    color: .semanticRed,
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
        GlassCard(padding: 12) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(color)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(AppTypography.headline)
                    Text(subtitle)
                        .font(AppTypography.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                if let action {
                    Button("Retry", action: action)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(color)
                }
            }
        }
    }
    
    private var filters: some View {
        AppSegmentedControl(selection: $statusFilter, options: AlertStatusFilter.allCases) { filter in
            switch filter {
            case .active: return "Active"
            case .resolved: return "Resolved"
            case .all: return "All"
            }
        }
    }
    
    private var alertsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Alerts (\(activeCountLabel))")
                .font(AppTypography.headline)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            
            if filteredAlerts.isEmpty {
                GlassCard {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(Color.semanticGreen)
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("No alerts found")
                                .font(AppTypography.headline)
                            Text("Everything looks healthy right now.")
                                .font(AppTypography.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
            } else {
                ForEach(filteredAlerts) { alert in
                    AlertCard(alert: alert)
                        .onTapGesture { selectedAlert = alert }
                }
            }
        }
    }
    
    private var sshSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recent Commands")
                .font(AppTypography.headline)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            
            GlassCard(padding: 0) {
                VStack(spacing: 0) {
                    if filteredSSHLogs.isEmpty {
                        Text("No SSH commands recorded.")
                            .font(AppTypography.caption)
                            .foregroundStyle(.secondary)
                            .padding(16)
                    } else {
                        ForEach(filteredSSHLogs) { entry in
                            SSHLogRow(entry: entry)
                                .contentShape(Rectangle())
                                .onTapGesture { selectedSSHLog = entry }
                            
                            if entry.id != filteredSSHLogs.last?.id {
                                Divider().background(Color.white.opacity(0.1))
                            }
                        }
                    }
                }
            }
        }
    }
    
    private var logsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Journal Logs")
                .font(AppTypography.headline)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            
            GlassCard(padding: 0) {
                VStack(spacing: 0) {
                    if filteredLogs.isEmpty {
                        Text("No logs matching search.")
                            .font(AppTypography.caption)
                            .foregroundStyle(.secondary)
                            .padding(16)
                    } else {
                        ForEach(filteredLogs.prefix(50)) { log in
                            LogRow(event: log)
                            
                            if log.id != filteredLogs.prefix(50).last?.id {
                                Divider().background(Color.white.opacity(0.1))
                            }
                        }
                    }
                }
            }
        }
    }
    
    private var activeCountLabel: String {
        let count = viewModel.alerts.filter { !$0.isResolved }.count
        return "\(count)"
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
    }
    
    private var filteredLogs: [LogEvent] {
        viewModel.logEvents.filter { event in
            let matchesSeverity = severityFilter == nil || event.severity == severityFilter
            guard matchesSeverity else { return false }
            if searchText.isEmpty { return true }
            return event.message.localizedCaseInsensitiveContains(searchText) ||
            (event.sourceService?.localizedCaseInsensitiveContains(searchText) ?? false)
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
    
    var body: some View {
        GlassCard(padding: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: iconName)
                    .foregroundStyle(iconColor)
                    .font(.title3)
                
                VStack(alignment: .leading, spacing: 4) {
                    Text(alert.title)
                        .font(AppTypography.headline)
                        .lineLimit(2)
                    
                    HStack(spacing: 6) {
                        Text(alert.serviceName ?? "System")
                        Text("•")
                        Text(alert.lastSeen.formatted(date: .abbreviated, time: .shortened))
                    }
                    .font(AppTypography.caption)
                    .foregroundStyle(.secondary)
                }
                
                Spacer()
                
                Chip(text: alert.statusLabel, color: statusColor)
            }
        }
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
        case .critical: return .semanticRed
        case .warning: return .semanticYellow
        case .info: return .semanticBlue
        }
    }
    
    private var statusColor: Color {
        switch alert.currentServiceState {
        case .failed: return .semanticRed
        case .running: return .semanticGreen
        case .stopped: return .secondary
        case .other: return alert.isResolved ? .secondary : .semanticYellow
        }
    }
}

private struct AlertDetailView: View {
    let alert: AlertItem
    @Environment(\.dismiss) private var dismiss
    
    @State private var showRawLog = false
    
    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        statusCard
                        timelineCard
                        rawLogCard
                    }
                    .padding()
                }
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
                .font(AppTypography.title3)
                .foregroundStyle(.white)
                .multilineTextAlignment(.leading)
            
            HStack(spacing: 8) {
                Chip(text: alert.severity.rawValue.capitalized, color: severityColor)
                Chip(text: alert.categoryText, color: .semanticBlue)
            }
        }
    }
    
    private var statusCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Status")
                        .font(AppTypography.headline)
                    Spacer()
                    Chip(text: alert.statusLabel, color: statusColor)
                }
                
                Divider().background(Color.white.opacity(0.1))
                
                infoRow(label: "Service", value: alert.serviceName ?? "System")
                infoRow(label: "State", value: alert.currentServiceStateText)
                infoRow(label: "First Seen", value: alert.firstSeen.formatted(date: .abbreviated, time: .shortened))
                infoRow(label: "Last Seen", value: alert.lastSeen.formatted(date: .abbreviated, time: .shortened))
                infoRow(label: "Occurrences", value: "\(alert.occurrenceCount)")
            }
        }
    }
    
    private func infoRow(label: String, value: String) -> some View {
        HStack {
            Text(label).font(AppTypography.caption).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(AppTypography.subheadline).foregroundStyle(.primary)
        }
    }
    
    private var timelineCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Recent log lines")
                    .font(AppTypography.headline)
                
                if alert.relatedLogs.isEmpty {
                    Text("No related lines.")
                        .font(AppTypography.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(alert.relatedLogs, id: \.self) { line in
                            Text(line)
                                .font(AppTypography.code)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(Color.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
            }
        }
    }
    
    private var rawLogCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Raw log")
                        .font(AppTypography.headline)
                    Spacer()
                    Button(showRawLog ? "Hide" : "Show") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showRawLog.toggle()
                        }
                    }
                    .font(AppTypography.caption)
                }
                
                if showRawLog {
                    Text(alert.rawLog.isEmpty ? "(empty)" : alert.rawLog)
                        .font(AppTypography.code)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }
    
    private var severityColor: Color {
        switch alert.severity {
        case .critical: return .semanticRed
        case .warning: return .semanticYellow
        case .info: return .semanticBlue
        }
    }
    
    private var statusColor: Color {
        switch alert.currentServiceState {
        case .failed: return .semanticRed
        case .running: return .semanticGreen
        case .stopped: return .secondary
        case .other: return alert.isResolved ? .secondary : .semanticYellow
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

private struct LogRow: View {
    let event: LogEvent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: iconName)
                    .foregroundStyle(tint)
                    .font(.caption)
                
                Text(event.timestamp.formatted(date: .omitted, time: .standard))
                    .font(AppTypography.caption2)
                    .foregroundStyle(.secondary)
                
                Spacer()
                
                if let source = event.sourceService {
                    Chip(text: source, color: .semanticBlue)
                        .scaleEffect(0.8)
                }
            }
            Text(event.message)
                .font(AppTypography.caption)
                .foregroundStyle(.primary)
                .lineLimit(3)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
    }

    private var iconName: String {
        switch event.severity {
        case .critical: return "flame.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private var tint: Color {
        switch event.severity {
        case .critical: return .semanticRed
        case .warning: return .semanticYellow
        case .info: return .semanticBlue
        }
    }
}

private struct SSHLogRow: View {
    let entry: SSHLogEntry

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            directionBadge
            
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.command)
                    .font(AppTypography.code)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                
                if !entry.content.isEmpty {
                    Text(entry.content)
                        .font(AppTypography.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                
                HStack(spacing: 8) {
                    Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                    if let duration = entry.duration {
                        Text("• \(String(format: "%.2fs", duration))")
                    }
                    if let error = entry.error {
                        Text("• \(error)")
                            .foregroundStyle(Color.semanticRed)
                    }
                }
                .font(AppTypography.caption2)
                .foregroundStyle(.secondary)
            }
            
            Spacer()
            
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.secondary.opacity(0.5))
                .padding(.top, 4)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
    }

    private var directionBadge: some View {
        Text(entry.direction.rawValue)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(badgeColor.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(badgeColor)
    }

    private var badgeColor: Color {
        switch entry.direction {
        case .sent: return .semanticBlue
        case .received: return .semanticGreen
        case .error: return .semanticRed
        }
    }
}

private struct SSHLogDetailView: View {
    let entry: SSHLogEntry
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        GlassCard(padding: 16) {
                            VStack(alignment: .leading, spacing: 12) {
                                LabeledContent("Command") {
                                    Text(entry.command).font(AppTypography.code)
                                }
                                LabeledContent("Direction", value: entry.direction.rawValue)
                                LabeledContent("Time", value: entry.timestamp.formatted(date: .abbreviated, time: .standard))
                                if let duration = entry.duration {
                                    LabeledContent("Duration", value: String(format: "%.3f seconds", duration))
                                }
                                if let error = entry.error {
                                    LabeledContent("Error") {
                                        Text(error).foregroundStyle(Color.semanticRed)
                                    }
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Output")
                                .font(AppTypography.headline)
                                .padding(.leading, 4)
                            
                            GlassCard(padding: 12) {
                                Text(entry.content.isEmpty ? "(no output)" : entry.content)
                                    .font(AppTypography.code)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding()
                }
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
