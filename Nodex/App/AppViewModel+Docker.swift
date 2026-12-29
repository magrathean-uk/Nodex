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
            interval: { PollingCadencePolicy.containersInterval(self.pollingPolicyInput) },
            canContinue: { self.featurePollMayContinue(.docker, on: serverID) },
            poll: { _ = await self.refreshDockerForPolling() }
        )
    }

    func stopDockerPolling() {
        monitorSession.withdrawFeature(.docker)
        featurePollCoordinator.stop(feature: .docker)
    }

    func refreshDockerForPolling() async -> FeaturePollCoordinator.PollResult {
        return await refreshDockerNow()
    }

    @discardableResult
    func refreshDockerNow() async -> FeaturePollCoordinator.PollResult {
        guard connectionState == .connected else { return .skipped }
        let host = hostConfig
        if isDemoMode {
            refreshDemoContainers()
            updateContainerShortcutCatalog(for: host.id, containers: dockerContainers)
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
        let askedAt = Date()
        let containers: [DockerContainer]
        do {
            let rootListing: ContainerRootListing
            (containers, rootListing) = try await readContainerList(on: host)
            // A refresh that started later has the newer list, so this one is dropped.
            guard mayApplyResult(for: host.id), dockerRefreshToken == refreshToken else { return .skipped }
            dockerContainers = containers
            dockerRootListing = rootListing
            dockerListedAt = askedAt
            dockerContainersLoaded = true
            updateContainerShortcutCatalog(for: host.id, containers: containers)
            dockerError = nil
        } catch {
            guard mayApplyResult(for: host.id), dockerRefreshToken == refreshToken else { return .skipped }
            let message = containerErrorText(error)
            dockerError = message
            // The socket refuses an account that the last check did not see refused, such as after an outage:
            // check again, so the next list goes through sudo.
            if ContainerRuntimeFailure(message: message) == .permissionDenied,
                host.capabilities?.isPodman != true, host.capabilities?.dockerNeedsSudo != true,
                !capabilitiesCheckInFlight, capabilityDetectionError == nil
            {
                await refreshCapabilities()
            }
            return .failure(message)
        }
        // Only fetch stats when tab is active (avoids extra load), and not once the scene went inactive
        // while the list loaded (#16).
        if dockerTabActive, !featurePollCoordinator.isPaused {
            await refreshContainerStats(of: containers, on: host, refresh: refreshToken)
        }
        return .success()
    }

    /// One list for the whole server where the runtime has one. Podman keeps every user's containers apart, so
    /// root's are read as well where Nodex has sudo access, and the result says when they are missing.
    private func readContainerList(on host: HostConfig) async throws
        -> (containers: [DockerContainer], rootListing: ContainerRootListing)
    {
        let access = await containerAccess(for: nil, on: host)
        let listed: [DockerContainer]
        do {
            listed = try await monitoringService.fetchDockerContainers(host: host, access: access)
        } catch {
            rememberRefusedSudoPassword(access, after: error)
            throw error
        }
        guard host.capabilities?.isPodman == true else { return (listed, .sharedDaemon) }
        guard access.privilege == .user, host.username.lowercased() != "root" else { return (listed, .rootOnly) }
        guard let rootAccess = await sudoAccess(on: host) else {
            // Root's containers on screen would vanish as if they were gone: they are unread since sudo refused.
            if dockerRefusedSudoPassword != nil, dockerContainers.contains(where: \.runsAsRoot) {
                throw SSHError.commandFailed("sudo refused the saved password, so root's containers were not read again.")
            }
            return (listed, .notRead)
        }
        do {
            var ownedByRoot = try await monitoringService.fetchDockerContainers(host: host, access: rootAccess)
            let known = Set(listed.map(\.id))
            ownedByRoot.removeAll { known.contains($0.id) }
            for index in ownedByRoot.indices {
                ownedByRoot[index].runsAsRoot = true
            }
            return (listed + ownedByRoot, .included)
        } catch {
            rememberRefusedSudoPassword(rootAccess, after: error)
            // Root's containers on screen would vanish as if they were gone: keep the list and report the failure.
            if dockerContainers.contains(where: \.runsAsRoot) { throw error }
            return (listed, .failed(containerErrorText(error)))
        }
    }

    /// Statistics fail on their own: the list was read a moment ago and stays a success. They belong to the refresh
    /// that read `containers`: once a later one started, this one neither reads on nor shows its values or error.
    private func refreshContainerStats(of containers: [DockerContainer], on host: HostConfig, refresh: UUID) async {
        func isCurrent() -> Bool { mayApplyResult(for: host.id) && dockerRefreshToken == refresh }
        do {
            var stats: [DockerContainerStats] = []
            for asRoot in [false, true] {
                // A runtime with nothing running has no statistics to print.
                guard containers.contains(where: { $0.isRunning && $0.runsAsRoot == asRoot }) else { continue }
                let access = await containerAccess(asRoot: asRoot, on: host)
                guard isCurrent() else { return }
                let rows = try await monitoringService.fetchDockerStats(host: host, access: access)
                guard isCurrent() else { return }
                stats.append(contentsOf: rows)
            }
            var statsMap: [String: DockerContainerStats] = [:]
            for stat in stats {
                statsMap[stat.id] = stat
                // Also index by short ID
                statsMap[String(stat.id.prefix(12))] = stat
            }
            dockerStats = statsMap
            dockerStatsUpdatedAt = .now
            dockerStatsError = nil
        } catch {
            guard isCurrent() else { return }
            dockerStatsError = containerErrorText(error)
        }
    }

    /// What a failed container command said, without the JSON lines it may have printed before it failed.
    private func containerErrorText(_ error: Error) -> String {
        let lines = error.localizedDescription.split(separator: "\n").filter {
            !$0.trimmingCharacters(in: .whitespaces).hasPrefix("{")
        }
        return ActionTranscriptFormatter.sanitize(lines.joined(separator: "\n"), maxLength: 300)
    }

    /// Why the list on screen may be out of date; nil while refreshes succeed.
    var dockerStaleReason: String? {
        if let dockerError { return dockerError }
        return connectionState == .connected ? nil : "Not connected to the server."
    }

    // MARK: - Sudo for containers

    /// How to send a command for this container, or for the list when `containerID` is nil.
    func containerAccess(for containerID: String?, on host: HostConfig) async -> ContainerAccess {
        await containerAccess(asRoot: dockerContainers.contains { $0.id == containerID && $0.runsAsRoot }, on: host)
    }

    private func containerAccess(asRoot: Bool, on host: HostConfig) async -> ContainerAccess {
        guard asRoot || host.capabilities?.dockerNeedsSudo == true else { return .loginUser }
        // Without a password sudo may still work from a ticket of this session; if not, it says what is missing.
        return await sudoAccess(on: host) ?? .sudo(password: nil)
    }

    /// Nil when the user has given Nodex no sudo access on this server.
    private func sudoAccess(on host: HostConfig) async -> ContainerAccess? {
        if host.passwordlessSudo { return .sudo(password: nil) }
        var password = await sshClient.getCachedSudoPassword(for: host)
        if password == nil, let keychainID = host.sudoKeychainID {
            password = AppCredentialStore.live.readString(id: keychainID)
        }
        guard let password, !password.isEmpty, password.hashValue != dockerRefusedSudoPassword,
            !(await sshClient.sudoRejected(password, for: host))
        else { return dockerSudoNeedsNoPassword ? .sudo(password: nil) : nil }
        return .sudo(password: password)
    }

    private func rememberRefusedSudoPassword(_ access: ContainerAccess, after error: Error) {
        guard let password = access.sudoPassword,
            ContainerRuntimeFailure(message: error.localizedDescription) == .sudoRefused
        else { return }
        dockerRefusedSudoPassword = password.hashValue
    }

    /// Checks a sudo password on the server it was typed for. The client keeps it for this connection when sudo
    /// accepted it, and only then: with a live ticket sudo asks for none, and the text typed here was never checked.
    /// Returns what went wrong, or nil.
    func useSudoPasswordForContainers(_ password: String, expectedServerID: UUID) async -> String? {
        let host = hostConfig
        guard host.id == expectedServerID else { return PowerExecutionGuard.refusal }
        guard connectionState == .connected else { return "Not connected to the server." }
        do {
            try await sshClient.primeSudoTicket(on: host, password: password, passwordIsTyped: true, channel: .ops)
        } catch {
            return containerErrorText(error)
        }
        let isKept = await sshClient.getCachedSudoPassword(for: host) != nil
        guard hostConfig.id == expectedServerID else { return nil }
        dockerRefusedSudoPassword = nil
        dockerSudoNeedsNoPassword = !isKept
        await refreshDockerNow()
        return nil
    }

    // MARK: - Demo containers

    private func refreshDemoContainers() {
        if !dockerContainersLoaded {
            dockerContainers = [
                DockerContainer(id: "d1", shortID: "d1", name: "nginx-proxy", image: "nginx:latest", imageID: "i1", status: .running, statusString: "Up 2 hours", ports: ["80:80"], composeProject: "proxy", composeService: "nginx", podName: nil, createdAt: "2023-01-01", command: "nginx -g 'daemon off;'"),
                DockerContainer(id: "d2", shortID: "d2", name: "redis-cache", image: "redis:6-alpine", imageID: "i2", status: .running, statusString: "Up 5 hours", ports: ["6379:6379"], composeProject: "cache", composeService: "redis", podName: nil, createdAt: "2023-01-01", command: "docker-entrypoint.sh redis-server"),
                DockerContainer(id: "d3", shortID: "d3", name: "postgres-db", image: "postgres:14", imageID: "i3", status: .exited, statusString: "Exited (0) 10 minutes ago", ports: ["5432:5432"], composeProject: "db", composeService: "postgres", podName: nil, createdAt: "2023-01-01", command: "postgres")
            ]
        }
        dockerContainersLoaded = true
        dockerListedAt = .now
        guard dockerTabActive else { return }
        dockerStatsUpdatedAt = .now
        let running = Set(dockerContainers.filter(\.isRunning).map(\.id))
        let samples = [
            demoStats("d1", "nginx-proxy", cpu: 0.5, memoryMiB: 45, limitMiB: 512, receivedKiB: 100, sentKiB: 50, pids: 3),
            demoStats("d2", "redis-cache", cpu: 0.1, memoryMiB: 12, limitMiB: 256, receivedKiB: 10, sentKiB: 20, pids: 1),
            demoStats("d3", "postgres-db", cpu: 0.8, memoryMiB: 96, limitMiB: 512, receivedKiB: 30, sentKiB: 60, pids: 7),
        ]
        dockerStats = [:]
        for sample in samples where running.contains(sample.id) {
            dockerStats[sample.id] = sample
        }
    }

    private func demoStats(
        _ id: String, _ name: String, cpu: Double, memoryMiB: Int64, limitMiB: Int64, receivedKiB: Int64,
        sentKiB: Int64, pids: Int
    ) -> DockerContainerStats {
        let mebibyte: Int64 = 1_048_576
        let kibibyte: Int64 = 1_024
        return DockerContainerStats(
            id: id, name: name, cpuPercent: cpu, memUsageBytes: memoryMiB * mebibyte,
            memLimitBytes: limitMiB * mebibyte, memPercent: Double(memoryMiB) / Double(limitMiB) * 100,
            netRxBytes: receivedKiB * kibibyte, netTxBytes: sentKiB * kibibyte, blockReadBytes: 0,
            blockWriteBytes: 0, pids: pids)
    }

    /// The demo has no server to read again, so an action changes the simulated row itself.
    private func applySimulatedContainerAction(_ action: DockerCommandAction, containerID: String) {
        guard let index = dockerContainers.firstIndex(where: { $0.id == containerID }) else { return }
        guard let running = ContainerActionVerification.expectedRunning(after: action) else {
            dockerContainers.remove(at: index)
            return
        }
        let old = dockerContainers[index]
        dockerContainers[index] = DockerContainer(
            id: old.id, shortID: old.shortID, name: old.name, image: old.image, imageID: old.imageID,
            status: running ? .running : .exited, statusString: running ? "Up 1 second" : "Exited (0) 1 second ago",
            ports: old.ports, composeProject: old.composeProject, composeService: old.composeService,
            podName: old.podName, createdAt: old.createdAt, command: old.command
        )
    }

    // MARK: - Actions

    private func containerName(_ containerID: String) -> String {
        dockerContainers.first { $0.id == containerID }?.ownedName ?? "container \(containerID.prefix(12))"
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
        let host = hostConfig
        let command = "docker \(action.rawValue) \(containerID)"
        if isDemoMode {
            let startedAt = Date()
            try? await Task.sleep(nanoseconds: 500_000_000)
            triggerHaptic(.success)
            applySimulatedContainerAction(action, containerID: containerID)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "docker.\(action.rawValue)",
                    target: containerID,
                    command: command,
                    privilege: "user",
                    summary: "Simulated \(action.rawValue)",
                    evidence: "demo mode",
                    outcome: .success,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            if mayApplyResult(for: expectedServerID) { await refreshDockerNow() }
            return .success("Simulated \(action.rawValue)")
        }
        let running = RunningAction(
            serverID: host.id, action: action.rawValue, target: containerID,
            title: "\(action.displayName) \(containerName(containerID))")
        if let other = runningActions.begin(running) {
            triggerHaptic(.warning)
            return .failure(other.refusal)
        }
        let access = await containerAccess(for: containerID, on: host)
        // The server may have changed while the sudo password was looked up.
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            runningActions.end(running)
            triggerHaptic(.warning)
            return .failure(PowerExecutionGuard.refusal)
        }
        let privilege = access.privilege == .sudo ? "sudo" : "user"
        let startedAt = Date()
        do {
            let result = try await monitoringService.performDockerAction(
                host: host, action: action, containerID: containerID, access: access)
            // Now, and not after the list below was read again.
            runningActions.end(running)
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
            // Optimistic refresh after a short delay to let the daemon settle. Another server may be selected by then,
            // and its containers did not change.
            try? await Task.sleep(for: .milliseconds(800))
            if mayApplyResult(for: expectedServerID) { await refreshDockerNow() }
            return .success(trimmed.isEmpty ? "Done" : trimmed)
        } catch {
            runningActions.end(running)
            let result = QuickActionResult(after: error)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "docker.\(action.rawValue)",
                    target: containerID,
                    command: command,
                    privilege: privilege,
                    summary: ActionTranscriptFormatter.sanitize(error.localizedDescription, maxLength: 180),
                    evidence: ActionTranscriptFormatter.sanitize(error.localizedDescription),
                    outcome: result.transcriptOutcome,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            triggerHaptic(result.transcriptOutcome == .unknown ? .warning : .error)
            if case .sudoRefused = result { return result }
            // The command was sent and may have changed the container. The message does not wait for the list.
            Task { if mayApplyResult(for: expectedServerID) { await refreshDockerNow() } }
            return result
        }
    }

    /// When the newest successful action on this container ended: a list asked for earlier cannot show its result.
    func containerActionEnd(containerID: String, serverID: UUID) -> Date? {
        recentActionTranscripts(for: containerID, serverID: serverID)
            .first { $0.outcome == .success }
            .map { $0.timestamp.addingTimeInterval($0.duration) }
    }

    /// One acquisition of a frozen interval: the events list and the merged timeline come from the same read.
    func fetchDockerTimeline(containerID: String, window: ActivityWindow) async -> DockerActivityResult {
        guard connectionState == .connected else { return DockerActivityResult(events: [], outcome: .interrupted) }
        let host = hostConfig
        if isDemoMode {
            // The demo has no server to ask; the actions taken in it are its only activity.
            return DockerActivityResult(
                events: [],
                outcome: .loaded(
                    ContainerIncidentTimelinePolicy.merge(
                        events: [], logText: "",
                        actionTranscripts: recentActionTranscripts(
                            for: containerID, serverID: host.id, window: window, limit: 12),
                        window: window)))
        }
        let access = await containerAccess(for: containerID, on: host)
        // A server switch makes the result foreign to the screen that asked, so nothing more is read for it either.
        guard mayApplyResult(for: host.id) else { return DockerActivityResult(events: [], outcome: .interrupted) }
        let minutes = Int((window.end.timeIntervalSince(window.start) / 60).rounded())

        let events: [DockerContainerEvent]
        let logText: String
        do {
            events = try await monitoringService.fetchDockerEvents(
                host: host,
                containerID: containerID,
                sinceMinutes: minutes,
                windowEnd: window.end,
                access: access
            )
            guard mayApplyResult(for: host.id) else { return DockerActivityResult(events: [], outcome: .interrupted) }
            logText = try await monitoringService.fetchDockerLogExplorer(
                host: host,
                containerID: containerID,
                lines: 120,
                sinceMinutes: minutes,
                search: nil,
                windowEnd: window.end,
                access: access
            )
        } catch {
            return DockerActivityResult(events: [], outcome: .interrupted)
        }
        guard mayApplyResult(for: host.id) else { return DockerActivityResult(events: [], outcome: .interrupted) }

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
