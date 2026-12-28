//
//  AppViewModel+Helpers.swift
//  Nodex
//

import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    private static let backgroundGraceSeconds: TimeInterval = 45

    /// The app is in front again, under the App Lock cover or not: the session it left open is kept.
    func cancelBackgroundDisconnect() {
        backgroundDisconnectTask?.cancel()
        backgroundDisconnectTask = nil
        BackgroundSessionKeeper.shared.end()
    }

    /// The screens are in front and not covered. Also for a window that opens when the app is active already, as
    /// after onboarding: no change of phase tells it.
    func screensAreInFront() {
        isSceneActive = true
        featurePollCoordinator.isPaused = false
        cancelBackgroundDisconnect()
    }

    func sceneDidBecomeActive() {
        screensAreInFront()
        reconcileBackgroundAlertsWhenConnected()

        let resumesPolling = isPollingPaused
        resumesPollingOnReturn = false
        guard !isManuallyDisconnected, !servers.isEmpty else { return }

        // Back before the session ended: polling that went on after a failed reading goes on, also without
        // Auto-connect. Anything that connected, ended or held the server meanwhile decides instead. Every window
        // reports its return, and the error can still stand when the second one does.
        if connectionState == .connected || (resumesPolling && !sshClient.isHeld(hostConfig.id))
            || (isPollingAfterAFailure && resumedPollLoop == pollTaskToken) {
            if pollTask == nil {
                startPolling()
                if resumesPolling { resumedPollLoop = pollTaskToken }
            } else {
                resumeRequestedFeaturePolls()
            }
            if heartbeatTask == nil {
                startHeartbeat()
            }
            return
        }

        // After a rejected or changed host key only the user's tap connects again (#8); connect() checks
        // the hold again when the queued task runs (D35).
        guard autoConnect, canConnectSelectedServer,
            !sshClient.isHeld(hostConfig.id)
        else { return }
        // The state stays "connecting", with the last readings on screen, until the server has answered.
        Task { await self.connectAutomatically(preservePrefetch: hasConnectedOnce) }
    }

    /// An iOS interruption (Control Center, a call banner, the app switcher): feature polls keep their
    /// cadence and skip the fetches that fall due, and none starts, until the scene is active again (#16).
    /// This and sceneDidEnterBackground() are for the whole app: NodexApp calls them once no window is active.
    func sceneDidBecomeInactive() {
        resumedPollLoop = nil
        featurePollCoordinator.isPaused = true
    }

    func sceneDidEnterBackground() {
        isSceneActive = false
        cancelFleetCheck()
        scheduleBackgroundHealthCheck()
        resumedPollLoop = nil
        // App Lock may have covered the last return: the polling is then still paused, and the session still open.
        guard !isManuallyDisconnected, hasSessionWork || isPollingPaused else { return }

        // An attempt goes on for the time an open session gets, because the user may be approving the sign-in in
        // another app. What it opens ends with the grace time like any other session.
        let wasPollingAfterAFailure = isPollingAfterAFailure || isPollingPaused
        if connectionState == .connected || wasPollingAfterAFailure { cancelAllTasks() }
        resumesPollingOnReturn = wasPollingAfterAFailure

        backgroundDisconnectTask?.cancel()
        BackgroundSessionKeeper.shared.begin { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                if !self.isSceneActive {
                    self.disconnect(markManual: false, preservePrefetch: true)
                }
            }
        }

        backgroundDisconnectTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: UInt64(Self.backgroundGraceSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if !self.isSceneActive {
                self.disconnect(markManual: false, preservePrefetch: true)
            }
            BackgroundSessionKeeper.shared.end()
        }
    }

    func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        guard !isDemoMode else { return }

        let target = hostConfig
        heartbeatTask = Task {
            while !Task.isCancelled && !isManuallyDisconnected && selectedServerID == target.id {
                // Sends nothing: the latency is what the last core poll measured on its own shell. A command of
                // its own would wait behind container and log reads and take their time for the network's.
                try? await Task.sleep(nanoseconds: 10 * 1_000_000_000)
                guard !Task.isCancelled, selectedServerID == target.id else { return }
                if connectionState == .connected {
                    let latency = await sshClient.roundTrip(for: target)
                    guard !Task.isCancelled, selectedServerID == target.id else { return }
                    // Nil when this shell measured nothing: the earlier figure must not pass for a current one.
                    lastPingLatency = latency
                }
            }
        }
    }

    /// Notes the latest readings of a core poll and stores a history row when enough changed. Only what this
    /// poll measured is written: `cpuUsage` is nil until a counter delta exists, the root disk is recorded only
    /// when the poll carried mounts, and the temperature only when `freshTemperature` was read now. Everything
    /// else stays a gap, never a zero.
    func persistMetricSnapshot(
        fullSnapshot: SystemSnapshot,
        cpuUsage: Double?,
        freshTemperature: Double? = nil,
        now: Date = Date(),
        serverID: UUID
    ) {
        guard selectedServerID == serverID else { return }

        let rootVolume = fullSnapshot.mounts.first(where: { $0.mountPoint == "/" })
        let readings = MetricReadingPolicy.polledReadings(
            now: now,
            cpu: cpuUsage,
            memoryUsed: fullSnapshot.memory.usedBytes,
            memoryTotal: fullSnapshot.memory.totalBytes,
            freshDisk: rootVolume?.usagePercent,
            freshTemperature: freshTemperature
        )
        // Every poll counts as a sign of life, also one that adds no row to the history below.
        metricsStore.recordLatestReading(
            serverId: serverID, cpu: readings.cpu, memory: readings.memory, disk: readings.disk,
            diskObservedAt: readings.diskObservedAt, timestamp: now)
        guard !isDemoMode else { return }
        let hasNetwork = !fullSnapshot.interfaces.isEmpty
        let totalRx = fullSnapshot.interfaces.reduce(Int64(0)) { SaturatingArithmetic.add($0, $1.rxTotalBytes) }
        let totalTx = fullSnapshot.interfaces.reduce(Int64(0)) { SaturatingArithmetic.add($0, $1.txTotalBytes) }

        // The change test compares like with like: a field this poll did not measure keeps its earlier
        // value instead of counting as a drop to zero.
        let previous = lastMetricPersistenceSnapshot
        let currentSnapshot = MetricPersistenceSnapshot(
            cpuUsage: readings.cpu ?? previous?.cpuUsage ?? 0,
            memoryUsage: readings.memory ?? previous?.memoryUsage ?? 0,
            diskUsage: readings.disk ?? previous?.diskUsage ?? 0,
            networkRxBytes: totalRx,
            networkTxBytes: totalTx
        )
        guard MetricPersistencePolicy.shouldPersist(
            now: now,
            lastPersistedAt: lastMetricPersistedAt,
            current: currentSnapshot,
            previous: previous
        ) else { return }

        metricsStore.addRecord(
            serverId: serverID,
            cpu: readings.cpu,
            memory: readings.memory,
            disk: readings.disk,
            temperature: readings.temperature,
            networkRx: hasNetwork ? totalRx : nil,
            networkTx: hasNetwork ? totalTx : nil,
            diskObservedAt: readings.diskObservedAt,
            temperatureObservedAt: readings.temperatureObservedAt,
            timestamp: now
        )
        lastMetricPersistedAt = now
        lastMetricPersistenceSnapshot = currentSnapshot
    }

    /// Records slow readings (root capacity, thermal) at the moment the static poll observed them. The row
    /// carries nothing else, so CPU, memory and network stay gaps at that instant.
    func persistSlowReadings(
        disk: Double?, temperature: Double?, now: Date = Date(), serverID: UUID
    ) {
        guard !isDemoMode, selectedServerID == serverID else { return }
        guard disk != nil || temperature != nil else { return }
        metricsStore.addRecord(
            serverId: serverID, cpu: nil, memory: nil, disk: disk,
            temperature: temperature, networkRx: nil, networkTx: nil,
            diskObservedAt: disk == nil ? nil : now,
            temperatureObservedAt: temperature == nil ? nil : now,
            timestamp: now
        )
    }

    func serviceState(for name: String) -> ServiceState {
        if let match = services.first(where: { $0.name == name }) {
            return match.state
        }
        return .other("inactive")
    }

    func resetLiveData() {
        overview = AppViewModel.makeEmptyOverview()
        network = []
        services = []
        hasServiceListing = false
        alerts = []
        alertsCheck = AlertsCheckStatus()
        lastNetworkFrameAt = nil
        // A failed capability check belongs to that connection; a new one checks again.
        capabilityDetectionError = nil
        lastUpdated = nil
        // Latency belongs to the server it was measured on.
        lastPingLatency = nil
        lastServicesUpdated = nil
        lastServicesListed = nil
        // A failed listing belongs to its server: the next one may never fetch (no credentials, or held).
        servicesError = nil
        // The next connection may be to another server, whose distribution was not read yet.
        distroDetectionAttempted = false
        clearPublicIP()
        lastMetricPersistedAt = nil
        lastMetricPersistenceSnapshot = nil
        cpuHistory = []
        dockerContainers = []
        dockerStats = [:]
        dockerError = nil
        dockerContainersLoaded = false
        dockerListedAt = nil
        dockerRootListing = .sharedDaemon
        dockerStatsUpdatedAt = nil
        dockerStatsError = nil
        dockerRefusedSudoPassword = nil
        dockerSudoNeedsNoPassword = false
    }

    /// Records one lookup. A failed lookup keeps the cached address and its age; it only dates the attempt.
    func recordPublicIPResult(_ ip: String?, at date: Date) {
        publicIPRecord.record(result: ip, at: date)
        publicIP = publicIPRecord.address
        pollingService.lastPublicIPUpdated = date
    }

    func clearPublicIP() {
        publicIPRecord = PublicIPRecord()
        publicIP = nil
        pollingService.lastPublicIPUpdated = nil
    }

    static func makeEmptyOverview() -> OverviewMetrics {
        OverviewMetrics(
            timestamp: .distantPast,
            cpuUsagePercent: nil,
            cpuCores: [],
            cpuTemperature: nil,
            load1: nil,
            load5: nil,
            load15: nil,
            memUsedBytes: 0,
            memTotalBytes: 0,
            memFreeBytes: 0,
            memAvailableBytes: 0,
            memBuffersBytes: 0,
            memCachedBytes: 0,
            swapUsedBytes: 0,
            swapTotalBytes: 0,
            volumes: [],
            uptimeSeconds: 0,
            cpuIsWaiting: true,
            volumesObservedAt: nil
        )
    }

    func overviewFromSnapshot(
        _ snapshot: SystemSnapshot, cpuTemp: Double?
    ) -> OverviewMetrics {
        OverviewMetrics(
            timestamp: Date(),
            cpuUsagePercent: snapshot.cpu.totalUsage,
            cpuCores: snapshot.cpu.perCore.map {
                CpuCoreLoad(id: $0.id, usagePercent: $0.totalUsage)
            },
            cpuTemperature: temperatures.cpu,
            load1: snapshot.cpu.load1,
            load5: snapshot.cpu.load5,
            load15: snapshot.cpu.load15,
            memUsedBytes: snapshot.memory.usedBytes,
            memTotalBytes: snapshot.memory.totalBytes,
            memFreeBytes: snapshot.memory.freeBytes,
            memAvailableBytes: snapshot.memory.availableBytes,
            memBuffersBytes: snapshot.memory.buffersBytes,
            memCachedBytes: snapshot.memory.cachedBytes,
            swapUsedBytes: snapshot.memory.swapUsedBytes,
            swapTotalBytes: snapshot.memory.swapTotalBytes,
            volumes: snapshot.mounts.map { DiskVolume(mount: $0) },
            uptimeSeconds: SaturatingArithmetic.int64(snapshot.cpu.uptimeSeconds),
            cpuIsWaiting: snapshot.cpu.isWaiting,
            volumesObservedAt: snapshot.mounts.isEmpty ? nil : Date()
        )
    }
}

extension AppViewModel.HapticEvent {
    var sensoryFeedback: SensoryFeedback {
        switch self {
        case .selection:
            return .selection
        case .light:
            return .impact(weight: .light)
        case .medium:
            return .impact(weight: .medium)
        case .heavy:
            return .impact(weight: .heavy)
        case .success:
            return .success
        case .warning:
            return .warning
        case .error:
            return .error
        }
    }
}
