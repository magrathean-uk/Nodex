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
        if isDemoMode { return simulatedHealthOutcome(enabled) }
        guard connectionState == .connected else {
            return ForegroundHealthEvaluator.evaluate(
                rules: enabled, facts: nil, coverage: .none, unavailable: .notConnected, checkedAt: .now)
        }
        var facts: HealthFacts?
        var coverage = BackgroundFactCoverage.none
        var unavailable: HealthRuleUnavailableReason?
        do {
            // Sends nothing when no rule needs a reading from the host.
            let result = try await monitoringService.fetchBackgroundHostFacts(host: host, rules: enabled)
            facts = result.facts
            coverage = result.coverage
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

    /// The demo has no server to ask, so the rules are judged by what its screens show. What none of them shows (a
    /// port, a web address) counts as fine.
    private func simulatedHealthOutcome(_ rules: [HealthRule]) -> ForegroundHealthOutcome {
        var ports: Set<Int> = []
        var webChecks: [String: Bool] = [:]
        var containers: [String: HealthContainerState] = [:]
        for container in dockerContainers {
            containers[container.name] = container.isRunning ? .running : .down(container.status.rawValue)
        }
        for rule in rules {
            switch rule {
            case .portClosed(_, let port, _, _):
                ports.insert(port)
            case .httpCheck(_, let name, _, _, _):
                webChecks[name] = true
            default:
                break
            }
        }
        let memory = overview.memTotalBytes > 0
            ? Double(overview.memUsedBytes) / Double(overview.memTotalBytes) * 100 : nil
        let facts = HealthFacts(
            cpuUsage: overview.cpuUsagePercent, memoryUsage: memory, diskUsage: overview.rootVolume?.usagePercent,
            failedServices: Set(services.filter { $0.state == .failed }.map(\.name)), openPorts: ports,
            httpResults: webChecks, containers: containers)
        return ForegroundHealthEvaluator.evaluate(
            rules: rules, facts: facts,
            coverage: BackgroundFactCoverage(
                portsEnumerated: true, failedServicesEnumerated: hasServiceListing,
                containersEnumerated: dockerContainersLoaded),
            unavailable: nil, checkedAt: .now)
    }
}
