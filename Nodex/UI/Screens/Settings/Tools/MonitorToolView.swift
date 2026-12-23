import Foundation
import NodexCore
import SwiftUI

enum MonitorToolKind: CaseIterable, Hashable {
    case logs
    case processes
    case storage
    case security
    case discovery
    case anomalies
    case uptime
    case dockerLogs
    case integrations
    case shortcuts

    var title: String {
        switch self {
        case .logs: return "Log Explorer"
        case .processes: return "Processes"
        case .storage: return "Storage Health"
        case .security: return "Security & Updates"
        case .discovery: return "Discovery"
        case .anomalies: return "Anomalies"
        case .uptime: return "Uptime Checks"
        case .dockerLogs: return "Docker Logs"
        case .integrations: return "Integrations"
        case .shortcuts: return "Shortcuts"
        }
    }

    var subtitle: String {
        switch self {
        case .logs: return "Search journal output by service, level, and text."
        case .processes: return "Inspect CPU and memory-heavy processes."
        case .storage: return "Check disk space, inodes, SMART, RAID, and filesystem errors."
        case .security: return "Review updates, reboot state, open ports, and SSH failures."
        case .discovery: return "Find common services, containers, databases, and caches."
        case .anomalies: return "Compare current metrics with local history."
        case .uptime: return "Run HTTP, TCP, DNS, and ping checks."
        case .dockerLogs: return "Search container logs by ID or name."
        case .integrations: return "Read local Prometheus, Glances, or Netdata endpoints."
        case .shortcuts: return "Refresh the local shortcut catalog."
        }
    }

    var icon: String {
        switch self {
        case .logs: return "doc.text.magnifyingglass"
        case .processes: return "cpu"
        case .storage: return "internaldrive"
        case .security: return "shield.lefthalf.filled"
        case .discovery: return "scope"
        case .anomalies: return "waveform.path.ecg"
        case .uptime: return "network"
        case .dockerLogs: return "shippingbox"
        case .integrations: return "point.3.connected.trianglepath.dotted"
        case .shortcuts: return "link"
        }
    }
}

private enum LogSeverityFilter: String, CaseIterable, Hashable {
    case all
    case info
    case warning
    case critical

    init(_ severity: LogExplorerSeverity) {
        switch severity {
        case .info:
            self = .info
        case .warning:
            self = .warning
        case .critical:
            self = .critical
        }
    }

    var label: String {
        switch self {
        case .all: return "All"
        case .info: return "Info"
        case .warning: return "Warn"
        case .critical: return "Crit"
        }
    }

    var requestSeverity: LogExplorerSeverity? {
        switch self {
        case .all: return nil
        case .info: return .info
        case .warning: return .warning
        case .critical: return .critical
        }
    }
}

struct MonitorToolView: View {
    let kind: MonitorToolKind
    let settings: SettingsState
    let initialAutoRun: Bool
    @State private var output = ""
    @State private var outputAt: Date?
    @State private var outputServerName: String?
    @State private var requests = ShareRequestTracker()
    @State private var isWorking = false
    /// What the newest log run asked for: the log shown, or the one being fetched in its place.
    @State private var logScope: LogReadScope?
    @State private var service = ""
    @State private var search = ""
    @State private var logWindowMinutes = 120.0
    @State private var logWindowEnd: Date?
    @State private var logSeverity: LogSeverityFilter = .all
    @State private var containerID = ""
    @State private var processSort: NodexCore.ProcessSort = .cpu
    @State private var limit = 40.0
    @State private var didAutoRun = false

    init(kind: MonitorToolKind, settings: SettingsState, initialAutoRun: Bool = false) {
        self.kind = kind
        self.settings = settings
        self.initialAutoRun = initialAutoRun
    }

    var body: some View {
        ScreenScaffold(title: kind.title, subtitle: kind.subtitle) {
            controls
            if showsSavedSearches {
                savedSearchesSection
            }
            if !output.isEmpty, let outputAt {
                ToolOutputCard(
                    title: resultTitle, output: output, completedAt: outputAt)
            }
        }
        .task {
            guard initialAutoRun, !didAutoRun else { return }
            didAutoRun = true
            await run()
        }
        // A stepped window reads the log again once the stepping stops; the first run stays on demand.
        .task(id: logWindowMinutes) {
            guard isLogWindowUnread else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, isLogWindowUnread else { return }
            // Its own task, so a further step never cancels a run that has started.
            Task { await readLog() }
        }
        .onChange(of: settings.selectedServerID) { _, serverID in
            // A result, shown or still on its way, belongs to the server it was read from.
            _ = requests.begin(serverID: serverID)
            output = ""
            outputAt = nil
            logScope = nil
            isWorking = false
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await run() }
                } label: {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "play.circle")
                    }
                }
                .disabled(isWorking || (kind == .dockerLogs && containerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                .accessibilityLabel("Run \(kind.title)")
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch kind {
        case .logs:
            Card {
                TextField("Service", text: $service)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .dsInputField()
                TextField("Search", text: $search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .dsInputField()
                    .submitLabel(.search)
                    .onSubmit { Task { await readLog() } }
                AppSegmentedControl(
                    selection: $logSeverity,
                    options: LogSeverityFilter.allCases
                ) { $0.label }
                Stepper("Window \(Int(logWindowMinutes)) minutes", value: $logWindowMinutes, in: 30...720, step: 30)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: logWindowMinutes)
                HStack(spacing: AppSpacing.s) {
                    Button("Older") {
                        shiftLogWindowOlder()
                        Task { await run() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isWorking)

                    Button("Latest") {
                        logWindowEnd = nil
                        Task { await run() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isWorking || logWindowEnd == nil)

                    Button("Newer") {
                        shiftLogWindowNewer()
                        Task { await run() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isWorking || logWindowEnd == nil)

                    Spacer()

                    Text((logScope ?? selectedLogScope).window)
                        .font(DS.captionWeakFont)
                        .foregroundStyle(DS.textTertiary)
                }
                runButton
            }
        case .processes:
            Card {
                AppSegmentedControl(
                    selection: $processSort,
                    options: [.cpu, .memory, .pid]
                ) { option in
                    switch option {
                    case .cpu:    return "CPU"
                    case .memory: return "Memory"
                    case .pid:    return "PID"
                    }
                }
                Stepper("Limit \(Int(limit))", value: $limit, in: 10...120, step: 10)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: limit)
                runButton
            }
        case .dockerLogs:
            Card {
                TextField("Container", text: $containerID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .dsInputField()
                TextField("Search", text: $search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .dsInputField()
                    .submitLabel(.search)
                    .onSubmit { Task { await readLog() } }
                Stepper("Window \(Int(logWindowMinutes)) minutes", value: $logWindowMinutes, in: 30...720, step: 30)
                    .contentTransition(.numericText())
                    .animation(DS.valueChange, value: logWindowMinutes)
                runButton
                    .disabled(containerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        default:
            Card {
                CardRow(
                    title: "Run",
                    subtitle: kind.subtitle,
                    leadingIcon: kind.icon,
                    leadingIconColor: DS.accentPrimary,
                    action: { Task { await run() } },
                    accessory: { if isWorking { ProgressView().controlSize(.small) } }
                )
            }
        }
    }

    private var showsSavedSearches: Bool {
        kind == .logs || kind == .dockerLogs
    }

    private var savedLogSearches: [SavedLogSearch] {
        switch kind {
        case .logs:
            return settings.savedLogSearches(for: .journal)
        case .dockerLogs:
            return settings.savedLogSearches(for: .dockerLogs)
        default:
            return []
        }
    }

    private var savedSearchesSection: some View {
        Card(
            title: "Saved Searches",
            footer: savedLogSearches.isEmpty ? "Save repeat log hunts and rerun them in one tap." : nil
        ) {
            ForEach(savedLogSearches) { savedSearch in
                Button {
                    apply(savedSearch)
                } label: {
                    Label(savedSearch.name, systemImage: "magnifyingglass")
                }
                .swipeActions {
                    Button("Delete", role: .destructive) {
                        settings.deleteLogSearch(savedSearch.id)
                    }
                }
                .contextMenu {
                    Button("Delete", role: .destructive) {
                        settings.deleteLogSearch(savedSearch.id)
                    }
                }
            }
            Button {
                saveCurrentSearch()
            } label: {
                Label("Save Current Search", systemImage: "plus.circle")
            }
            .disabled(!canSaveCurrentSearch)
        }
    }

    private var runButton: some View {
        Button {
            Task { await run() }
        } label: {
            LabeledContent {
                if isWorking {
                    ProgressView()
                }
            } label: {
                Label(isWorking ? "Running…" : "Run", systemImage: "play.fill")
            }
        }
        .disabled(isWorking)
    }

    /// Reads the log for a submitted search or a settled window; a container log needs its container first.
    private func readLog() async {
        guard canSaveCurrentSearch else { return }
        await run()
    }

    private var resultTitle: String {
        var title = outputServerName.map { "Result for \($0)" } ?? "Result"
        if let logScope { title += ", \(logScope.summary)" }
        return title
    }

    private func run() async {
        // Only the newest run may show its result: a submitted search, a settled window or a second saved
        // search may start while a run is in flight, and any of them may finish last.
        let token = requests.begin(serverID: settings.selectedServerID)
        isWorking = true
        // An earlier result is cleared while the next one runs, so it cannot pass for a fresh success.
        output = ""
        let scope = selectedLogScope
        logScope = showsSavedSearches ? scope : nil
        let result: String
        switch kind {
        case .logs:
            result = await settings.fetchLogExplorer(
                LogExplorerRequest(
                    minutesBack: scope.minutes,
                    lines: 1_000,
                    severity: logSeverity.requestSeverity,
                    service: service.isEmpty ? nil : service,
                    search: scope.search,
                    windowEnd: logWindowEnd
                )
            )
        case .processes:
            result = await settings.fetchProcessInspector(sort: processSort, limit: Int(limit))
        case .storage:
            result = await settings.fetchStorageHealth()
        case .security:
            result = await settings.fetchSecurityUpdateReport()
        case .discovery:
            result = await settings.fetchAutoDiscoveryReport()
        case .anomalies:
            result = settings.anomalyReport()
        case .uptime:
            result = await settings.runUptimeChecks(defaultUptimeChecks())
        case .dockerLogs:
            result = await settings.fetchDockerLogExplorer(
                containerID: containerID,
                lines: 1_000,
                sinceMinutes: scope.minutes,
                search: scope.search
            )
        case .integrations:
            result = await settings.fetchIntegrationMetrics()
        case .shortcuts:
            result = settings.shortcutCatalogReport()
        }
        guard requests.isCurrent(token), token.serverID == settings.selectedServerID else { return }
        isWorking = false
        output = result
        outputAt = Date()
        // The shortcut catalogue covers every server; any other result is about this one.
        outputServerName = kind == .shortcuts
            ? nil : settings.servers.first { $0.id == token.serverID }?.displayName
    }

    private func defaultUptimeChecks() -> [UptimeCheck] {
        [
            .tcp(id: UUID(), name: "SSH", host: "127.0.0.1", port: 22, enabled: true),
            .http(id: UUID(), name: "Local HTTP", url: "http://127.0.0.1/", expectedStatus: 200, enabled: true),
            .dns(id: UUID(), name: "DNS", host: "example.com", resolver: nil, enabled: true),
            .ping(id: UUID(), name: "Gateway", host: "1.1.1.1", enabled: true)
        ]
    }

    private var effectiveLogWindowEnd: Date {
        logWindowEnd ?? Date()
    }

    /// The window and search the controls ask for now; the shown log keeps the `logScope` it was read with.
    private var selectedLogScope: LogReadScope {
        LogReadScope(
            minutes: Int(logWindowMinutes), end: effectiveLogWindowEnd, search: search.isEmpty ? nil : search)
    }

    private var isLogWindowUnread: Bool {
        guard let logScope else { return false }
        return logScope.minutes != Int(logWindowMinutes)
    }

    private func shiftLogWindowOlder() {
        logWindowEnd = effectiveLogWindowEnd.addingTimeInterval(-Double(Int(logWindowMinutes) * 60))
    }

    private func shiftLogWindowNewer() {
        guard let logWindowEnd else { return }
        let candidate = logWindowEnd.addingTimeInterval(Double(Int(logWindowMinutes) * 60))
        self.logWindowEnd = candidate >= Date() ? nil : candidate
    }

    private var canSaveCurrentSearch: Bool {
        switch kind {
        case .logs:
            return true
        case .dockerLogs:
            return !containerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default:
            return false
        }
    }

    private func saveCurrentSearch() {
        let savedSearch: SavedLogSearch?
        switch kind {
        case .logs:
            savedSearch = try? SavedLogSearchPolicy.makeJournal(
                name: nil,
                minutesBack: Int(logWindowMinutes),
                severity: logSeverity.requestSeverity,
                service: service,
                search: search
            )
        case .dockerLogs:
            savedSearch = try? SavedLogSearchPolicy.makeDocker(
                name: nil,
                minutesBack: Int(logWindowMinutes),
                containerID: containerID,
                search: search
            )
        default:
            savedSearch = nil
        }
        guard let savedSearch else { return }
        settings.saveLogSearch(savedSearch)
    }

    private func apply(_ savedSearch: SavedLogSearch) {
        switch savedSearch.kind {
        case .journal:
            service = savedSearch.service ?? ""
            search = savedSearch.search ?? ""
            logWindowMinutes = Double(savedSearch.minutesBack)
            logSeverity = savedSearch.severity.map(LogSeverityFilter.init) ?? .all
            logWindowEnd = nil
        case .dockerLogs:
            containerID = savedSearch.containerID ?? ""
            search = savedSearch.search ?? ""
            logWindowMinutes = Double(savedSearch.minutesBack)
        }
        Task { await run() }
    }
}
