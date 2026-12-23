import Foundation
import NodexCore
import SwiftUI

// MARK: - Docker Management

extension AppViewModel {

    func startDockerPolling() {
        monitorSession.requestFeature(.docker)
        let serverID = hostConfig.id
        featurePollCoordinator.start(
            feature: .docker,
            runImmediately: true,
            configuredPollInterval: { self.configuredPollInterval },
            serverPollInterval: { self.hostConfig.pollIntervalSeconds },
            canContinue: { self.featurePollMayContinue(.docker, on: serverID) },
            poll: { await self.refreshDockerForPolling() }
        )
        monitorSession.setActiveFeatures(featurePollCoordinator.activeFeatures)
    }

    func stopDockerPolling() {
        monitorSession.withdrawFeature(.docker)
        featurePollCoordinator.stop(feature: .docker)
        monitorSession.setActiveFeatures(featurePollCoordinator.activeFeatures)
    }

    func refreshDockerForPolling() async -> FeaturePollCoordinator.PollResult {
        return await refreshDockerNow()
    }

    @discardableResult
    func refreshDockerNow() async -> FeaturePollCoordinator.PollResult {
        guard connectionState == .connected else { return .skipped }
        let host = hostConfig
        if isDemoMode {
            // Demo mode data is handled in pollDemoOnce or seeded here
            if dockerContainers.isEmpty {
                dockerContainers = [
                    DockerContainer(id: "d1", shortID: "d1", name: "nginx-proxy", image: "nginx:latest", imageID: "i1", status: .running, statusString: "Up 2 hours", ports: ["80:80"], composeProject: "proxy", composeService: "nginx", podName: nil, createdAt: "2023-01-01", command: "nginx -g 'daemon off;'"),
                    DockerContainer(id: "d2", shortID: "d2", name: "redis-cache", image: "redis:6-alpine", imageID: "i2", status: .running, statusString: "Up 5 hours", ports: ["6379:6379"], composeProject: "cache", composeService: "redis", podName: nil, createdAt: "2023-01-01", command: "docker-entrypoint.sh redis-server"),
                    DockerContainer(id: "d3", shortID: "d3", name: "postgres-db", image: "postgres:14", imageID: "i3", status: .exited, statusString: "Exited (0) 10 minutes ago", ports: ["5432:5432"], composeProject: "db", composeService: "postgres", podName: nil, createdAt: "2023-01-01", command: "postgres")
                ]
            }
            dockerContainersLoaded = true
            if dockerTabActive {
                dockerStatsUpdatedAt = .now
                dockerStats = [
                    "d1": DockerContainerStats(id: "d1", name: "nginx-proxy", cpuPercent: 0.5, memUsageBytes: 45 * 1024 * 1024, memLimitBytes: 512 * 1024 * 1024, memPercent: 8.7, netRxBytes: 1024 * 100, netTxBytes: 1024 * 50, blockReadBytes: 0, blockWriteBytes: 0, pids: 3),
                    "d2": DockerContainerStats(id: "d2", name: "redis-cache", cpuPercent: 0.1, memUsageBytes: 12 * 1024 * 1024, memLimitBytes: 256 * 1024 * 1024, memPercent: 4.6, netRxBytes: 1024 * 10, netTxBytes: 1024 * 20, blockReadBytes: 0, blockWriteBytes: 0, pids: 1)
                ]
            }
            updateContainerShortcutCatalog(for: host.id, containers: dockerContainers)
            featurePollCoordinator.recordSuccess(.docker)
            return .success()
        }
        guard host.capabilities?.hasDocker == true else {
            updateContainerShortcutCatalog(for: host.id, containers: [])
            return .skipped
        }
        let refreshToken = UUID()
        dockerRefreshToken = refreshToken
        isRefreshingDocker = true
        defer {
            if dockerRefreshToken == refreshToken {
                isRefreshingDocker = false
            }
        }
        do {
            let containers = try await monitoringService.fetchDockerContainers(host: host)
            guard mayApplyResult(for: host.id) else { return .skipped }
            self.dockerContainers = containers
            self.dockerContainersLoaded = true
            updateContainerShortcutCatalog(for: host.id, containers: containers)
            self.dockerError = nil
            // Only fetch stats when tab is active (avoids extra load), and not once the scene went inactive
            // while the list loaded (#16).
            if dockerTabActive, !featurePollCoordinator.isPaused {
                let stats = try await monitoringService.fetchDockerStats(host: host)
                guard mayApplyResult(for: host.id) else { return .skipped }
                var statsMap: [String: DockerContainerStats] = [:]
                for stat in stats {
                    statsMap[stat.id] = stat
                    // Also index by short ID
                    statsMap[String(stat.id.prefix(12))] = stat
                }
                self.dockerStats = statsMap
                self.dockerStatsUpdatedAt = .now
            }
            featurePollCoordinator.recordSuccess(.docker)
            return .success()
        } catch {
            guard mayApplyResult(for: host.id) else { return .skipped }
            self.dockerError = error.localizedDescription
            featurePollCoordinator.recordError(.docker, message: error.localizedDescription)
            return .failure(error.localizedDescription)
        }
    }

    /// Runs a container action and says how it ended, so the screen can show a refusal or a failure instead of
    /// treating every return as done (issue #26 item 25).
    /// Runs only on the server the confirmation named: nothing is sent unless `expectedServerID` is still the
    /// active server (issue #37).
    func performDockerAction(_ action: DockerCommandAction, containerID: String, expectedServerID: UUID) async
        -> QuickActionResult
    {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            triggerHaptic(.warning)
            return .failure(PowerExecutionGuard.refusal)
        }
        guard connectionState == .connected else { return .failure("Not connected to the server.") }
        let privilege = hostConfig.capabilities?.dockerNeedsSudo == true ? "sudo" : "user"
        let command = "docker \(action.rawValue) \(containerID)"
        if isDemoMode {
            try? await Task.sleep(nanoseconds: 500_000_000)
            triggerHaptic(.success)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "docker.\(action.rawValue)",
                    target: containerID,
                    command: command,
                    privilege: privilege,
                    summary: "Simulated \(action.rawValue)",
                    evidence: "demo mode",
                    outcome: .success,
                    timestamp: Date(),
                    duration: 0.5
                )
            )
            await refreshDockerNow()
            return .success("Simulated \(action.rawValue)")
        }
        let host = hostConfig
        let startedAt = Date()
        do {
            let result = try await monitoringService.performDockerAction(host: host, action: action, containerID: containerID)
            let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "docker.\(action.rawValue)",
                    target: containerID,
                    command: command,
                    privilege: privilege,
                    summary: trimmed.isEmpty ? "Done" : ActionTranscriptFormatter.sanitize(trimmed, maxLength: 180),
                    evidence: ActionTranscriptFormatter.sanitize(trimmed.isEmpty ? "remote command accepted" : trimmed),
                    outcome: .success,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            triggerHaptic(.success)
            // Optimistic refresh after a short delay to let the daemon settle
            try? await Task.sleep(for: .milliseconds(800))
            await refreshDockerNow()
            return .success(trimmed.isEmpty ? "Done" : trimmed)
        } catch {
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "docker.\(action.rawValue)",
                    target: containerID,
                    command: command,
                    privilege: privilege,
                    summary: ActionTranscriptFormatter.sanitize(error.localizedDescription, maxLength: 180),
                    evidence: ActionTranscriptFormatter.sanitize(error.localizedDescription),
                    outcome: .failure,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            triggerHaptic(.error)
            return .failure(error.localizedDescription)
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

    /// One acquisition of a frozen interval: the events list and the merged timeline come from the same read.
    func fetchDockerTimeline(containerID: String, window: ActivityWindow) async -> DockerActivityResult {
        guard connectionState == .connected else { return DockerActivityResult(events: [], outcome: .interrupted) }
        let host = hostConfig
        let minutes = Int((window.end.timeIntervalSince(window.start) / 60).rounded())

        let events: [DockerContainerEvent]
        let logText: String
        do {
            events = try await monitoringService.fetchDockerEvents(
                host: host,
                containerID: containerID,
                sinceMinutes: minutes,
                windowEnd: window.end
            )
            logText = try await monitoringService.fetchDockerLogExplorer(
                host: host,
                containerID: containerID,
                lines: 120,
                sinceMinutes: minutes,
                search: nil,
                windowEnd: window.end
            )
        } catch {
            return DockerActivityResult(events: [], outcome: .interrupted)
        }
        // A server switch during the read makes the result foreign to the screen that asked.
        guard host.id == hostConfig.id else { return DockerActivityResult(events: [], outcome: .interrupted) }

        let inWindow = events.filter { window.contains($0.timestamp) }
        let actionEntries = recentActionTranscripts(for: containerID, serverID: host.id, window: window, limit: 12)
        let timeline = ContainerIncidentTimelinePolicy.merge(
            events: inWindow.map {
                ContainerIncidentEvent(
                    timestamp: $0.timestamp,
                    action: $0.action,
                    actorName: $0.actorName,
                    detail: $0.detail
                )
            },
            logText: logText,
            actionTranscripts: actionEntries,
            window: window,
            maxEntries: 24
        )
        return DockerActivityResult(events: inWindow, outcome: .loaded(timeline))
    }
}

struct DockerActivityResult: Sendable {
    var events: [DockerContainerEvent]
    var outcome: ActivityReadOutcome
}
