import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    func fetchProcessInspector(sort: NodexCore.ProcessSort, limit: Int) async -> String {
        if isDemoMode {
            return """
            PID PPID USER %CPU %MEM STAT ELAPSED COMMAND
            234 1 root 12.5 4.2 S 02:10 python3 backend.py
            456 1 www-data 5.2 8.1 S 01:44 nginx worker
            """
        }
        guard connectionState == .connected else { return "Connect first." }
        do {
            return try await monitoringService.fetchProcessInspector(host: hostConfig, sort: sort, limit: limit)
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    func fetchStorageHealth() async -> String {
        if isDemoMode {
            return "No storage findings."
        }
        guard connectionState == .connected else { return "Connect first." }
        do {
            let report = try await monitoringService.fetchStorageHealth(host: hostConfig)
            return formatFindings(report.findings, empty: "No storage findings.")
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    func fetchSecurityUpdateReport() async -> String {
        if isDemoMode {
            return "Updates: 2\nOpen ports: 22, 80, 443\nFailed SSH logins: 0\nReboot required: no"
        }
        guard connectionState == .connected else { return "Connect first." }
        do {
            let report = try await monitoringService.fetchSecurityUpdateReport(host: hostConfig)
            // A reading the server could not give says "not checked", never 0 or "no".
            var lines = report.summaryLines
            let findings = formatFindings(report.findings, empty: "No security findings.")
            lines.append("")
            lines.append(findings)
            return lines.joined(separator: "\n")
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    func fetchAutoDiscoveryReport() async -> String {
        if isDemoMode {
            return "web nginx\ndatabase postgresql\ncontainer proxy/nginx"
        }
        guard connectionState == .connected else { return "Connect first." }
        do {
            let items = try await monitoringService.fetchAutoDiscoveryReport(host: hostConfig)
            guard !items.isEmpty else { return "No workloads discovered." }
            return items.map { "\($0.kind.rawValue) \($0.name)\($0.detail.isEmpty ? "" : " - \($0.detail)")" }
                .joined(separator: "\n")
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    func runUptimeChecks(_ checks: [UptimeCheck]) async -> String {
        if isDemoMode {
            return "http web up 200\ntcp ssh up ok\ndns dns up ok\nping edge down fail"
        }
        guard connectionState == .connected else { return "Connect first." }
        do {
            let results = try await monitoringService.runUptimeChecks(host: hostConfig, checks: checks)
            guard !results.isEmpty else { return "No uptime checks configured." }
            return results.map { "\($0.kind) \($0.name) \($0.isUp ? "up" : "down") \($0.detail)" }
                .joined(separator: "\n")
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    func fetchIntegrationMetrics() async -> String {
        if isDemoMode {
            return "node_load1 = 0.42\ncpu.total = 12.5\nmem.percent = 44.0"
        }
        guard connectionState == .connected else { return "Connect first." }
        do {
            let values = try await monitoringService.fetchIntegrationMetrics(host: hostConfig)
            guard !values.isEmpty else { return "No Prometheus, Glances, or Netdata metrics found on localhost." }
            return values.keys.sorted().prefix(40).map { key in
                "\(key) = \(String(format: "%.3f", values[key] ?? 0))"
            }.joined(separator: "\n")
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    func anomalyReport() -> String {
        let records = metricsStore.records(for: hostConfig.id, lastHours: 24)
        let cpuSamples = records.isEmpty ? cpuHistory.map(\.value) : records.compactMap(\.cpuUsage)
        let memorySamples = records.compactMap(\.memoryUsage)
        let diskSamples = records.compactMap(\.diskUsage)
        var findings: [LinuxMonitorFinding] = []
        if let finding = AnomalyBaselinePolicy.evaluate(metric: "cpu", samples: cpuSamples, current: overview.cpuUsagePercent) {
            findings.append(finding)
        }
        if let memory = currentMemoryUsagePercent(),
           let finding = AnomalyBaselinePolicy.evaluate(metric: "memory", samples: memorySamples, current: memory) {
            findings.append(finding)
        }
        if let disk = currentDiskUsagePercent(),
           let finding = AnomalyBaselinePolicy.evaluate(metric: "disk", samples: diskSamples, current: disk) {
            findings.append(finding)
        }
        return formatFindings(findings, empty: "No anomalies with current local history.")
    }

    private func currentMemoryUsagePercent() -> Double? {
        guard overview.memTotalBytes > 0 else { return nil }
        return (Double(overview.memUsedBytes) / Double(overview.memTotalBytes)) * 100
    }

    private func currentDiskUsagePercent() -> Double? {
        guard overview.rootTotalBytes > 0 else { return nil }
        return (Double(overview.rootUsedBytes) / Double(overview.rootTotalBytes)) * 100
    }

    private func formatFindings(_ findings: [LinuxMonitorFinding], empty: String) -> String {
        guard !findings.isEmpty else { return empty }
        return findings
            .map { "[\($0.severity.rawValue)] \($0.title): \($0.message)" }
            .joined(separator: "\n")
    }
}
