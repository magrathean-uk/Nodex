import Foundation
import NodexCore
import SwiftUI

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
    /// The server whose rules the open reset prompt named.
    @State private var resetTarget: HostConfig?
    @State private var editor: RuleEditor?
    @State private var backgroundAlertsEnabled = false
    @State private var alertsWhenPrivateHostIsSilent = false

    /// An open editor, bound to the server it was opened for.
    private struct RuleEditor: Identifiable {
        let serverID: UUID
        let draft: HealthRuleDraft
        let isNew: Bool
        var id: UUID { draft.id }
    }

    init(settings: SettingsState, initialAutoRun: Bool = false) {
        self.settings = settings
        self.initialAutoRun = initialAutoRun
    }

    var body: some View {
        ScreenScaffold(
            title: "Health Rules",
            subtitle: "What Nodex checks on the active server."
        ) {
            if !suggestedPacks.isEmpty {
                suggestedPacksSection
            }

            checkSection
            backgroundAlertsSection
            rulesSection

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
            discardOutcome()
            showingApplyDialog = false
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
                Text("Adds the baseline and \(pendingPack.title) rules a server does not have yet. Its own rules stay as they are.")
            }
        }
        .confirmationDialog(
            "Reset the rules of \(resetTarget?.displayName ?? "this server")?",
            isPresented: Binding(get: { resetTarget != nil }, set: { if !$0 { resetTarget = nil } }),
            titleVisibility: .visible,
            presenting: resetTarget
        ) { server in
            Button("Reset Rules", role: .destructive) { resetRules(of: server.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Removes every rule you added or changed and restores the baseline.")
        }
        .sheet(item: $editor) { editor in
            HealthRuleEditorView(
                draft: editor.draft,
                isNew: editor.isNew,
                existing: HealthRuleStorage.load(for: editor.serverID),
                onSave: { rule in store(rule, for: editor.serverID) },
                onDelete: { id in changeRules(of: [editor.serverID]) { rules in rules.filter { $0.id != id } } }
            )
        }
    }

    private var checkSection: some View {
        Card {
            CardRow(
                title: "Evaluate Now",
                subtitle: "Runs every enabled rule once when connected.",
                leadingIcon: "play.circle",
                leadingIconColor: DS.textSecondary,
                action: { Task { await evaluate() } },
                accessory: { if isEvaluating { ProgressView().controlSize(.small) } }
            )
            if !missingProbes.isEmpty, settings.selectedServerID != nil {
                CardRow(
                    title: "Add Probe Defaults",
                    subtitle: "Adds: \(missingProbes.map(title(for:)).joined(separator: ", ")).",
                    leadingIcon: "plus.circle",
                    leadingIconColor: DS.textSecondary,
                    action: addProbeDefaults
                )
            }
            CardRow(
                title: "Reset Rules",
                leadingIcon: "arrow.counterclockwise",
                leadingIconColor: DS.textSecondary,
                action: { resetTarget = selectedServer }
            )
        }
    }

    private var backgroundAlertsSection: some View {
        Card(footer: coversFailedServices ? nil : "No rule covers failed services, so a failed unit raises no alert.") {
            BackgroundAlertsToggle(
                serverID: settings.selectedServerID, title: "Background Alerts",
                onChange: { backgroundAlertsEnabled = $0 })
            if backgroundAlertsEnabled {
                reachabilityRows
            }
        }
    }

    private var rulesSection: some View {
        Card(title: "Rules", footer: rulesFooter) {
            ForEach(rules) { rule in
                CardRow(
                    title: title(for: rule),
                    subtitle: subtitle(for: rule),
                    value: rule.enabled ? "On" : "Off",
                    leadingIcon: "checklist",
                    leadingIconColor: rule.enabled ? DS.success : DS.textTertiary,
                    action: { edit(HealthRuleDraft(rule), isNew: false) },
                    accessory: {
                        if backgroundAlertsEnabled, rule.enabled {
                            DSChip(text: backgroundChipText(for: rule), style: .tagSecondary)
                        }
                    }
                )
                .accessibilityHint("Edits this rule")
            }
            CardRow(
                title: "New Rule",
                leadingIcon: "plus",
                leadingIconColor: DS.accentPrimary,
                action: { edit(HealthRuleDraft(), isNew: true) }
            )
        }
    }

    private var rulesFooter: String? {
        if rules.isEmpty {
            return "No rules. Background alerts then only tell you when the server does not answer."
        }
        return backgroundAlertsEnabled && hasOnHostRule
            ? "Rules marked “While unlocked” need an unlocked device and are skipped during a background check when this iPhone is locked."
            : nil
    }

    private var coversFailedServices: Bool {
        rules.contains { rule in
            guard case .anyServiceFailed(_, _, _, true) = rule else { return false }
            return true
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
        case .containersNotListed: return "The server could not list its containers without sudo."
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
            ForEach(suggestedPacks) { pack in
                CardRow(
                    title: pack.title,
                    subtitle: pack.subtitle,
                    leadingIcon: "heart.text.square",
                    leadingIconColor: DS.textSecondary,
                    action: canApply(pack) ? { presentApplyTargets(for: pack) } : nil,
                    accessory: {
                        if canApply(pack) {
                            DSChip(text: bulkTargets.count > 1 ? "Apply Pack" : "This Server", style: .tagAccent)
                        } else {
                            DSChip(text: "Added", style: .statusSuccess)
                        }
                    }
                )
            }
        }
    }

    /// False when this server has every rule of the pack and there is no other server to apply it to.
    private func canApply(_ pack: HealthRulePack) -> Bool {
        bulkTargets.count > 1
            || !HealthRulePackPolicy.missing(HealthRuleBulkApplyPolicy.ruleSet(for: pack.id), in: rules).isEmpty
    }

    private var missingProbes: [HealthRule] {
        HealthRulePackPolicy.missing(HealthRuleStorage.probeDefaults(), in: rules)
    }

    private func addProbeDefaults() {
        guard let serverID = settings.selectedServerID else { return }
        changeRules(of: [serverID]) { HealthRulePackPolicy.adding(HealthRuleStorage.probeDefaults(), to: $0) }
    }

    private func edit(_ draft: HealthRuleDraft, isNew: Bool) {
        guard let serverID = settings.selectedServerID else { return }
        editor = RuleEditor(serverID: serverID, draft: draft, isNew: isNew)
    }

    private func store(_ rule: HealthRule, for serverID: UUID) {
        changeRules(of: [serverID]) { rules in
            rules.contains { $0.id == rule.id } ? rules.map { $0.id == rule.id ? rule : $0 } : rules + [rule]
        }
    }

    /// The one way rules change: each server's own stored rules are the starting point, and an earlier result, or
    /// one still on its way, never stands beside rules it was not made with.
    private func changeRules(of serverIDs: [UUID], _ change: ([HealthRule]) -> [HealthRule]) {
        for serverID in serverIDs {
            HealthRuleStorage.save(change(HealthRuleStorage.load(for: serverID)), for: serverID)
        }
        guard let selected = settings.selectedServerID, serverIDs.contains(selected) else { return }
        discardOutcome()
        rules = HealthRuleStorage.load(for: selected)
    }

    private func discardOutcome() {
        evaluationGeneration += 1
        isEvaluating = false
        outcome = nil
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
        changeRules(of: target.serverIDs) {
            HealthRulePackPolicy.adding(HealthRuleBulkApplyPolicy.ruleSet(for: pack.id), to: $0)
        }
        pendingPack = nil
    }

    private func resetRules(of serverID: UUID) {
        changeRules(of: [serverID]) { _ in HealthRuleStorage.defaultRules() }
    }

    private func reloadRules() {
        rules = HealthRuleStorage.load(for: settings.selectedServerID)
        outcome = nil
        backgroundAlertsEnabled = settings.isBackgroundAlertsEnabled(for: settings.selectedServerID)
        alertsWhenPrivateHostIsSilent = settings.alertsWhenPrivateHostIsSilent(for: settings.selectedServerID)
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
        case .anyServiceFailed: return "Any failed service"
        case .containerDown(_, let name, _, _): return "Container \(name)"
        }
    }

    private func subtitle(for rule: HealthRule) -> String {
        switch rule {
        case .threshold(_, _, let warning, let critical, _):
            return "Warn \(Int(warning))%, critical \(Int(critical))%"
        case .serviceFailed(_, _, let severity, _),
             .portClosed(_, _, let severity, _),
             .httpCheck(_, _, _, let severity, _),
             .containerDown(_, _, let severity, _):
            return "Raises \(severity.rawValue)"
        case .anyServiceFailed(_, let excluding, let severity, _):
            return excluding.isEmpty
                ? "Raises \(severity.rawValue)"
                : "Raises \(severity.rawValue), except for \(excluding.joined(separator: ", "))"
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

    /// Saves the rules of one server. Alerts the new rules no longer raise go with their delivered notifications,
    /// so that the next check does not call them resolved.
    @MainActor
    static func save(_ rules: [HealthRule], for serverID: UUID?) {
        guard let serverID else { return }
        let previous = HealthRuleStore.load(for: serverID)
        guard rules != previous else { return }
        HealthRuleStore.save(rules, for: [serverID])
        let outdated = BackgroundAlertStore.rulesChanged(serverID: serverID, from: previous, to: rules)
        NotificationService.shared.clearDelivered(serverID: serverID, findingIDs: outdated)
        guard HealthRuleChange.needsCheck(from: previous, to: rules) else { return }
        let now = Date()
        Task { await HealthWidgetCacheWriter.shared.markPartial(checkedBy: [serverID: now]) }
    }
}
