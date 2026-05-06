import Foundation
import NodexCore
import SwiftUI

// MARK: - Docker Management

extension AppViewModel {

    func startDockerPolling() {
        featurePollCoordinator.start(
            feature: .docker,
            runImmediately: true,
            configuredPollInterval: { self.configuredPollInterval },
            serverPollInterval: { self.hostConfig.pollIntervalSeconds },
            canContinue: { !self.isManuallyDisconnected },
            poll: { await self.refreshDockerForPolling() }
        )
        monitorSession.setActiveFeatures(featurePollCoordinator.activeFeatures)
    }

    func stopDockerPolling() {
        featurePollCoordinator.stop(feature: .docker)
        monitorSession.setActiveFeatures(featurePollCoordinator.activeFeatures)
    }

    func refreshDockerForPolling() async -> FeaturePollCoordinator.PollResult {
        return await refreshDockerNow()
    }

    @discardableResult
    func refreshDockerNow() async -> FeaturePollCoordinator.PollResult {
        guard connectionState == .connected else { return .skipped }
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
            featurePollCoordinator.recordSuccess(.docker)
            return .success()
        }
        let host = hostConfig
        guard host.capabilities?.hasDocker == true else { return .skipped }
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
            featurePollCoordinator.recordSuccess(.docker)
            return .success()
        } catch {
            self.dockerError = error.localizedDescription
            featurePollCoordinator.recordError(.docker, message: error.localizedDescription)
            return .failure(error.localizedDescription)
        }
    }

    func performDockerAction(_ action: DockerCommandAction, containerID: String) async {
        guard connectionState == .connected else { return }
        do {
            try requireAuthorizedRemoteAction(.dockerMutate)
        } catch {
            triggerHaptic(.warning)
            return
        }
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
