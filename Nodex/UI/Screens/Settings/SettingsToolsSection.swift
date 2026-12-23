import Foundation
import LocalAuthentication
import NodexCore
import SwiftUI
import UIKit

// MARK: - Tools Section (history + security combined)

extension SettingsView {
    /// Tools grouped by task. Every tool appears in exactly one group (SettingsToolGroup).
    var toolsSection: some View {
        ForEach(SettingsToolGroup.allCases, id: \.self) { group in
            Card(title: group.title) {
                ForEach(group.tools, id: \.self) { tool in
                    toolLink(tool)
                }
            }
        }
    }

    private func monitorKind(for tool: SettingsTool) -> MonitorToolKind? {
        switch tool {
        case .logs: return .logs
        case .processes: return .processes
        case .storage: return .storage
        case .security: return .security
        case .discovery: return .discovery
        case .anomalies: return .anomalies
        case .uptime: return .uptime
        case .dockerLogs: return .dockerLogs
        case .integrations: return .integrations
        case .shortcuts: return .shortcuts
        default: return nil
        }
    }

    @ViewBuilder
    private func toolLink(_ tool: SettingsTool) -> some View {
        if let kind = monitorKind(for: tool) {
            NavigationLink {
                MonitorToolView(kind: kind, settings: settings)
            } label: {
                CardRow(
                    title: kind.title,
                    subtitle: kind.subtitle,
                    leadingIcon: kind.icon,
                    leadingIconColor: DS.textSecondary
                )
            }
        } else {
            switch tool {
            case .metricsHistory:
                NavigationLink {
                    HistoryView()
                        .onAppear { NodexTelemetry.recordMetricView("history") }
                } label: {
                    CardRow(
                        title: "Metrics History",
                        leadingIcon: "chart.xyaxis.line",
                        leadingIconColor: DS.textSecondary
                    )
                }
                .accessibilityIdentifier("settings.metricsHistory")
            case .knownHosts:
                NavigationLink {
                    KnownHostsAuditView()
                } label: {
                    CardRow(
                        title: "Known Hosts",
                        subtitle: "Trusted host keys and recent trust decisions.",
                        leadingIcon: "checkmark.shield",
                        leadingIconColor: DS.textSecondary
                    )
                }
                .accessibilityIdentifier("settings.knownHosts")
            case .sshKeys:
                NavigationLink {
                    SSHKeyLibraryView()
                } label: {
                    let count = SSHKeyStore.shared.keys.count
                    CardRow(
                        title: "SSH Keys",
                        value: count == 0 ? "None" : "\(count)",
                        leadingIcon: "key.horizontal",
                        leadingIconColor: DS.textSecondary
                    )
                }
            case .tmuxWorkspace:
                NavigationLink {
                    TmuxWorkspaceView(settings: settings)
                } label: {
                    let server = selectedServer
                    CardRow(
                        title: "tmux Workspace",
                        subtitle: "Remote-only resumable shell session.",
                        value: server?.tmuxEnabled == true ? "On" : "Off",
                        leadingIcon: "terminal",
                        leadingIconColor: DS.textSecondary
                    )
                }
                .accessibilityIdentifier("settings.tmuxWorkspace")
            case .diagnostics:
                NavigationLink {
                    DiagnosticsToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "Diagnostics",
                        subtitle: "Local report with SSH logs and command timing.",
                        leadingIcon: "stethoscope",
                        leadingIconColor: DS.textSecondary
                    )
                }
            case .sshConfigImport:
                NavigationLink {
                    SSHConfigImportToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "SSH Config Import",
                        subtitle: "Parse aliases, identity files, ProxyJump, and local forwards.",
                        leadingIcon: "square.and.arrow.down",
                        leadingIconColor: DS.textSecondary
                    )
                }
            case .healthRules:
                NavigationLink {
                    HealthRulesToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "Health Rules",
                        subtitle: "Thresholds for CPU, disk, services, ports, and GPU.",
                        leadingIcon: "heart.text.square",
                        leadingIconColor: DS.textSecondary
                    )
                }
            case .appLock:
                NavigationLink {
                    AppLockSettingsToolView()
                } label: {
                    CardRow(
                        title: "App Lock",
                        subtitle: AppLockCopy.subtitle,
                        leadingIcon: "lock.shield",
                        leadingIconColor: DS.textSecondary
                    )
                }
            case .supportBundle:
                NavigationLink {
                    SupportBundleToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "Support Bundle",
                        subtitle: "Download a bounded server support archive.",
                        leadingIcon: "shippingbox",
                        leadingIconColor: DS.textSecondary
                    )
                }
            case .snippets:
                NavigationLink {
                    SnippetsToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "Snippets",
                        subtitle: "Saved safe commands for the tmux workspace.",
                        leadingIcon: "text.badge.plus",
                        leadingIconColor: DS.textSecondary
                    )
                }
            default:
                EmptyView()
            }
        }
    }
}

enum SettingsToolRouteKind: String, Hashable, Identifiable {
    case logs
    case healthRules
    case uptime
    case supportBundle

    var id: String { rawValue }
}

struct SettingsToolRouteDestination: View {
    let route: AppViewModel.SettingsToolRoute
    let settings: SettingsState

    private var routeKind: SettingsToolRouteKind? {
        SettingsToolRouteKind(rawValue: route.identifier)
    }

    var body: some View {
        Group {
            switch routeKind {
            case .logs:
                MonitorToolView(kind: .logs, settings: settings, initialAutoRun: route.autoRun)
            case .healthRules:
                HealthRulesToolView(settings: settings, initialAutoRun: route.autoRun)
            case .uptime:
                MonitorToolView(kind: .uptime, settings: settings, initialAutoRun: route.autoRun)
            case .supportBundle:
                SupportBundleToolView(
                    settings: settings,
                    initialIncludeDocker: route.includeDocker,
                    initialAutoRun: route.autoRun
                )
            case nil:
                EmptyView()
            }
        }
    }
}

private struct TmuxWorkspaceView: View {
    let settings: SettingsState
    @State private var commandText = ""
    @State private var output = ""
    @State private var outputAt: Date?
    @State private var latestAttemptFailed = false
    @State private var statusMessage: String?
    @State private var isWorking = false
    @State private var showKillConfirmation = false
    @State private var killServerID: UUID?
    @State private var serverGeneration = 0

    private var selectedServer: HostConfig? {
        guard let id = settings.selectedServerID else { return nil }
        return settings.servers.first(where: { $0.id == id })
    }

    var body: some View {
        ScreenScaffold(
            title: "tmux Workspace",
            subtitle: "Resume an app-owned remote shell session after reconnect."
        ) {
            statusSection
            commandSection
            outputSection
            helpSection
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await refreshCapture() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isWorking || selectedServer?.tmuxEnabled != true)
                .accessibilityLabel("Refresh tmux workspace")
            }
        }
        .task {
            if selectedServer?.tmuxEnabled == true {
                await refreshCapture()
            }
        }
        .onChange(of: settings.selectedServerID) { _, _ in
            // One server's scrollback, status or open Kill alert must not stay on screen for another.
            serverGeneration += 1
            output = ""
            outputAt = nil
            latestAttemptFailed = false
            statusMessage = nil
            isWorking = false
            showKillConfirmation = false
            captureIfNothingShown()
        }
        .onChange(of: settings.connectionState) { _, _ in
            captureIfNothingShown()
        }
        .alert("Kill tmux session?", isPresented: $showKillConfirmation) {
            Button("Kill", role: .destructive) {
                guard let serverID = killServerID, serverID == settings.selectedServerID else { return }
                Task { await runAction { await settings.killTmuxWorkspace(expectedServerID: serverID) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This kills only Nodex's tmux session on the selected server.")
        }
    }

    private var statusSection: some View {
        Card(title: "Status") {
            if let server = selectedServer {
                CardRow(
                    title: "Workspace",
                    subtitle: "Session \(settings.tmuxSessionName(for: server))",
                    value: server.tmuxEnabled ? "Enabled" : "Disabled",
                    leadingIcon: "terminal",
                    leadingIconColor: server.tmuxEnabled ? DS.success : DS.textSecondary,
                    accessory: {
                        Button(server.tmuxEnabled ? "Disable" : "Enable") {
                            Task { await toggleWorkspace(enabled: !server.tmuxEnabled) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isWorking || (!settings.isDemoMode && settings.connectionState != .connected))
                    }
                )
                if let statusMessage {
                    Text(statusMessage)
                        .font(.subheadline)
                        .foregroundStyle(statusMessage.lowercased().contains("fail") || statusMessage.lowercased().contains("not available") ? DS.destructive : DS.textSecondary)
                }
            } else {
                CardRow(title: "No server selected", leadingIcon: "server.rack", leadingIconColor: DS.textSecondary)
            }
        }
    }

    private var commandSection: some View {
        Card(title: "Send") {
            TextField("Command", text: $commandText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(DS.codeFont)

            HStack {
                Button("Send") {
                    guard let serverID = settings.selectedServerID else { return }
                    Task { await sendCommand(to: serverID) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking || selectedServer?.tmuxEnabled != true || commandText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button("Interrupt") {
                    guard let serverID = settings.selectedServerID else { return }
                    Task { await runAction { await settings.interruptTmuxWorkspace(expectedServerID: serverID) } }
                }
                .buttonStyle(.bordered)
                .disabled(isWorking || selectedServer?.tmuxEnabled != true)

                Spacer()

                Button("Kill", role: .destructive) {
                    killServerID = settings.selectedServerID
                    showKillConfirmation = true
                }
                .buttonStyle(.bordered)
                .disabled(isWorking || selectedServer?.tmuxEnabled != true)
            }
        }
    }

    @ViewBuilder
    private var outputSection: some View {
        if !output.isEmpty, let outputAt {
            ToolOutputCard(
                title: "Remote Scrollback",
                output: output,
                completedAt: outputAt,
                latestAttemptFailed: latestAttemptFailed
            )
        } else {
            Card(title: "Remote Scrollback") {
                EmptyStateCard(
                    icon: "terminal",
                    title: "No output captured",
                    subtitle: selectedServer?.tmuxEnabled == true ? "Refresh or send a command." : "Enable tmux workspace first."
                )
            }
        }
    }

    private var helpSection: some View {
        Card {
            CardRow(
                title: "Install tmux",
                subtitle: "Nodex never installs packages automatically. Install tmux on the server, then enable this again.",
                leadingIcon: "wrench.and.screwdriver",
                leadingIconColor: DS.textSecondary
            )
        }
    }

    /// A new server is usually still connecting when it is selected, so this also runs when that changes.
    private func captureIfNothingShown() {
        guard output.isEmpty, !isWorking, selectedServer?.tmuxEnabled == true,
              settings.isDemoMode || settings.connectionState == .connected
        else { return }
        Task { await refreshCapture() }
    }

    private func toggleWorkspace(enabled: Bool) async {
        let serverID = settings.selectedServerID
        await runAction {
            await settings.setTmuxWorkspaceEnabled(enabled)
        }
        if enabled, settings.selectedServerID == serverID, selectedServer?.tmuxEnabled == true {
            await refreshCapture()
        }
    }

    private func sendCommand(to serverID: UUID) async {
        let command = commandText
        await runAction { await settings.sendToTmuxWorkspace(command, expectedServerID: serverID) }
        // Text typed while this was being sent, possibly for another server, is not the sent command.
        if commandText == command { commandText = "" }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard settings.selectedServerID == serverID else { return }
        await refreshCapture()
    }

    private func refreshCapture() async {
        await runAction { await settings.captureTmuxWorkspace(lines: 2000) }
    }

    private func runAction(_ action: () async -> QuickActionResult) async {
        let serverID = settings.selectedServerID
        let generation = serverGeneration
        isWorking = true
        let result = await action()
        // A result that arrives after a switch belongs to the previous server.
        guard generation == serverGeneration, serverID == settings.selectedServerID else { return }
        isWorking = false
        switch result {
        case .success(let message):
            statusMessage = message.isEmpty ? "Ready." : message
            if message.contains("\n") || message.hasPrefix("$") || message.count > 80 {
                output = message
                outputAt = Date()
                latestAttemptFailed = false
            }
        case .failure(let message):
            statusMessage = message
            latestAttemptFailed = true
        }
    }
}

private struct DiagnosticsToolView: View {
    let settings: SettingsState
    @State private var report = ""
    @State private var reportAt: Date?
    @State private var reportURL: URL?
    @State private var isWorking = false

    var body: some View {
        ScreenScaffold(
            title: "Diagnostics",
            subtitle: "The report stays on this device unless you share it. The app itself sends anonymous usage events and crash reports, never server data."
        ) {
            Card {
                CardRow(
                    title: "Generate Report",
                    subtitle: "Includes SSH diagnostics, command latency, current state, and redacted logs.",
                    leadingIcon: "doc.text.magnifyingglass",
                    leadingIconColor: DS.textSecondary,
                    action: { Task { await generate() } },
                    accessory: {
                        if isWorking { ProgressView().controlSize(.small) }
                    }
                )
                if let reportURL {
                    ShareLink(item: reportURL) {
                        CardRow(
                            title: "Share Diagnostics",
                            value: "TXT",
                            leadingIcon: "square.and.arrow.up",
                            leadingIconColor: DS.textSecondary
                        )
                    }
                }
            }

            if !report.isEmpty, let reportAt {
                ToolOutputCard(title: "Report", output: report, completedAt: reportAt)
            }
        }
        .onChange(of: settings.selectedServerID) { _, _ in
            // A report describes the server it was generated for.
            clearReport()
            isWorking = false
        }
    }

    private func clearReport() {
        report = ""
        reportAt = nil
        reportURL = nil
    }

    private func generate() async {
        let serverID = settings.selectedServerID
        isWorking = true
        // The previous report goes first, so it cannot stand in for this run.
        clearReport()
        let output = await settings.localDiagnosticsReport()
        // Another server was selected meanwhile: this report is not about the one on screen.
        guard serverID == settings.selectedServerID else { return }
        isWorking = false
        report = output
        reportAt = Date()
        do {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("nodex-diagnostics.txt")
            try output.write(to: url, atomically: true, encoding: .utf8)
            reportURL = url
        } catch {
            reportURL = nil
        }
    }
}

private struct SSHConfigImportToolView: View {
    let settings: SettingsState
    @State private var rawConfig = ""
    @State private var session = SSHConfigImportSession()
    @State private var statusMessage: String?

    /// The preview for the text as it is now; empty once the text was edited after parsing.
    private var candidates: [SSHConfigHostCandidate] { session.currentCandidates(for: rawConfig) }

    var body: some View {
        ScreenScaffold(
            title: "SSH Config Import",
            subtitle: "Paste host blocks from ssh_config."
        ) {
            Card {
                TextEditor(text: $rawConfig)
                    .font(DS.codeFont)
                    .frame(minHeight: 180)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                HStack {
                    Button("Parse") {
                        parse()
                    }
                    .buttonStyle(.bordered)

                    Button("Import") {
                        let summary = settings.importSSHConfigHosts(candidates)
                        statusMessage = summary.message
                        // Spent: parse again to import more.
                        session = SSHConfigImportSession()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(candidates.isEmpty)
                }

                if session.isStale(for: rawConfig) {
                    Text("The text changed after it was parsed. Parse again to refresh the preview.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.warning)
                } else if let statusMessage {
                    Text(statusMessage)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                }
            }

            if !candidates.isEmpty {
                Card {
                    ForEach(Array(candidates.enumerated()), id: \.element.id) { index, host in
                        CardRow(
                            title: host.alias,
                            subtitle: sshConfigSubtitle(host),
                            value: host.proxyJump == nil ? nil : "Jump",
                            leadingIcon: "server.rack",
                            leadingIconColor: DS.textSecondary
                        )
                    }
                }
            }
        }
    }

    private func parse() {
        session.parse(rawConfig)
        statusMessage = candidates.isEmpty ? "No importable Host blocks found." : "Found \(candidates.count) host\(candidates.count == 1 ? "" : "s")."
    }

    private func sshConfigSubtitle(_ host: SSHConfigHostCandidate) -> String {
        var parts = ["\(host.username ?? "user")@\(host.hostname):\(host.port)"]
        if let identity = host.identityFile { parts.append(identity) }
        if let jump = host.proxyJump { parts.append("ProxyJump \(jump)") }
        if !host.localForwards.isEmpty { parts.append("\(host.localForwards.count) forward\(host.localForwards.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }
}

private struct HealthRulesToolView: View {
    let settings: SettingsState
    let initialAutoRun: Bool
    @State private var rules: [HealthRule] = HealthRuleStorage.defaultRules()
    @State private var outcome: ForegroundHealthOutcome?
    @State private var evaluationGeneration = 0
    @State private var isEvaluating = false
    @State private var didAutoRun = false
    @State private var pendingPack: HealthRulePack?
    @State private var showingApplyDialog = false
    @State private var backgroundAlertsEnabled = false
    @State private var backgroundAlertsNote: BackgroundAlertsNote = .none
    /// Set while iOS allows no background check, whatever the switch says.
    @State private var backgroundRefreshProblem: String?

    private enum BackgroundAlertsNote: Equatable {
        case none
        case notScheduled
        case authorizationDenied
        case unsupportedServer
    }

    init(settings: SettingsState, initialAutoRun: Bool = false) {
        self.settings = settings
        self.initialAutoRun = initialAutoRun
    }

    var body: some View {
        ScreenScaffold(
            title: "Health Rules",
            subtitle: "Local thresholds plus optional remote probes."
        ) {
            if !suggestedPacks.isEmpty {
                suggestedPacksSection
            }

            Card {
                CardRow(
                    title: "Evaluate Now",
                    subtitle: "Checks current metrics, failed services, ports, and GPU when connected.",
                    leadingIcon: "play.circle",
                    leadingIconColor: DS.textSecondary,
                    action: { Task { await evaluate() } },
                    accessory: { if isEvaluating { ProgressView().controlSize(.small) } }
                )
                CardRow(
                    title: "Add Probe Defaults",
                    subtitle: "Adds HTTPS port and GPU rules.",
                    leadingIcon: "plus.circle",
                    leadingIconColor: DS.textSecondary,
                    action: addProbeDefaults
                )
                CardRow(
                    title: "Reset Rules",
                    leadingIcon: "arrow.counterclockwise",
                    leadingIconColor: DS.textSecondary,
                    action: resetRules
                )
            }

            Card {
                CardRow(
                    title: "Background Alerts",
                    subtitle: backgroundAlertsSubtitle,
                    leadingIcon: "bell.badge",
                    leadingIconColor: backgroundAlertsEnabled ? DS.success : DS.textSecondary,
                    accessory: {
                        Toggle("Background Alerts", isOn: backgroundAlertsBinding)
                            .labelsHidden()
                    }
                )
                if backgroundAlertsEnabled {
                    CardRow(
                        title: "Server reachability",
                        subtitle: "Checked from this device — works even while it is locked.",
                        leadingIcon: "dot.radiowaves.left.and.right",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            DSChip(text: "Any time", style: .tagSecondary)
                        }
                    )
                }
            }

            Card(footer: backgroundAlertsEnabled && hasOnHostRule
                ? "Rules marked “While unlocked” need an unlocked device and are skipped during a background check when this iPhone is locked."
                : nil
            ) {
                ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                    CardRow(
                        title: title(for: rule),
                        subtitle: subtitle(for: rule),
                        value: rule.enabled ? "On" : "Off",
                        leadingIcon: "checklist",
                        leadingIconColor: rule.enabled ? DS.success : DS.textTertiary,
                        accessory: {
                            if backgroundAlertsEnabled, rule.enabled {
                                DSChip(text: backgroundChipText(for: rule), style: .tagSecondary)
                            }
                        }
                    )
                }
            }

            if let outcome {
                outcomeSection(outcome)
            }
        }
        .task {
            reloadRules()
            guard initialAutoRun, !didAutoRun else { return }
            didAutoRun = true
            await evaluate()
        }
        .onChange(of: settings.selectedServerID) { _, _ in
            // A run for the previous server must not leave its results on this one.
            evaluationGeneration += 1
            outcome = nil
            isEvaluating = false
            reloadRules()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIApplication.backgroundRefreshStatusDidChangeNotification)
        ) { _ in
            backgroundRefreshProblem = AppViewModel.backgroundRefreshProblem
        }
        .confirmationDialog(
            pendingPack.map { "Apply \($0.title)" } ?? "Apply Pack",
            isPresented: $showingApplyDialog,
            titleVisibility: .visible
        ) {
            ForEach(bulkTargets) { target in
                Button(target.title) {
                    applyPendingPack(to: target)
                }
            }
        } message: {
            if let pendingPack {
                Text("Applies baseline plus \(pendingPack.title.lowercased()) rules locally.")
            }
        }
    }

    @ViewBuilder
    private func outcomeSection(_ outcome: ForegroundHealthOutcome) -> some View {
        Card(title: "Last Evaluation", footer: outcomeFooter(outcome)) {
            CardRow(
                title: outcomeTitle(outcome),
                subtitle: "Checked \(outcome.checkedAt.formatted(date: .abbreviated, time: .standard)). "
                    + "\(outcome.evaluatedRuleIDs.count) of \(outcome.evaluatedRuleIDs.count + outcome.unevaluated.count) rules evaluated.",
                leadingIcon: outcome.isComplete && outcome.findings.isEmpty ? "checkmark.circle.fill" : "info.circle",
                leadingIconColor: outcome.isComplete && outcome.findings.isEmpty ? DS.success : DS.textSecondary
            )
        }
        if !outcome.findings.isEmpty {
            Card(title: "Findings") {
                ForEach(outcome.findings) { finding in
                    CardRow(
                        title: finding.title,
                        subtitle: finding.message,
                        value: finding.severity.rawValue.capitalized,
                        leadingIcon: "exclamationmark.triangle",
                        leadingIconColor: color(for: finding.severity)
                    )
                }
            }
        }
        if !outcome.unevaluated.isEmpty {
            Card(title: "Could Not Be Checked") {
                ForEach(outcome.unevaluated, id: \.ruleID) { item in
                    CardRow(
                        title: ruleTitle(for: item.ruleID),
                        subtitle: reasonText(item.reason),
                        leadingIcon: "questionmark.circle",
                        leadingIconColor: DS.textSecondary
                    )
                }
            }
        }
    }

    private func outcomeTitle(_ outcome: ForegroundHealthOutcome) -> String {
        if outcome.evaluatedRuleIDs.isEmpty && outcome.unevaluated.isEmpty { return "No enabled rules to evaluate" }
        if outcome.evaluatedRuleIDs.isEmpty { return "Nothing could be checked" }
        if !outcome.findings.isEmpty {
            return outcome.findings.count == 1 ? "1 finding" : "\(outcome.findings.count) findings"
        }
        return outcome.unevaluated.isEmpty ? "All clear" : "No findings among the checks that ran"
    }

    private func outcomeFooter(_ outcome: ForegroundHealthOutcome) -> String? {
        outcome.unevaluated.isEmpty ? nil : "Rules that could not be checked are neither failing nor recovered."
    }

    private func ruleTitle(for id: UUID) -> String {
        rules.first { $0.id == id }.map(title(for:)) ?? "Removed rule"
    }

    private func reasonText(_ reason: HealthRuleUnavailableReason) -> String {
        switch reason {
        case .notConnected: return "Not connected to this server."
        case .probeFailed: return "The check could not run on the server."
        case .noReading: return "The server did not return a reading."
        case .portsNotEnumerated: return "The server could not list its listening ports."
        case .servicesNotListed: return "The server could not list failed services."
        }
    }

    private func evaluate() async {
        evaluationGeneration += 1
        let generation = evaluationGeneration
        isEvaluating = true
        let result = await settings.evaluateHealthRulesOutcome(rules)
        // A newer run, or a server switch, supersedes this one.
        guard generation == evaluationGeneration else { return }
        isEvaluating = false
        if let result { outcome = result }
    }

    private var selectedServer: HostConfig? {
        guard let id = settings.selectedServerID else { return nil }
        return settings.servers.first(where: { $0.id == id })
    }

    private var suggestedPacks: [HealthRulePack] {
        guard let selectedServer else { return [] }
        let ids = HealthRulePackPolicy.suggestedPacks(
            groupName: selectedServer.groupName,
            tags: selectedServer.tags,
            hasDockerRuntime: selectedServer.capabilities?.hasDocker == true
        )
        return ids.map(HealthRulePackPolicy.pack(id:))
    }

    private var bulkTargets: [HealthRuleBulkTarget] {
        HealthRuleBulkApplyPolicy.availableTargets(
            selectedServerID: settings.selectedServerID,
            servers: settings.servers.map {
                HealthRuleTargetServer(
                    id: $0.id,
                    displayName: $0.displayName,
                    groupName: $0.groupName,
                    tags: $0.tags
                )
            }
        )
    }

    private var suggestedPacksSection: some View {
        Card(title: "Suggested Packs") {
            ForEach(Array(suggestedPacks.enumerated()), id: \.element.id) { index, pack in
                CardRow(
                    title: pack.title,
                    subtitle: pack.subtitle,
                    leadingIcon: "heart.text.square",
                    leadingIconColor: DS.textSecondary,
                    action: { presentApplyTargets(for: pack) },
                    accessory: {
                        DSChip(text: bulkTargets.count > 1 ? "Apply Pack" : "This Server", style: .tagAccent)
                    }
                )
            }
        }
    }

    private func addProbeDefaults() {
        rules.append(contentsOf: HealthRuleStorage.probeDefaults())
        HealthRuleStorage.save(rules, for: settings.selectedServerID)
    }

    private func presentApplyTargets(for pack: HealthRulePack) {
        guard let target = bulkTargets.first else { return }
        guard bulkTargets.count > 1 else {
            applyPack(pack, to: target)
            return
        }
        pendingPack = pack
        showingApplyDialog = true
    }

    private func applyPendingPack(to target: HealthRuleBulkTarget) {
        guard let pendingPack else { return }
        applyPack(pendingPack, to: target)
    }

    private func applyPack(_ pack: HealthRulePack, to target: HealthRuleBulkTarget) {
        let next = HealthRuleBulkApplyPolicy.ruleSet(for: pack.id)
        HealthRuleStorage.save(next, for: target.serverIDs)
        if target.serverIDs.contains(where: { $0 == settings.selectedServerID }) {
            rules = next
        }
        outcome = nil
        pendingPack = nil
    }

    private func resetRules() {
        rules = HealthRuleStorage.defaultRules()
        outcome = nil
        HealthRuleStorage.save(rules, for: settings.selectedServerID)
    }

    private func reloadRules() {
        rules = HealthRuleStorage.load(for: settings.selectedServerID)
        outcome = nil
        backgroundAlertsEnabled = settings.isBackgroundAlertsEnabled(for: settings.selectedServerID)
        backgroundAlertsNote = .none
        backgroundRefreshProblem = AppViewModel.backgroundRefreshProblem
    }

    private var backgroundAlertsBinding: Binding<Bool> {
        Binding(
            get: { backgroundAlertsEnabled },
            set: { newValue in
                // Write the intended state synchronously so the switch tracks
                // the gesture immediately, then reconcile from the source of
                // truth after the async attempt. The optimistic write + truth
                // re-read guarantees a value change even on a repeat denial,
                // so the switch never sticks ON for a server that isn't armed.
                backgroundAlertsEnabled = newValue
                backgroundAlertsNote = .none
                backgroundRefreshProblem = AppViewModel.backgroundRefreshProblem
                let serverID = settings.selectedServerID
                Task {
                    let result = await settings.setBackgroundAlerts(enabled: newValue, for: serverID)
                    // After a server switch the switch and note belong to the new server (reloadRules).
                    guard settings.selectedServerID == serverID else { return }
                    backgroundAlertsEnabled = settings.isBackgroundAlertsEnabled(for: serverID)
                    switch result {
                    case .applied: backgroundAlertsNote = .none
                    case .notScheduled: backgroundAlertsNote = .notScheduled
                    case .authorizationDenied: backgroundAlertsNote = .authorizationDenied
                    case .unsupportedServer: backgroundAlertsNote = .unsupportedServer
                    }
                }
            }
        )
    }

    private var backgroundAlertsSubtitle: String {
        switch backgroundAlertsNote {
        case .authorizationDenied:
            return "Notifications are off. Allow them for Nodex in iOS Settings."
        case .unsupportedServer:
            return "Background alerts aren't available for the demo server."
        case .none, .notScheduled:
            break
        }
        let serverName = selectedServer?.displayName
        guard backgroundAlertsEnabled else {
            if let serverName {
                return "Notify when checks fail on \(serverName), even with Nodex closed."
            }
            return "Notify when checks fail, even with Nodex closed."
        }
        if let backgroundRefreshProblem { return backgroundRefreshProblem }
        if backgroundAlertsNote == .notScheduled {
            return "iOS did not schedule a check when alerts were turned on. Nodex asks again each time you leave the app."
        }
        let scope = serverName.map { "For \($0). " } ?? ""
        if let lastCheck = settings.backgroundAlertsLastCheck(for: settings.selectedServerID) {
            let relative = lastCheck.formatted(.relative(presentation: .named))
            return "\(scope)Last checked \(relative)."
        }
        return "\(scope)Waiting for iOS to grant the first background check."
    }

    /// Background-coverage label for a rule: phone-side probes run "Any time"
    /// (even while locked); on-host SSH rules only run "While unlocked".
    private func backgroundChipText(for rule: HealthRule) -> String {
        let plan = BackgroundProbePlanner.plan(for: [rule])
        return plan.externalHTTPProbes.isEmpty ? "While unlocked" : "Any time"
    }

    private var hasOnHostRule: Bool {
        rules.contains { rule in
            guard rule.enabled else { return false }
            return BackgroundProbePlanner.plan(for: [rule]).externalHTTPProbes.isEmpty
        }
    }

    private func title(for rule: HealthRule) -> String {
        switch rule {
        case .threshold(_, let metric, _, _, _): return "\(metric.rawValue.uppercased()) threshold"
        case .serviceFailed(_, let serviceName, _, _): return "Service \(serviceName)"
        case .portClosed(_, let port, _, _): return "Port \(port)"
        case .httpCheck(_, let name, _, _, _): return "HTTP \(name)"
        case .gpuThreshold: return "GPU threshold"
        }
    }

    private func subtitle(for rule: HealthRule) -> String {
        switch rule {
        case .threshold(_, _, let warning, let critical, _):
            return "Warn \(Int(warning))%, critical \(Int(critical))%"
        case .serviceFailed(_, _, let severity, _),
             .portClosed(_, _, let severity, _),
             .httpCheck(_, _, _, let severity, _):
            return "Raises \(severity.rawValue)"
        case .gpuThreshold(_, let warning, let critical, _):
            return "Warn \(Int(warning))%, critical \(Int(critical))%"
        }
    }

    private func color(for severity: HealthRuleSeverity) -> Color {
        switch severity {
        case .info: return DS.textSecondary
        case .warning: return DS.warning
        case .critical: return DS.destructive
        }
    }
}

// Internal (not private): the background health-check cycle in
// AppViewModel+BackgroundAlerts reads each opted-in server's rules through
// this same storage, so foreground and background always evaluate one source
// of truth. HealthRuleStore (NodexCore) saves them under com.nodex.healthRulesByServer.
enum HealthRuleStorage {
    static func defaultRules() -> [HealthRule] {
        HealthRulePackPolicy.pack(id: .baseline).rules
    }

    static func probeDefaults() -> [HealthRule] {
        [
            .portClosed(id: UUID(), port: 443, severity: .warning, enabled: true),
            .gpuThreshold(id: UUID(), warning: 70, critical: 90, enabled: true)
        ]
    }

    static func load(for serverID: UUID?) -> [HealthRule] {
        guard let serverID else { return defaultRules() }
        return HealthRuleStore.load(for: serverID)
    }

    static func save(_ rules: [HealthRule], for serverID: UUID?) {
        guard let serverID else { return }
        save(rules, for: [serverID])
    }

    static func save(_ rules: [HealthRule], for serverIDs: [UUID]) {
        HealthRuleStore.save(rules, for: serverIDs)
    }
}

private struct AppLockSettingsToolView: View {
    @AppStorage("com.nodex.appLock.enabled") private var enabled = false
    @State private var isAuthenticating = false
    @State private var turnOnError: String?

    var body: some View {
        ScreenScaffold(
            title: "App Lock",
            subtitle: AppLockCopy.subtitle
        ) {
            Card {
                CardRow(
                    title: AppLockCopy.toggleTitle,
                    subtitle: AppLockCopy.detail(),
                    leadingIcon: "lock.shield",
                    leadingIconColor: enabled ? DS.success : DS.textSecondary,
                    accessory: {
                        Toggle("", isOn: Binding(get: { enabled }, set: { setAppLock($0) }))
                            .labelsHidden()
                            .accessibilityLabel(AppLockCopy.toggleTitle)
                            .disabled(isAuthenticating)
                    }
                )
                if let turnOnError {
                    Text(turnOnError)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.destructive)
                }
            }
        }
    }

    /// Stores true only after the device authenticated the user once. Without that, App Lock could cover the
    /// app, and this switch with it, on a device that cannot authenticate at all.
    private func setAppLock(_ newValue: Bool) {
        turnOnError = nil
        guard newValue else {
            enabled = false
            return
        }
        guard !isAuthenticating else { return }
        isAuthenticating = true
        // In a task, so a refusal is a later update that moves the switch back to off.
        Task {
            let context = LAContext()
            var error: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
                isAuthenticating = false
                turnOnError = AppLockFailure.isPasscodeMissing(error)
                    ? "App Lock stays off because this device has no passcode. Set a passcode in the Settings app, then turn App Lock on."
                    : "App Lock stays off. \(error?.localizedDescription ?? "Device authentication unavailable.")"
                return
            }
            context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Turn on App Lock"
            ) { success, authError in
                Task { @MainActor in
                    isAuthenticating = false
                    if success {
                        enabled = true
                    } else {
                        turnOnError = "App Lock stays off. \(authError?.localizedDescription ?? "Authentication failed.")"
                    }
                }
            }
        }
    }
}

private struct SupportBundleToolView: View {
    let settings: SettingsState
    let initialAutoRun: Bool
    @State private var includeDocker: Bool
    @State private var bundleURL: URL?
    @State private var statusMessage: String?
    @State private var isWorking = false
    @State private var requests = ShareRequestTracker()

    init(
        settings: SettingsState,
        initialIncludeDocker: Bool = true,
        initialAutoRun: Bool = false
    ) {
        self.settings = settings
        self.initialAutoRun = initialAutoRun
        _includeDocker = State(initialValue: initialIncludeDocker)
    }

    var body: some View {
        ScreenScaffold(
            title: "Support Bundle",
            subtitle: "Bounded remote archive plus local diagnostics and action evidence."
        ) {
            Card {
                CardRow(
                    title: "Include Docker or Podman",
                    subtitle: "Adds container list and one-shot stats when available.",
                    leadingIcon: "shippingbox",
                    leadingIconColor: DS.textSecondary,
                    accessory: {
                        Toggle("", isOn: $includeDocker)
                            .labelsHidden()
                            .accessibilityLabel("Include Docker or Podman")
                    }
                )
                CardRow(
                    title: "Create Bundle",
                    subtitle: "Downloads a compressed archive over the existing SSH session.",
                    leadingIcon: "arrow.down.doc",
                    leadingIconColor: DS.textSecondary,
                    action: { Task { await createBundle() } },
                    accessory: { if isWorking { ProgressView().controlSize(.small) } }
                )
                if let bundleURL {
                    ShareLink(item: bundleURL) {
                        CardRow(
                            title: "Share Bundle",
                            value: "Bundle",
                            leadingIcon: "square.and.arrow.up",
                            leadingIconColor: DS.textSecondary
                        )
                    }
                }
                if let statusMessage {
                    Text(statusMessage)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(statusMessage.lowercased().contains("fail") ? DS.destructive : DS.textSecondary)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .task {
            guard initialAutoRun, bundleURL == nil, !isWorking else { return }
            await createBundle()
        }
    }

    private func createBundle() async {
        // A new attempt retires any earlier share, and only this attempt may publish a result.
        let token = requests.begin(serverID: settings.selectedServerID)
        let serverName = settings.servers.first { $0.id == token.serverID }?.displayName ?? "the selected server"
        bundleURL = nil
        statusMessage = nil
        isWorking = true
        defer { if requests.isCurrent(token) { isWorking = false } }
        do {
            let url = try await settings.createSupportBundle(includeDocker: includeDocker)
            guard requests.isCurrent(token) else { return }
            bundleURL = url
            statusMessage = "Bundle ready for \(serverName)."
        } catch {
            guard requests.isCurrent(token) else { return }
            statusMessage = "Failed: \(error.localizedDescription)"
        }
    }
}

private struct SnippetsToolView: View {
    let settings: SettingsState
    @State private var snippets = SnippetStorage.load()
    @State private var title = ""
    @State private var command = ""
    @State private var statusMessage: String?
    @State private var runningSnippetID: UUID?
    @State private var pendingSnippet: PendingSnippetRun?

    var body: some View {
        ScreenScaffold(
            title: "Snippets",
            subtitle: "Reusable commands for the app-owned tmux workspace."
        ) {
            Card(title: "New Snippet") {
                TextField("Title", text: $title)
                    .dsInputField()
                TextField("Command", text: $command)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .dsInputField()
                HStack(spacing: AppSpacing.s) {
                    Button("Add") { addSnippet() }
                        .buttonStyle(.borderedProminent)
                        .disabled(title.isEmpty || command.isEmpty)
                    Button("Defaults") { resetDefaults() }
                        .buttonStyle(.bordered)
                }
                if let statusMessage {
                    Text(statusMessage)
                        .font(.subheadline)
                        .foregroundStyle(statusMessage.lowercased().contains("fail") ? DS.destructive : DS.success)
                }
            }

            Card {
                ForEach(Array(snippets.enumerated()), id: \.element.id) { index, snippet in
                    CardRow(
                        title: snippet.title,
                        subtitle: snippet.command,
                        value: snippet.mode == .insertOnly ? "Insert" : "Confirm",
                        leadingIcon: "terminal",
                        leadingIconColor: DS.textSecondary,
                        action: { tap(snippet) },
                        accessory: {
                            if SnippetProgressPolicy.isBusy(rowID: snippet.id, runningID: runningSnippetID) {
                                ProgressView().controlSize(.small)
                            }
                        }
                    )
                }
            }
        }
        .confirmationDialog(
            pendingSnippet?.confirmation.title ?? "",
            isPresented: Binding(
                get: { pendingSnippet != nil },
                set: { if !$0 { pendingSnippet = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingSnippet
        ) { pending in
            Button(pending.confirmation.confirmLabel) { confirm(pending) }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(pending.confirmation.message)
        }
        .onChange(of: settings.snippetTargetID) { _, activeID in
            if let open = pendingSnippet, !open.isCurrent(shownServerID: activeID) { pendingSnippet = nil }
        }
    }

    private func addSnippet() {
        let snippet = QuickCommandSnippet(
            title: title,
            command: command,
            mode: .sendWithConfirmation
        )
        if let error = QuickCommandSnippetPolicy.validate(snippet) {
            statusMessage = error
            return
        }
        snippets.append(QuickCommandSnippetPolicy.normalized(snippet))
        SnippetStorage.save(snippets)
        title = ""
        command = ""
        statusMessage = "Snippet added."
    }

    private func resetDefaults() {
        snippets = SnippetStorage.defaultSnippets()
        SnippetStorage.save(snippets)
        statusMessage = "Defaults restored."
    }

    /// A row tap: an insert-only snippet is typed at once; any other waits for the dialog's confirm button.
    private func tap(_ snippet: QuickCommandSnippet) {
        switch snippet.mode {
        case .insertOnly:
            Task { await run(snippet.id) { await settings.runSnippet(snippet) } }
        case .sendWithConfirmation:
            pendingSnippet = PendingSnippetRun(
                snippet: snippet, serverID: settings.snippetTargetID, serverName: settings.snippetTargetName)
        }
    }

    private func confirm(_ pending: PendingSnippetRun) {
        Task { await run(pending.snippet.id) { await settings.runSnippet(pending.snippet, confirmedFor: pending.serverID) } }
    }

    private func run(_ snippetID: UUID, _ send: () async -> QuickActionResult) async {
        runningSnippetID = snippetID
        defer { runningSnippetID = nil }
        switch await send() {
        case .success(let message):
            statusMessage = message.isEmpty ? "Sent." : message
        case .failure(let message):
            statusMessage = "Failed: \(message)"
        }
    }
}

private enum SnippetStorage {
    private static let key = "com.nodex.snippets"

    static func defaultSnippets() -> [QuickCommandSnippet] {
        [
            QuickCommandSnippet(title: "Uptime", command: "uptime", mode: .insertOnly),
            QuickCommandSnippet(title: "Disk", command: "df -hPT", mode: .insertOnly),
            QuickCommandSnippet(title: "Failed services", command: "systemctl --failed --type=service", mode: .insertOnly)
        ]
    }

    static func load() -> [QuickCommandSnippet] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([QuickCommandSnippet].self, from: data),
              !decoded.isEmpty
        else { return defaultSnippets() }
        return decoded
    }

    static func save(_ snippets: [QuickCommandSnippet]) {
        if let data = try? JSONEncoder().encode(snippets) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

private enum MonitorToolKind: CaseIterable, Hashable {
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

private struct MonitorToolView: View {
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

private struct KnownHostsAuditView: View {
    @State private var trustedHosts: [KnownHostTrustedRecordSnapshot] = []
    @State private var auditEvents: [HostKeyTrustAuditEvent] = []
    @State private var pendingForgetHost: KnownHostTrustedRecordSnapshot?
    @State private var errorMessage: String?

    var body: some View {
        ScreenScaffold(
            title: "Known Hosts",
            subtitle: "Review trusted host keys and recent trust decisions."
        ) {
            trustedHostsSection
            auditEventsSection
            if let errorMessage {
                Card {
                    CardRow(
                        title: "Audit unavailable",
                        subtitle: errorMessage,
                        leadingIcon: "exclamationmark.triangle",
                        leadingIconColor: DS.destructive
                    )
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    loadData()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh known hosts")
            }
        }
        .task {
            loadData()
        }
        .alert(item: $pendingForgetHost) { host in
            Alert(
                title: Text("Remove saved host key?"),
                message: Text("Nodex will ask again before trusting \(host.host):\(host.port)."),
                primaryButton: .destructive(Text("Remove")) {
                    forget(host)
                },
                secondaryButton: .cancel()
            )
        }
    }

    private var trustedHostsSection: some View {
        Card(title: "Trusted host keys") {
            if trustedHosts.isEmpty {
                EmptyStateCard(
                    icon: "checkmark.shield",
                    title: "No trusted hosts saved",
                    subtitle: "Nodex will prompt before saving a new SSH host key."
                )
            } else {
                ForEach(trustedHosts) { host in
                    trustedHostRow(host)
                }
            }
        }
    }

    private var auditEventsSection: some View {
        Card(title: "Recent trust decisions") {
            if auditEvents.isEmpty {
                EmptyStateCard(
                    icon: "clock.arrow.circlepath",
                    title: "No trust events yet",
                    subtitle: "When Nodex asks you to trust or reject a host key, the decision appears here."
                )
            } else {
                ForEach(auditEvents) { event in
                    auditEventRow(event)
                }
            }
        }
    }

    private func trustedHostRow(_ host: KnownHostTrustedRecordSnapshot) -> some View {
        HStack(alignment: .top, spacing: AppSpacing.m) {
            Image(systemName: "server.rack")
                .foregroundStyle(DS.accentPrimary)

            VStack(alignment: .leading, spacing: AppSpacing.xs + 2) {
                Text("\(host.host):\(host.port)")
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.textPrimary)
                Text("\(host.username) • \(host.keyType)")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                ExpandableValueText(value: host.fingerprint)
                Text("Trusted \(timestampText(host.trustedAt)) • Seen \(timestampText(host.lastSeenAt))")
                    .font(DS.captionWeakFont)
                    .foregroundStyle(DS.textTertiary)
            }

            Spacer(minLength: AppSpacing.s)

            Button("Remove", role: .destructive) {
                pendingForgetHost = host
            }
            .buttonStyle(.borderless)
        }
        .swipeActions {
            Button("Remove", role: .destructive) {
                pendingForgetHost = host
            }
        }
    }

    private func auditEventRow(_ event: HostKeyTrustAuditEvent) -> some View {
        HStack(alignment: .top, spacing: AppSpacing.m) {
            VStack(alignment: .leading, spacing: AppSpacing.xs + 2) {
                HStack(spacing: AppSpacing.s) {
                    Text("\(event.host):\(event.port)")
                        .font(DS.rowTitleFont)
                        .foregroundStyle(DS.textPrimary)
                    DSChip(text: event.action.title, style: chipStyle(for: event.action))
                }
                Text("\(event.username) • \(event.keyType)")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                ExpandableValueText(value: event.fingerprint)
                if let detail = event.detail, !detail.isEmpty {
                    Text(detail)
                        .font(DS.captionWeakFont)
                        .foregroundStyle(DS.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: AppSpacing.s)

            Text(timestampText(event.timestamp))
                .font(DS.captionWeakFont)
                .foregroundStyle(DS.textTertiary)
                .multilineTextAlignment(.trailing)
        }
    }

    private func chipStyle(for action: HostKeyTrustAuditAction) -> DSChipStyle {
        switch action {
        case .trusted:
            return .statusSuccess
        case .rejected:
            return .statusNeutral
        case .mismatchDetected:
            return .statusDanger
        case .forgotten:
            return .statusWarning
        }
    }

    private func timestampText(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened))
    }

    private func loadData() {
        do {
            trustedHosts = try KnownHostsStore.shared.trustedHosts()
            auditEvents = try KnownHostsStore.shared.recentAuditEvents(limit: 30)
            errorMessage = nil
        } catch {
            trustedHosts = []
            auditEvents = []
            errorMessage = error.localizedDescription
        }
    }

    private func forget(_ host: KnownHostTrustedRecordSnapshot) {
        do {
            try KnownHostsStore.shared.remove(host: host.host, port: host.port, username: host.username)
            loadData()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Long output (#56)

/// A concise result: when it finished, its size and the first lines. The full text is one tap away on a
/// dedicated selectable screen, so long output never sits among the controls.
private struct ToolOutputCard: View {
    let title: String
    let output: String
    let completedAt: Date
    var latestAttemptFailed = false

    var body: some View {
        let summary = ToolOutputSummary(output: output)
        let freshness = ToolResultFreshness.resolve(completedAt: completedAt, latestAttemptFailed: latestAttemptFailed)
        Card(title: title) {
            Text(freshness.label { $0.formatted(date: .omitted, time: .shortened) })
                .font(.subheadline)
                .foregroundStyle(latestAttemptFailed ? DS.warning : DS.textSecondary)
            if summary.isTruncated {
                Text(summary.preview)
                    .font(DS.codeFont)
                    .foregroundStyle(DS.textSecondary)
                NavigationLink {
                    ToolFullOutputView(title: title, output: output)
                } label: {
                    LabeledContent {
                        Text(summary.statusLine)
                    } label: {
                        Label("View full output", systemImage: "text.alignleft")
                    }
                }
            } else {
                Text(output)
                    .font(DS.codeFont)
                    .foregroundStyle(DS.textSecondary)
                    .textSelection(.enabled)
            }
        }
    }
}

/// The one place the whole output is shown. Back returns to the controls.
private struct ToolFullOutputView: View {
    let title: String
    let output: String

    var body: some View {
        ScreenScaffold(title: title) {
            Card {
                Text(output)
                    .font(DS.codeFont)
                    .foregroundStyle(DS.textSecondary)
                    .textSelection(.enabled)
            }
        }
    }
}
