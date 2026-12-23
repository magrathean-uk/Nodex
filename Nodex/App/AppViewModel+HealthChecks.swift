import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    func currentHealthFacts() -> HealthFacts {
        let memoryUsage: Double? =
            overview.memTotalBytes > 0
            ? (Double(overview.memUsedBytes) / Double(overview.memTotalBytes)) * 100
            : nil
        let diskUsage: Double? =
            overview.rootTotalBytes > 0
            ? (Double(overview.rootUsedBytes) / Double(overview.rootTotalBytes)) * 100
            : nil
        let failedServices = Set(
            services
                .filter { $0.state == .failed || $0.activeState == "failed" || $0.subState == "failed" }
                .map(\.name)
        )

        return HealthFacts(
            cpuUsage: (overview.cpuUsagePercent.isFinite && !overview.cpuIsWaiting) ? overview.cpuUsagePercent : nil,
            memoryUsage: memoryUsage,
            diskUsage: diskUsage,
            failedServices: failedServices
        )
    }

    func evaluateHealthRules(_ rules: [HealthRule]) async -> [HealthFinding] {
        let host = hostConfig
        var facts = currentHealthFacts()
        if connectionState == .connected {
            if let probeFacts = try? await monitoringService.fetchHealthProbeFacts(host: host, rules: rules) {
                guard !Task.isCancelled, selectedServerID == host.id else { return [] }
                facts.openPorts.formUnion(probeFacts.openPorts)
                facts.httpResults.merge(probeFacts.httpResults) { _, new in new }
                facts.gpuUsage = probeFacts.gpuUsage ?? facts.gpuUsage
            }
        }
        return HealthRuleEngine.evaluate(rules: rules, facts: facts)
    }

    /// Foreground Evaluate Now (#34). Reads the facts on the host with the same coverage rules as the
    /// background check, so a rule whose reading could not be gathered is reported as unevaluated rather
    /// than judged from empty defaults. Returns nil when the server changed or the task was cancelled
    /// while the probe ran, so a superseded run cannot replace another server's results.
    func evaluateHealthRulesOutcome(_ rules: [HealthRule]) async -> ForegroundHealthOutcome? {
        let host = hostConfig
        let enabled = rules.filter(\.enabled)
        guard connectionState == .connected else {
            return ForegroundHealthEvaluator.evaluate(
                rules: enabled, facts: nil, coverage: .none, unavailable: .notConnected, checkedAt: .now)
        }
        var facts: HealthFacts?
        var coverage = BackgroundFactCoverage.none
        var unavailable: HealthRuleUnavailableReason?
        do {
            if try BackgroundHostFactsPolicy.command(for: enabled) != nil {
                let result = try await monitoringService.fetchBackgroundHostFacts(host: host, rules: enabled)
                facts = result.facts
                coverage = result.coverage
            } else {
                facts = HealthFacts()
            }
        } catch {
            unavailable = .probeFailed
        }
        guard !Task.isCancelled, selectedServerID == host.id else { return nil }
        let firing = AlertReNotificationPolicy.firingSeverities(
            BackgroundAlertStore.loadState().firing[host.id] ?? [:])
        return ForegroundHealthEvaluator.evaluate(
            rules: enabled, facts: facts, coverage: coverage, unavailable: unavailable, checkedAt: .now,
            firing: firing)
    }
}
