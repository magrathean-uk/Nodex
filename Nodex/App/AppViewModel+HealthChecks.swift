import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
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
