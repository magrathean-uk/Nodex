import Foundation
import SwiftUI

// MARK: - Docker Management

extension AppViewModel {

    func startDockerPolling() {
        guard dockerPollTask == nil else { return }
        dockerPollTask = Task { [weak self] in
            // Refresh immediately on start
            if let self {
                await self.refreshDockerNow()
            }
            
            // Small initial stagger before regular polling to avoid hammering .ops
            try? await Task.sleep(for: .seconds(10))
            while !Task.isCancelled {
                guard let self, !Task.isCancelled else { return }
                await self.refreshDockerNow()
                let base = max(10.0, self.configuredPollInterval * 2)
                let interval = PollingLifecyclePolicy.jitteredInterval(base: base)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    func stopDockerPolling() {
        dockerPollTask?.cancel()
        dockerPollTask = nil
    }

    func refreshDockerNow() async {
        guard connectionState == .connected else { return }
        if isDemoMode {
            // Demo mode data is handled in pollDemoOnce or seeded here
            if dockerContainers.isEmpty {
                dockerContainers = [
                    DockerContainer(id: "d1", shortID: "d1", name: "nginx-proxy", image: "nginx:latest", imageID: "i1", status: .running, statusString: "Up 2 hours", ports: ["80:80"], composeProject: "proxy", composeService: "nginx", createdAt: "2023-01-01", command: "nginx -g 'daemon off;'"),
                    DockerContainer(id: "d2", shortID: "d2", name: "redis-cache", image: "redis:6-alpine", imageID: "i2", status: .running, statusString: "Up 5 hours", ports: ["6379:6379"], composeProject: "cache", composeService: "redis", createdAt: "2023-01-01", command: "docker-entrypoint.sh redis-server"),
                    DockerContainer(id: "d3", shortID: "d3", name: "postgres-db", image: "postgres:14", imageID: "i3", status: .exited, statusString: "Exited (0) 10 minutes ago", ports: ["5432:5432"], composeProject: "db", composeService: "postgres", createdAt: "2023-01-01", command: "postgres")
                ]
            }
            if dockerTabActive {
                dockerStats = [
                    "d1": DockerContainerStats(id: "d1", name: "nginx-proxy", cpuPercent: 0.5, memUsageBytes: 45 * 1024 * 1024, memLimitBytes: 512 * 1024 * 1024, memPercent: 8.7, netRxBytes: 1024 * 100, netTxBytes: 1024 * 50, blockReadBytes: 0, blockWriteBytes: 0, pids: 3),
                    "d2": DockerContainerStats(id: "d2", name: "redis-cache", cpuPercent: 0.1, memUsageBytes: 12 * 1024 * 1024, memLimitBytes: 256 * 1024 * 1024, memPercent: 4.6, netRxBytes: 1024 * 10, netTxBytes: 1024 * 20, blockReadBytes: 0, blockWriteBytes: 0, pids: 1)
                ]
            }
            return
        }
        let host = hostConfig
        guard host.capabilities?.hasDocker == true else { return }
        isRefreshingDocker = true
        defer { isRefreshingDocker = false }
        do {
            let containers = try await monitoringService.fetchDockerContainers(host: host)
            self.dockerContainers = containers
            self.dockerError = nil
            // Only fetch stats when tab is active (avoids extra load)
            if dockerTabActive {
                let stats = try await monitoringService.fetchDockerStats(host: host)
                var statsMap: [String: DockerContainerStats] = [:]
                for stat in stats {
                    statsMap[stat.id] = stat
                    // Also index by short ID
                    statsMap[String(stat.id.prefix(12))] = stat
                }
                self.dockerStats = statsMap
            }
        } catch {
            self.dockerError = error.localizedDescription
        }
    }

    func performDockerAction(_ action: String, containerID: String) async {
        guard connectionState == .connected else { return }
        let host = hostConfig
        do {
            _ = try await monitoringService.performDockerAction(host: host, action: action, containerID: containerID)
            // Optimistic refresh after a short delay to let the daemon settle
            try? await Task.sleep(for: .milliseconds(800))
            await refreshDockerNow()
        } catch {
            // Error is non-fatal; container list will reflect truth on next poll
        }
    }

    func fetchDockerLogs(containerID: String, lines: Int = 200) async -> String {
        guard connectionState == .connected else { return "" }
        let host = hostConfig
        do {
            return try await monitoringService.fetchDockerLogs(host: host, containerID: containerID, lines: lines)
        } catch {
            return "Failed to fetch logs: \(error.localizedDescription)"
        }
    }
}
