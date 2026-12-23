import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    /// A tool that read nothing fails; it never hands this over as something the server said.
    static var toolNeedsConnection: QuickActionResult { .failure("Connect to the server first.") }

    func fetchProcessInspector(sort: NodexCore.ProcessSort, limit: Int) async -> QuickActionResult {
        if isDemoMode {
            return .success("""
            PID PPID USER %CPU %MEM STAT ELAPSED COMMAND
            234 1 root 12.5 4.2 S 02:10 python3 backend.py
            456 1 www-data 5.2 8.1 S 01:44 nginx worker
            """)
        }
        guard connectionState == .connected else { return Self.toolNeedsConnection }
        do {
            return .success(
                try await monitoringService.fetchProcessInspector(host: hostConfig, sort: sort, limit: limit))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func fetchStorageHealth() async -> QuickActionResult {
        if isDemoMode {
            return .success("No storage findings.")
        }
        guard connectionState == .connected else { return Self.toolNeedsConnection }
        do {
            let report = try await monitoringService.fetchStorageHealth(host: hostConfig)
            return .success(formatFindings(report.findings, empty: "No storage findings."))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func fetchSecurityUpdateReport() async -> QuickActionResult {
        if isDemoMode {
            return .success("Updates: 2\nOpen ports: 22, 80, 443\nFailed SSH logins: 0\nReboot required: no")
        }
        guard connectionState == .connected else { return Self.toolNeedsConnection }
        do {
            let report = try await monitoringService.fetchSecurityUpdateReport(host: hostConfig)
            // A reading the server could not give says "not checked", never 0 or "no".
            var lines = report.summaryLines
            let findings = formatFindings(report.findings, empty: "No security findings.")
            lines.append("")
            lines.append(findings)
            return .success(lines.joined(separator: "\n"))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func fetchAutoDiscoveryReport() async -> QuickActionResult {
        if isDemoMode {
            return .success("web nginx\ndatabase postgresql\ncontainer proxy/nginx")
        }
        guard connectionState == .connected else { return Self.toolNeedsConnection }
        do {
            let report = try await monitoringService.fetchAutoDiscoveryReport(host: hostConfig)
            let items = report.workloads.map {
                "\($0.kind.rawValue) \($0.name)\($0.detail.isEmpty ? "" : " - \($0.detail)")"
            }
            return .success(listWithNotes(items, report.notChecked, empty: "No workloads discovered."))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func runUptimeChecks(_ checks: [UptimeCheck]) async -> QuickActionResult {
        guard !checks.isEmpty else { return .success("No checks are set up for this server.") }
        if isDemoMode {
            return .success(UptimeCheckPolicy.report(UptimeCheckPolicy.demoResults(for: checks), for: checks))
        }
        guard connectionState == .connected else { return Self.toolNeedsConnection }
        do {
            let results = try await monitoringService.runUptimeChecks(host: hostConfig, checks: checks)
            return .success(UptimeCheckPolicy.report(results, for: checks))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func fetchIntegrationMetrics() async -> QuickActionResult {
        if isDemoMode {
            return .success("node_load1 = 0.42\ncpu.total = 12.5\nmem.percent = 44.0")
        }
        guard connectionState == .connected else { return Self.toolNeedsConnection }
        do {
            let report = try await monitoringService.fetchIntegrationMetrics(host: hostConfig)
            return .success(listWithNotes(
                report.metricLines(limit: 40), report.notChecked,
                empty: "No Prometheus, Glances, or Netdata metrics found on localhost."))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func anomalyReport() -> QuickActionResult {
        guard isDemoMode || connectionState == .connected else { return Self.toolNeedsConnection }
        let records = metricsStore.records(for: hostConfig.id, lastHours: 24)
        let cpuSamples = records.isEmpty ? cpuHistory.map(\.value) : records.compactMap(\.cpuUsage)
        let findings = AnomalyBaselinePolicy.findings(for: [
            AnomalyMetric(name: "cpu", samples: cpuSamples, current: overview.cpuUsagePercent),
            AnomalyMetric(
                name: "memory", samples: records.compactMap(\.memoryUsage),
                current: MetricReadingPolicy.percent(used: overview.memUsedBytes, total: overview.memTotalBytes)),
            AnomalyMetric(
                name: "disk", samples: records.compactMap(\.diskUsage), current: overview.rootVolume?.usagePercent)
        ])
        return .success(formatFindings(findings, empty: "No anomalies with current local history."))
    }

    /// `empty` only when every source was read: an unread one is named below the list, or in its place.
    private func listWithNotes(_ lines: [String], _ notes: [LinuxMonitorFinding], empty: String) -> String {
        guard !lines.isEmpty else { return formatFindings(notes, empty: empty) }
        guard !notes.isEmpty else { return lines.joined(separator: "\n") }
        return lines.joined(separator: "\n") + "\n\n" + formatFindings(notes, empty: "")
    }

    private func formatFindings(_ findings: [LinuxMonitorFinding], empty: String) -> String {
        guard !findings.isEmpty else { return empty }
        return findings
            .map { "[\($0.severity.rawValue)] \($0.title): \($0.message)" }
            .joined(separator: "\n")
    }
}
