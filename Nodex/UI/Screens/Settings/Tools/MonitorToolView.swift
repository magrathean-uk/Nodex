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
    case integrations

    var title: String {
        switch self {
        case .logs: return "Log Explorer"
        case .processes: return "Processes"
        case .storage: return "Storage Health"
        case .security: return "Security & Updates"
        case .discovery: return "Discovery"
        case .anomalies: return "Anomalies"
        case .uptime: return "Uptime Checks"
        case .integrations: return "Integrations"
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
        case .uptime: return "Check web pages, ports, DNS and ping from the server."
        case .integrations: return "Read local Prometheus, Glances, or Netdata endpoints."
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
        case .integrations: return "point.3.connected.trianglepath.dotted"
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
    /// The server to run on as soon as the screen opens, if it is still the selected one then.
    let autoRunServerID: UUID?
    @State private var output = ""
    /// Why the last run brought no output.
    @State private var failure: String?
    @State private var outputAt: Date?
    @State private var outputServerName: String?
    @State private var requests = ShareRequestTracker()
    @State private var runTask: Task<Void, Never>?
    @State private var isWorking = false
    /// What the newest log run asked for: the log shown, or the one being fetched in its place.
    @State private var logScope: LogReadScope?
    @State private var service = ""
    @State private var search = ""
    @State private var logWindowMinutes = 120.0
    @State private var logWindowEnd: Date?
    @State private var logSeverity: LogSeverityFilter = .all
    /// Why the current search was not saved.
    @State private var saveProblem: String?
    /// The checks of the selected server; nil until they are read, and without a server.
    @State private var uptimeList: UptimeCheckList?
    @State private var processSort: NodexCore.ProcessSort = .cpu
    @State private var limit = 40.0
    @State private var didAutoRun = false

    init(
        kind: MonitorToolKind, settings: SettingsState, autoRunServerID: UUID? = nil,
        initialProcessSort: NodexCore.ProcessSort = .cpu
    ) {
        self.kind = kind
        self.settings = settings
        self.autoRunServerID = autoRunServerID
        _processSort = State(initialValue: initialProcessSort)
    }

    var body: some View {
        ScreenScaffold(title: kind.title, subtitle: kind.subtitle) {
            controls
            if let uptimeList {
                // A new form for each server, so a half-typed check never moves to another one.
                UptimeCheckEditor(list: uptimeList, save: { saveUptimeList($0) })
                    .id(uptimeList.serverID)
            }
            if showsSavedSearches {
                savedSearchesSection
            }
            if let failure, let outputAt {
                ToolFailureCard(title: resultTitle, message: failure, failedAt: outputAt)
            } else if !output.isEmpty, let outputAt {
                ToolOutputCard(
                    title: resultTitle, output: output, completedAt: outputAt)
            }
        }
        .task {
            loadUptimeList()
            guard let autoRunServerID, !didAutoRun, !Task.isCancelled else { return }
            didAutoRun = true
            guard autoRunServerID == settings.selectedServerID else { return }
            startRun()
        }
        // A stepped window reads the log again once the stepping stops; the first run stays on demand.
        .task(id: logWindowMinutes) {
            guard isLogWindowUnread else { return }
            let serverID = settings.selectedServerID
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, serverID == settings.selectedServerID, isLogWindowUnread else { return }
            startRun()
        }
        .onChange(of: settings.selectedServerID) { _, _ in
            // A result, shown or still on its way, belongs to the server it was read from.
            cancelRun()
            output = ""
            failure = nil
            outputAt = nil
            logScope = nil
            saveProblem = nil
            loadUptimeList()
        }
        .onDisappear(perform: cancelRun)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    startRun()
                } label: {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "play.circle")
                    }
                }
                .disabled(isWorking)
                .accessibilityLabel("Run \(kind.title)")
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch kind {
        case .logs:
            Card {
                TextField("Service, for example nginx", text: $service)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .dsInputField()
                TextField("Search", text: $search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .dsInputField()
                    .submitLabel(.search)
                    .onSubmit { startRun() }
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
                        startRun()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isWorking)

                    Button("Latest") {
                        logWindowEnd = nil
                        startRun()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isWorking || logWindowEnd == nil)

                    Button("Newer") {
                        shiftLogWindowNewer()
                        startRun()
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
        default:
            Card {
                CardRow(
                    title: "Run",
                    subtitle: kind.subtitle,
                    leadingIcon: kind.icon,
                    leadingIconColor: DS.accentPrimary,
                    action: { startRun() },
                    accessory: { if isWorking { ProgressView().controlSize(.small) } }
                )
                .disabled(isWorking)
            }
        }
    }

    private var showsSavedSearches: Bool {
        kind == .logs
    }

    private var savedLogSearches: [SavedLogSearch] {
        settings.savedLogSearches(for: .journal)
    }

    private var savedSearchesSection: some View {
        Card(
            title: "Saved Searches",
            footer: savedLogSearches.isEmpty ? "Save a search you use often and run it again in one tap." : nil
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
            if let saveProblem {
                Text(saveProblem)
                    .font(.subheadline)
                    .foregroundStyle(DS.destructive)
            }
        }
    }

    private var runButton: some View {
        Button {
            startRun()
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

    private var resultTitle: String {
        let result = failure == nil ? "Result" : "No result"
        var title = outputServerName.map { "\(result) for \($0)" } ?? result
        if let logScope { title += ", \(logScope.summary)" }
        return title
    }

    private func startRun() {
        cancelRun()
        let serverID = settings.selectedServerID
        runTask = Task {
            guard !Task.isCancelled, serverID == settings.selectedServerID else { return }
            await run()
        }
    }

    private func cancelRun() {
        runTask?.cancel()
        runTask = nil
        isWorking = false
    }

    private func run() async {
        // Only the newest run may show its result: a submitted search, a settled window or a second saved
        // search may start while a run is in flight, and any of them may finish last.
        let token = requests.begin(serverID: settings.selectedServerID)
        isWorking = true
        // An earlier result is cleared while the next one runs, so it cannot pass for a fresh success.
        output = ""
        failure = nil
        let scope = selectedLogScope
        logScope = showsSavedSearches ? scope : nil
        let result: QuickActionResult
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
            result = await settings.runUptimeChecks(uptimeList?.checks ?? [])
        case .integrations:
            result = await settings.fetchIntegrationMetrics()
        }
        guard requests.isCurrent(token), !Task.isCancelled, token.serverID == settings.selectedServerID else { return }
        isWorking = false
        switch result {
        case .success(let text):
            output = text.contains { !$0.isWhitespace } ? text : emptyResult(for: scope)
        case .failure(let message), .unknown(let message), .sudoRefused(_, let message):
            failure = message
        }
        outputAt = Date()
        outputServerName = settings.servers.first { $0.id == token.serverID }?.displayName
    }

    /// A read that brought no text still gets a result, so it never looks like a run that did nothing.
    private func emptyResult(for scope: LogReadScope) -> String {
        guard kind == .logs else { return "The server returned no output." }
        return scope.search == nil ? "No log lines in this window." : "No matches in this window."
    }

    private func loadUptimeList() {
        guard kind == .uptime, let server = settings.servers.first(where: { $0.id == settings.selectedServerID })
        else {
            uptimeList = nil
            return
        }
        uptimeList = UptimeCheckStore.list(for: server.id, sshPort: server.port)
    }

    /// The selection can change while a form or a menu is open, also through a Shortcut.
    private func saveUptimeList(_ list: UptimeCheckList) {
        guard UptimeCheckStore.save(list, selectedServerID: settings.selectedServerID) else { return }
        uptimeList = list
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

    private func saveCurrentSearch() {
        do {
            settings.saveLogSearch(
                try SavedLogSearchPolicy.makeJournal(
                    name: nil,
                    minutesBack: Int(logWindowMinutes),
                    severity: logSeverity.requestSeverity,
                    service: service,
                    search: search
                )
            )
            saveProblem = nil
        } catch {
            saveProblem = "Not saved: \(error.localizedDescription)"
        }
    }

    private func apply(_ savedSearch: SavedLogSearch) {
        service = savedSearch.service ?? ""
        search = savedSearch.search ?? ""
        logWindowMinutes = Double(savedSearch.minutesBack)
        logSeverity = savedSearch.severity.map(LogSeverityFilter.init) ?? .all
        logWindowEnd = nil
        saveProblem = nil
        startRun()
    }
}
