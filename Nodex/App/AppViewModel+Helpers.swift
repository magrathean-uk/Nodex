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

    func sceneDidBecomeActive() {
        isSceneActive = true
        featurePollCoordinator.isPaused = false
        cancelBackgroundDisconnect()
        reconcileBackgroundAlertsWhenConnected()

        guard !isManuallyDisconnected, !servers.isEmpty else { return }

        if connectionState == .connected {
            if pollTask == nil {
                startPolling()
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
        Task { await self.connect(assumeConnected: hasConnectedOnce, preservePrefetch: hasConnectedOnce) }
    }

    /// An iOS interruption (Control Center, a call banner, the app switcher): feature polls keep their
    /// cadence and skip the fetches that fall due, and none starts, until the scene is active again (#16).
    func sceneDidBecomeInactive() {
        featurePollCoordinator.isPaused = true
    }

    func sceneDidEnterBackground() {
        isSceneActive = false
        scheduleBackgroundHealthCheck()
        guard !isManuallyDisconnected, connectionState == .connected else { return }

        cancelAllTasks()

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
                // TCP keepalive handles OS-level probing; this just measures round-trip latency.
                try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                guard !Task.isCancelled, selectedServerID == target.id else { return }
                if connectionState == .connected {
                    let start = Date()
                    do {
                        _ = try await sshClient.execute(
                            on: target, plan: .shell("echo ok", timeout: 10, readOnly: true))
                        guard !Task.isCancelled, selectedServerID == target.id else { return }
                        let latency = Date().timeIntervalSince(start)
                        updateConnectionQuality(latency: latency)
                    } catch {
                        // Heartbeat failed — connection quality tracking paused
                    }
                }
            }
        }
    }

    func updateConnectionQuality(latency: TimeInterval) {
        lastPingLatency = latency
        latencyHistory.append(latency)
        if latencyHistory.count > 10 { latencyHistory.removeFirst() }
        let avg = latencyHistory.reduce(0, +) / Double(latencyHistory.count)
        connectionQuality =
            avg < 0.2 ? .excellent : (avg < 0.5 ? .good : (avg < 1.0 ? .fair : .poor))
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
            freshRoot: rootVolume.map { (used: $0.usedBytes, total: $0.totalBytes) },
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
        rootUsed: Int64?, rootTotal: Int64?, temperature: Double?, now: Date = Date(), serverID: UUID
    ) {
        guard !isDemoMode, selectedServerID == serverID else { return }
        let disk = rootUsed.flatMap { used in rootTotal.flatMap { MetricReadingPolicy.percent(used: used, total: $0) } }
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
        dockerStatsUpdatedAt = nil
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
            cpuUsagePercent: 0,
            cpuCores: [],
            cpuTemperature: nil,
            load1: 0,
            load5: 0,
            load15: 0,
            memUsedBytes: 0,
            memTotalBytes: 0,
            memFreeBytes: 0,
            memAvailableBytes: 0,
            memBuffersBytes: 0,
            memCachedBytes: 0,
            swapUsedBytes: 0,
            swapTotalBytes: 0,
            rootUsedBytes: 0,
            rootTotalBytes: 0,
            volumes: [],
            uptimeSeconds: 0,
            cpuIsWaiting: true,
            rootObservedAt: nil
        )
    }

    func overviewFromSnapshot(
        _ snapshot: SystemSnapshot, cpuTemp: Double?, cpuIsWaiting: Bool = false
    ) -> OverviewMetrics {
        let rootVolume = snapshot.mounts.first(where: { $0.mountPoint == "/" })
        let volumes = snapshot.mounts.map {
            DiskVolume(
                mountPoint: $0.mountPoint,
                totalBytes: $0.totalBytes,
                usedBytes: $0.usedBytes,
                fsType: $0.fsType
            )
        }

        return OverviewMetrics(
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
            rootUsedBytes: rootVolume?.usedBytes ?? 0,
            rootTotalBytes: rootVolume?.totalBytes ?? 0,
            volumes: volumes,
            uptimeSeconds: SaturatingArithmetic.int64(snapshot.cpu.uptimeSeconds),
            cpuIsWaiting: cpuIsWaiting,
            rootObservedAt: rootVolume == nil ? nil : Date()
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
