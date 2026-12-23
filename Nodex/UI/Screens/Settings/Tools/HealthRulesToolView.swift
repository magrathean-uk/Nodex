import Foundation
import NodexCore
import SwiftUI
import UIKit

struct HealthRulesToolView: View {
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
    /// Set while iOS shows no notification from Nodex; read again on each return to the app.
    @State private var notificationProblem: String?
    @State private var alertsWhenPrivateHostIsSilent = false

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
                    reachabilityRows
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
            notificationProblem = await AppViewModel.backgroundNotificationProblem()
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
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { notificationProblem = await AppViewModel.backgroundNotificationProblem() }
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
    private var reachabilityRows: some View {
        let dependsOnNetwork = settings.backgroundChecksDependOnNetwork(for: settings.selectedServerID)
        CardRow(
            title: "Server reachability",
            subtitle: dependsOnNetwork
                ? "Checked from this device. This address only works on its own network or VPN: elsewhere the server "
                    + "counts as not checked, and no alert appears."
                : "Checked from this device, even while it is locked.",
            leadingIcon: "dot.radiowaves.left.and.right",
            leadingIconColor: DS.textSecondary,
            accessory: {
                DSChip(text: "Any time", style: .tagSecondary)
            }
        )
        if dependsOnNetwork {
            CardRow(
                title: "Alert When Silent",
                subtitle: "Report the server as unreachable whenever it does not answer, also from another network.",
                leadingIcon: "house",
                leadingIconColor: DS.textSecondary,
                accessory: {
                    Toggle("Alert When Silent", isOn: privateHostBinding)
                        .labelsHidden()
                }
            )
        }
    }

    private var privateHostBinding: Binding<Bool> {
        Binding(
            get: { alertsWhenPrivateHostIsSilent },
            set: { newValue in
                alertsWhenPrivateHostIsSilent = newValue
                settings.setAlertsWhenPrivateHostIsSilent(newValue, for: settings.selectedServerID)
            }
        )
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
        alertsWhenPrivateHostIsSilent = settings.alertsWhenPrivateHostIsSilent(for: settings.selectedServerID)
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
                    notificationProblem = await AppViewModel.backgroundNotificationProblem()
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
        if let notificationProblem { return notificationProblem }
        if let backgroundRefreshProblem { return backgroundRefreshProblem }
        if backgroundAlertsNote == .notScheduled {
            return "iOS did not schedule a check when alerts were turned on. Nodex asks again each time you leave the app."
        }
        let scope = serverName.map { "For \($0). " } ?? ""
        if let note = settings.backgroundCheckNote(for: settings.selectedServerID, rules: rules) {
            return "\(scope)\(note)"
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
