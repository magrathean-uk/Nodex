import Foundation
import NodexCore
import SwiftUI

// MARK: - Tools Section (history + security combined)

extension SettingsView {
    var toolsSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            sectionHeader("Tools")
            Card {
                NavigationLink {
                    HistoryView()
                } label: {
                    CardRow(
                        title: "Metrics History",
                        leadingIcon: "chart.xyaxis.line",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.metricsHistory")

                CardDivider()

                NavigationLink {
                    KnownHostsAuditView()
                } label: {
                    CardRow(
                        title: "Known Hosts",
                        subtitle: "Trusted host keys and recent trust decisions.",
                        leadingIcon: "checkmark.shield",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.knownHosts")

                CardDivider()

                NavigationLink {
                    SSHKeyLibraryView()
                } label: {
                    let count = SSHKeyStore.shared.keys.count
                    CardRow(
                        title: "SSH Keys",
                        value: count == 0 ? "None" : "\(count)",
                        leadingIcon: "key.horizontal",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)

                CardDivider()

                NavigationLink {
                    TmuxWorkspaceView(settings: settings)
                } label: {
                    let server = selectedServer
                    CardRow(
                        title: "tmux Workspace",
                        subtitle: "Remote-only resumable shell session.",
                        value: server?.tmuxEnabled == true ? "On" : "Off",
                        leadingIcon: "terminal",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.tmuxWorkspace")

                CardDivider()

                NavigationLink {
                    DiagnosticsToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "Diagnostics",
                        subtitle: "Local report with SSH logs and command timing.",
                        leadingIcon: "stethoscope",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)

                CardDivider()

                NavigationLink {
                    SSHConfigImportToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "SSH Config Import",
                        subtitle: "Parse aliases, identity files, ProxyJump, and local forwards.",
                        leadingIcon: "square.and.arrow.down",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)

                CardDivider()

                NavigationLink {
                    HealthRulesToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "Health Rules",
                        subtitle: "Thresholds for CPU, disk, services, ports, HTTP, and GPU.",
                        leadingIcon: "heart.text.square",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)

                CardDivider()

                NavigationLink {
                    AppLockSettingsToolView()
                } label: {
                    CardRow(
                        title: "App Lock",
                        subtitle: "Require Face ID, Touch ID, or passcode after backgrounding.",
                        leadingIcon: "lock.shield",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)

                CardDivider()

                NavigationLink {
                    SupportBundleToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "Support Bundle",
                        subtitle: "Download a bounded server support archive.",
                        leadingIcon: "shippingbox",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)

                CardDivider()

                NavigationLink {
                    SnippetsToolView(settings: settings)
                } label: {
                    CardRow(
                        title: "Snippets",
                        subtitle: "Saved safe commands for the tmux workspace.",
                        leadingIcon: "text.badge.plus",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)

                CardDivider()

                ForEach(Array(MonitorToolKind.allCases.enumerated()), id: \.element) { index, kind in
                    NavigationLink {
                        MonitorToolView(kind: kind, settings: settings)
                    } label: {
                        CardRow(
                            title: kind.title,
                            subtitle: kind.subtitle,
                            leadingIcon: kind.icon,
                            leadingIconColor: DS.textSecondary,
                            accessory: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                    .foregroundStyle(DS.textTertiary)
                            }
                        )
                    }
                    .buttonStyle(.plain)
                    if index < MonitorToolKind.allCases.count - 1 {
                        CardDivider()
                    }
                }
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
    @State private var statusMessage: String?
    @State private var isWorking = false
    @State private var showKillConfirmation = false

    private var selectedServer: HostConfig? {
        guard let id = settings.selectedServerID else { return nil }
        return settings.servers.first(where: { $0.id == id })
    }

    var body: some View {
        ScreenScaffold(
            title: "tmux Workspace",
            subtitle: "Resume an app-owned remote shell session after reconnect.",
            eyebrow: "Tools"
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
        .alert("Kill tmux session?", isPresented: $showKillConfirmation) {
            Button("Kill", role: .destructive) {
                Task { await runAction { await settings.killTmuxWorkspace() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This kills only Nodex's tmux session on the selected server.")
        }
    }

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Status")
            Card {
                if let server = selectedServer {
                    VStack(spacing: 0) {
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
                            CardDivider()
                            Text(statusMessage)
                                .font(DS.rowSubtitleFont)
                                .foregroundStyle(statusMessage.lowercased().contains("fail") || statusMessage.lowercased().contains("not available") ? DS.destructive : DS.textSecondary)
                                .padding(.horizontal, DS.rowHorizontalPadding)
                                .padding(.vertical, AppSpacing.s + 2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                } else {
                    CardRow(title: "No server selected", leadingIcon: "server.rack", leadingIconColor: DS.textSecondary)
                }
            }
        }
    }

    private var commandSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Send")
            Card {
                VStack(alignment: .leading, spacing: AppSpacing.m) {
                    TextField("Command", text: $commandText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(DS.codeFont)
                        .textFieldStyle(.plain)
                        .padding(AppSpacing.m)
                        .background(DS.surfaceSecondary, in: RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous))

                    HStack {
                        Button("Send") {
                            Task { await sendCommand() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking || selectedServer?.tmuxEnabled != true || commandText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button("Interrupt") {
                            Task { await runAction { await settings.interruptTmuxWorkspace() } }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isWorking || selectedServer?.tmuxEnabled != true)

                        Spacer()

                        Button("Kill", role: .destructive) {
                            showKillConfirmation = true
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .disabled(isWorking || selectedServer?.tmuxEnabled != true)
                    }
                }
                .padding(DS.cardPadding)
            }
        }
    }

    private var outputSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Remote Scrollback")
            if output.isEmpty {
                EmptyStateCard(
                    icon: "terminal",
                    title: "No output captured",
                    subtitle: selectedServer?.tmuxEnabled == true ? "Refresh or send a command." : "Enable tmux workspace first."
                )
            } else {
                ScrollView {
                    Text(output)
                        .font(DS.codeFont)
                        .foregroundStyle(DS.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(DS.cardPadding)
                }
                .frame(minHeight: 220)
                .background(DS.cardFill, in: RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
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

    private func toggleWorkspace(enabled: Bool) async {
        await runAction {
            await settings.setTmuxWorkspaceEnabled(enabled)
        }
        if enabled, selectedServer?.tmuxEnabled == true {
            await refreshCapture()
        }
    }

    private func sendCommand() async {
        let command = commandText
        await runAction { await settings.sendToTmuxWorkspace(command) }
        commandText = ""
        try? await Task.sleep(nanoseconds: 300_000_000)
        await refreshCapture()
    }

    private func refreshCapture() async {
        await runAction { await settings.captureTmuxWorkspace(lines: 2000) }
    }

    private func runAction(_ action: () async -> QuickActionResult) async {
        isWorking = true
        defer { isWorking = false }
        switch await action() {
        case .success(let message):
            statusMessage = message.isEmpty ? "Ready." : message
            if message.contains("\n") || message.hasPrefix("$") || message.count > 80 {
                output = message
            }
        case .failure(let message):
            statusMessage = message
        }
    }
}

private struct DiagnosticsToolView: View {
    let settings: SettingsState
    @State private var report = ""
    @State private var reportURL: URL?
    @State private var isWorking = false

    var body: some View {
        ScreenScaffold(
            title: "Diagnostics",
            subtitle: "Local-only report. No external telemetry.",
            eyebrow: "Tools"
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
                    CardDivider()
                    ShareLink(item: reportURL) {
                        CardRow(
                            title: "Share Diagnostics",
                            value: "TXT",
                            leadingIcon: "square.and.arrow.up",
                            leadingIconColor: DS.textSecondary
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if !report.isEmpty {
                Card {
                    ScrollView {
                        Text(report)
                            .font(DS.codeFont)
                            .foregroundStyle(DS.textSecondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(DS.cardPadding)
                    }
                    .frame(minHeight: 260)
                }
            }
        }
    }

    private func generate() async {
        isWorking = true
        defer { isWorking = false }
        let output = await settings.localDiagnosticsReport()
        report = output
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
    @State private var candidates: [SSHConfigHostCandidate] = []
    @State private var statusMessage: String?

    var body: some View {
        ScreenScaffold(
            title: "SSH Config Import",
            subtitle: "Paste host blocks from ssh_config.",
            eyebrow: "Tools"
        ) {
            Card {
                VStack(alignment: .leading, spacing: AppSpacing.m) {
                    TextEditor(text: $rawConfig)
                        .font(DS.codeFont)
                        .frame(minHeight: 180)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(AppSpacing.s)
                        .background(DS.surfaceSecondary, in: RoundedRectangle(cornerRadius: DS.cardRadiusSmall, style: .continuous))

                    HStack {
                        Button("Parse") {
                            parse()
                        }
                        .buttonStyle(.bordered)

                        Button("Import") {
                            let imported = settings.importSSHConfigHosts(candidates)
                            statusMessage = "Imported \(imported) host\(imported == 1 ? "" : "s")."
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(candidates.isEmpty)
                    }

                    if let statusMessage {
                        Text(statusMessage)
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                    }
                }
                .padding(DS.cardPadding)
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
                        if index < candidates.count - 1 { CardDivider() }
                    }
                }
            }
        }
    }

    private func parse() {
        candidates = SSHConfigImportPolicy.parse(rawConfig)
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
    @State private var findings: [HealthFinding] = []
    @State private var isEvaluating = false
    @State private var didAutoRun = false
    @State private var pendingPack: HealthRulePack?
    @State private var showingApplyDialog = false
    @State private var backgroundAlertsEnabled = false
    @State private var backgroundAlertsNote: BackgroundAlertsNote = .none

    private enum BackgroundAlertsNote: Equatable {
        case none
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
            subtitle: "Local thresholds plus optional remote probes.",
            eyebrow: "Tools"
        ) {
            if !suggestedPacks.isEmpty {
                suggestedPacksSection
            }

            Card {
                CardRow(
                    title: "Evaluate Now",
                    subtitle: "Checks current metrics, failed services, ports, HTTP, and GPU when connected.",
                    leadingIcon: "play.circle",
                    leadingIconColor: DS.textSecondary,
                    action: { Task { await evaluate() } },
                    accessory: { if isEvaluating { ProgressView().controlSize(.small) } }
                )
                CardDivider()
                CardRow(
                    title: "Add Probe Defaults",
                    subtitle: "Adds HTTPS port, HTTP health, and GPU rules.",
                    leadingIcon: "plus.circle",
                    leadingIconColor: DS.textSecondary,
                    action: addProbeDefaults
                )
                CardDivider()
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
                    CardDivider()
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

            Card {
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
                    if index < rules.count - 1 { CardDivider() }
                }
            }

            if backgroundAlertsEnabled, hasOnHostRule {
                Text("Rules marked “While unlocked” need an unlocked device and are skipped during a background check when this iPhone is locked.")
                    .font(DS.metricLabelFont)
                    .foregroundStyle(DS.textTertiary)
                    .padding(.horizontal, DS.rowHorizontalPadding)
            }

            if !findings.isEmpty {
                Card {
                    ForEach(Array(findings.enumerated()), id: \.element.id) { index, finding in
                        CardRow(
                            title: finding.title,
                            subtitle: finding.message,
                            value: finding.severity.rawValue.capitalized,
                            leadingIcon: "exclamationmark.triangle",
                            leadingIconColor: color(for: finding.severity)
                        )
                        if index < findings.count - 1 { CardDivider() }
                    }
                }
            }
        }
        .task {
            reloadRules()
            guard initialAutoRun, !didAutoRun else { return }
            didAutoRun = true
            await evaluate()
        }
        .onChange(of: settings.selectedServerID) { _, _ in
            reloadRules()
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

    private func evaluate() async {
        isEvaluating = true
        defer { isEvaluating = false }
        findings = await settings.evaluateHealthRules(rules)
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
        Card {
            VStack(alignment: .leading, spacing: 0) {
                Text("Suggested Packs")
                    .font(DS.eyebrowFont)
                    .tracking(AppTracking.eyebrow)
                    .textCase(.uppercase)
                    .foregroundStyle(DS.textTertiary)
                    .padding(.horizontal, DS.rowHorizontalPadding)
                    .padding(.top, AppSpacing.m)
                    .padding(.bottom, AppSpacing.xs)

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
                    if index < suggestedPacks.count - 1 {
                        CardDivider()
                    }
                }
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
        findings = []
        pendingPack = nil
    }

    private func resetRules() {
        rules = HealthRuleStorage.defaultRules()
        findings = []
        HealthRuleStorage.save(rules, for: settings.selectedServerID)
    }

    private func reloadRules() {
        rules = HealthRuleStorage.load(for: settings.selectedServerID)
        findings = []
        backgroundAlertsEnabled = settings.isBackgroundAlertsEnabled(for: settings.selectedServerID)
        backgroundAlertsNote = .none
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
                let serverID = settings.selectedServerID
                Task {
                    let result = await settings.setBackgroundAlerts(enabled: newValue, for: serverID)
                    backgroundAlertsEnabled = settings.isBackgroundAlertsEnabled(for: serverID)
                    switch result {
                    case .applied: backgroundAlertsNote = .none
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
        case .none:
            break
        }
        let serverName = selectedServer?.displayName
        guard backgroundAlertsEnabled else {
            if let serverName {
                return "Notify when checks fail on \(serverName), even with Nodex closed."
            }
            return "Notify when checks fail, even with Nodex closed."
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
// of truth.
enum HealthRuleStorage {
    private static let key = "com.nodex.healthRulesByServer"
    private static let legacyKey = "com.nodex.healthRules"

    static func defaultRules() -> [HealthRule] {
        HealthRulePackPolicy.pack(id: .baseline).rules
    }

    static func probeDefaults() -> [HealthRule] {
        [
            .portClosed(id: UUID(), port: 443, severity: .warning, enabled: true),
            .httpCheck(id: UUID(), name: "HTTPS health", url: "https://127.0.0.1/", severity: .critical, enabled: true),
            .gpuThreshold(id: UUID(), warning: 70, critical: 90, enabled: true)
        ]
    }

    static func load(for serverID: UUID?) -> [HealthRule] {
        guard let serverID else { return defaultRules() }
        if let scoped = loadAll()[serverID], !scoped.isEmpty {
            return scoped
        }
        guard let data = UserDefaults.standard.data(forKey: legacyKey),
              let decoded = try? JSONDecoder().decode([HealthRule].self, from: data),
              !decoded.isEmpty
        else { return defaultRules() }
        return decoded
    }

    static func save(_ rules: [HealthRule], for serverID: UUID?) {
        guard let serverID else { return }
        save(rules, for: [serverID])
    }

    static func save(_ rules: [HealthRule], for serverIDs: [UUID]) {
        let targetIDs = Array(Set(serverIDs))
        guard !targetIDs.isEmpty else { return }

        var all = loadAll()
        for serverID in targetIDs {
            all[serverID] = rules
        }
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private static func loadAll() -> [UUID: [HealthRule]] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([UUID: [HealthRule]].self, from: data)
        else { return [:] }
        return decoded
    }
}

private struct AppLockSettingsToolView: View {
    @AppStorage("com.nodex.appLock.enabled") private var enabled = false

    var body: some View {
        ScreenScaffold(
            title: "App Lock",
            subtitle: "Protect hosts, keys, logs, and screenshots on return.",
            eyebrow: "Security"
        ) {
            Card {
                CardRow(
                    title: "Require device authentication",
                    subtitle: "Uses Face ID, Touch ID, or passcode. Diagnostics stay local.",
                    leadingIcon: "lock.shield",
                    leadingIconColor: enabled ? DS.success : DS.textSecondary,
                    accessory: {
                        Toggle("", isOn: $enabled)
                            .labelsHidden()
                            .accessibilityLabel("Require device authentication")
                            .tint(DS.accentPrimary)
                    }
                )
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
            subtitle: "Bounded remote archive plus local diagnostics and action evidence.",
            eyebrow: "Tools"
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
                CardDivider()
                CardRow(
                    title: "Create Bundle",
                    subtitle: "Downloads a compressed archive over the existing SSH session.",
                    leadingIcon: "arrow.down.doc",
                    leadingIconColor: DS.textSecondary,
                    action: { Task { await createBundle() } },
                    accessory: { if isWorking { ProgressView().controlSize(.small) } }
                )
                if let bundleURL {
                    CardDivider()
                    ShareLink(item: bundleURL) {
                        CardRow(
                            title: "Share Bundle",
                            value: "Bundle",
                            leadingIcon: "square.and.arrow.up",
                            leadingIconColor: DS.textSecondary
                        )
                    }
                    .buttonStyle(.plain)
                }
                if let statusMessage {
                    CardDivider()
                    Text(statusMessage)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(statusMessage.lowercased().contains("fail") ? DS.destructive : DS.textSecondary)
                        .padding(.horizontal, DS.rowHorizontalPadding)
                        .padding(.vertical, AppSpacing.s + 2)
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
        isWorking = true
        defer { isWorking = false }
        do {
            bundleURL = try await settings.createSupportBundle(includeDocker: includeDocker)
            statusMessage = "Bundle ready."
        } catch {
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
    @State private var isRunning = false
    @State private var pendingSnippet: PendingSnippetRun?

    var body: some View {
        ScreenScaffold(
            title: "Snippets",
            subtitle: "Reusable commands for the app-owned tmux workspace.",
            eyebrow: "Tools"
        ) {
            Card {
                VStack(alignment: .leading, spacing: AppSpacing.m) {
                    TextField("Title", text: $title)
                        .dsInputField()
                    TextField("Command", text: $command)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .dsInputField()
                    HStack(spacing: AppSpacing.s) {
                        Button("Add") { addSnippet() }
                            .buttonStyle(DSPrimaryButtonStyle())
                            .disabled(title.isEmpty || command.isEmpty)
                        Button("Defaults") { resetDefaults() }
                            .buttonStyle(DSSecondaryButtonStyle())
                    }
                    if let statusMessage {
                        Text(statusMessage)
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(statusMessage.lowercased().contains("fail") ? DS.destructive : DS.success)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .padding(DS.cardPadding)
                .animation(DS.springSnappy, value: statusMessage)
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
                        accessory: { if isRunning { ProgressView().controlSize(.small) } }
                    )
                    if index < snippets.count - 1 { CardDivider() }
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
            Task { await run { await settings.runSnippet(snippet) } }
        case .sendWithConfirmation:
            pendingSnippet = PendingSnippetRun(
                snippet: snippet, serverID: settings.snippetTargetID, serverName: settings.snippetTargetName)
        }
    }

    private func confirm(_ pending: PendingSnippetRun) {
        Task { await run { await settings.runSnippet(pending.snippet, confirmedFor: pending.serverID) } }
    }

    private func run(_ send: () async -> QuickActionResult) async {
        isRunning = true
        defer { isRunning = false }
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
    @State private var isWorking = false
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
        ScreenScaffold(title: kind.title, subtitle: kind.subtitle, eyebrow: "Monitor") {
            controls
            if showsSavedSearches {
                savedSearchesSection
            }
            if !output.isEmpty {
                Card {
                    ScrollView {
                        Text(output)
                            .font(DS.codeFont)
                            .foregroundStyle(DS.textSecondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(DS.cardPadding)
                    }
                    .frame(minHeight: 280)
                }
            }
        }
        .task {
            guard initialAutoRun, !didAutoRun else { return }
            didAutoRun = true
            await run()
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
                VStack(alignment: .leading, spacing: AppSpacing.m) {
                    TextField("Service", text: $service)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .dsInputField()
                    TextField("Search", text: $search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .dsInputField()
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

                        Text(logWindowSummary)
                            .font(DS.captionWeakFont)
                            .foregroundStyle(DS.textTertiary)
                    }
                    runButton
                }
                .padding(DS.cardPadding)
            }
        case .processes:
            Card {
                VStack(alignment: .leading, spacing: AppSpacing.m) {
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
                .padding(DS.cardPadding)
            }
        case .dockerLogs:
            Card {
                VStack(alignment: .leading, spacing: AppSpacing.m) {
                    TextField("Container", text: $containerID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .dsInputField()
                    TextField("Search", text: $search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .dsInputField()
                    Stepper("Window \(Int(logWindowMinutes)) minutes", value: $logWindowMinutes, in: 30...720, step: 30)
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: logWindowMinutes)
                    runButton
                        .disabled(containerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(DS.cardPadding)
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
        Card {
            VStack(alignment: .leading, spacing: AppSpacing.m) {
                HStack(spacing: AppSpacing.s) {
                    DSSectionHeader(title: "Saved Searches")
                    Spacer()
                    Button("Save Current") {
                        saveCurrentSearch()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!canSaveCurrentSearch)
                }

                if savedLogSearches.isEmpty {
                    Text("Save repeat log hunts and rerun them in one tap.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: AppSpacing.s) {
                            ForEach(savedLogSearches) { savedSearch in
                                Button(savedSearch.name) {
                                    apply(savedSearch)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .contextMenu {
                                    Button("Delete", role: .destructive) {
                                        settings.deleteLogSearch(savedSearch.id)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(DS.cardPadding)
        }
    }

    private var runButton: some View {
        Button {
            Task { await run() }
        } label: {
            HStack(spacing: AppSpacing.s) {
                if isWorking {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                        .scaleEffect(0.85)
                }
                Text(isWorking ? "Running…" : "Run")
            }
        }
        .buttonStyle(DSPrimaryButtonStyle())
        .disabled(isWorking)
        .animation(DS.microFade, value: isWorking)
    }

    private func run() async {
        isWorking = true
        defer { isWorking = false }
        switch kind {
        case .logs:
            output = await settings.fetchLogExplorer(
                LogExplorerRequest(
                    minutesBack: Int(logWindowMinutes),
                    lines: 1_000,
                    severity: logSeverity.requestSeverity,
                    service: service.isEmpty ? nil : service,
                    search: search.isEmpty ? nil : search,
                    windowEnd: logWindowEnd
                )
            )
        case .processes:
            output = await settings.fetchProcessInspector(sort: processSort, limit: Int(limit))
        case .storage:
            output = await settings.fetchStorageHealth()
        case .security:
            output = await settings.fetchSecurityUpdateReport()
        case .discovery:
            output = await settings.fetchAutoDiscoveryReport()
        case .anomalies:
            output = settings.anomalyReport()
        case .uptime:
            output = await settings.runUptimeChecks(defaultUptimeChecks())
        case .dockerLogs:
            output = await settings.fetchDockerLogExplorer(
                containerID: containerID,
                lines: 1_000,
                sinceMinutes: Int(logWindowMinutes),
                search: search.isEmpty ? nil : search
            )
        case .integrations:
            output = await settings.fetchIntegrationMetrics()
        case .shortcuts:
            output = settings.shortcutCatalogReport()
        }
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

    private var logWindowSummary: String {
        let end = effectiveLogWindowEnd
        let start = end.addingTimeInterval(-Double(Int(logWindowMinutes) * 60))
        return "\(logTime(start)) to \(logTime(end))"
    }

    private func logTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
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
            subtitle: "Review trusted host keys and recent trust decisions.",
            eyebrow: "Security"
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
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Trusted host keys")
            if trustedHosts.isEmpty {
                EmptyStateCard(
                    icon: "checkmark.shield",
                    title: "No trusted hosts saved",
                    subtitle: "Nodex will prompt before saving a new SSH host key."
                )
            } else {
                Card {
                    VStack(spacing: 0) {
                        ForEach(Array(trustedHosts.enumerated()), id: \.element.id) { index, host in
                            trustedHostRow(host)
                            if index < trustedHosts.count - 1 {
                                CardDivider()
                            }
                        }
                    }
                }
            }
        }
    }

    private var auditEventsSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            DSSectionHeader(title: "Recent trust decisions")
            if auditEvents.isEmpty {
                EmptyStateCard(
                    icon: "clock.arrow.circlepath",
                    title: "No trust events yet",
                    subtitle: "When Nodex asks you to trust or reject a host key, the decision appears here."
                )
            } else {
                Card {
                    VStack(spacing: 0) {
                        ForEach(Array(auditEvents.enumerated()), id: \.element.id) { index, event in
                            auditEventRow(event)
                            if index < auditEvents.count - 1 {
                                CardDivider()
                            }
                        }
                    }
                }
            }
        }
    }

    private func trustedHostRow(_ host: KnownHostTrustedRecordSnapshot) -> some View {
        HStack(alignment: .top, spacing: AppSpacing.m) {
            Image(systemName: "server.rack")
                .font(.system(size: DS.leadingIconSize, weight: .semibold))
                .foregroundStyle(DS.accentPrimary)
                .frame(width: DS.iconChipSize, height: DS.iconChipSize)
                .background(DS.accentPrimary.opacity(0.14), in: RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous))

            VStack(alignment: .leading, spacing: AppSpacing.xs + 2) {
                Text("\(host.host):\(host.port)")
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.textPrimary)
                Text("\(host.username) • \(host.keyType)")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                Text(host.fingerprint)
                    .font(DS.codeFont)
                    .foregroundStyle(DS.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                Text("Trusted \(timestampText(host.trustedAt)) • Seen \(timestampText(host.lastSeenAt))")
                    .font(DS.captionWeakFont)
                    .foregroundStyle(DS.textTertiary)
            }

            Spacer(minLength: AppSpacing.s)

            Button("Remove") {
                pendingForgetHost = host
            }
            .font(DS.rowTitleFont)
            .foregroundStyle(DS.destructive)
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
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
                Text(event.fingerprint)
                    .font(DS.codeFont)
                    .foregroundStyle(DS.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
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
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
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
