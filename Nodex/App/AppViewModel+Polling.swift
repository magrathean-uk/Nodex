//
//  AppViewModel+Polling.swift
//  Nodex
//

import Foundation
import NodexCore
import SwiftData
import SwiftUI
import os

private let logger = Logger.polling

extension AppViewModel {

    // MARK: - Polling Loop

    // MARK: - Polling Loop

    var configuredPollInterval: TimeInterval {
        let thermalState: NodexThermalState
        switch Foundation.ProcessInfo.processInfo.thermalState {
        case .critical:
            thermalState = .critical
        case .serious:
            thermalState = .serious
        case .fair:
            thermalState = .fair
        default:
            thermalState = .nominal
        }
        let input = PollingPolicyInput(
            serverPollIntervalSeconds: hostConfig.pollIntervalSeconds,
            minimumInterval: minimumPollInterval,
            lastPingLatency: lastPingLatency,
            thermalState: thermalState,
            lowPowerMode: Foundation.ProcessInfo.processInfo.isLowPowerModeEnabled,
            sceneActive: isSceneActive
        )
        return PollingCadencePolicy.coreInterval(input)
    }

    func startPolling() {
        pollTask?.cancel()
        let token = UUID()
        let serverID = hostConfig.id
        pollTaskToken = token
        pollTask = Task { [weak self] in
            await self?.pollLoop(serverID: serverID, token: token)
        }
        resumeRequestedFeaturePolls()
    }

    func pollLoop(serverID: UUID, token: UUID) async {
        defer {
            if pollTaskToken == token {
                pollTask = nil
            }
        }
        while !Task.isCancelled && !isManuallyDisconnected && selectedServerID == serverID {
            if isDemoMode {
                await pollDemoOnce()
            } else {
                do {
                    try await performPollOnce()
                    guard mayApplyResult(for: serverID) else { return }
                    consecutiveFailures = 0
                    if connectionState != .connected {
                        connectionState = .connected
                    }
                    hasConnectedOnce = true

                    // A failed check waits for Retry instead of repeating on every poll.
                    if !capabilitiesReady && capabilityDetectionError == nil {
                        await refreshCapabilities()
                    }
                } catch {
                    if Task.isCancelled || selectedServerID != serverID { return }
                    // Also before the first success (an optimistic onboarding connect), so the
                    // host-key message and Retry show instead of "connecting".
                    if stopForHostKeyFailure(error, serverID: serverID) { return }
                    handlePollError(error, serverID: serverID)
                    if consecutiveFailures >= maxConsecutiveFailures {
                        await reconnectWithBackoff()
                        return
                    }
                }
            }

            let interval = FeaturePollScheduler().interval(
                for: .overview,
                configuredPollInterval: configuredPollInterval,
                serverPollInterval: hostConfig.pollIntervalSeconds
            )
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
    }

    func performPollOnce() async throws {
        if let task = inFlightPollOnceTask {
            try await task.value
            return
        }

        let token = UUID()
        inFlightPollOnceToken = token
        let task = Task { [weak self] in
            guard let self else { return }
            try await self.pollOnce()
        }
        inFlightPollOnceTask = task
        defer {
            if inFlightPollOnceToken == token {
                inFlightPollOnceTask = nil
            }
        }
        try await task.value
    }

    func pollOnce() async throws {
        let config = hostConfig
        let fastStart = Date()
        let elapsed = fastStart.timeIntervalSince(lastFastPollDate ?? fastStart)
        let interval = elapsed > 0 ? elapsed : configuredPollInterval
        self.lastPollInterval = interval  // Set the property here

        // Always pull core metrics first so the Overview can paint ASAP.
        let fastRaw = try await monitoringService.fetchFastPollRaw(host: config)
        let previousCPUSummary = self.previousCPUSummary
        let previousNetDevRaw = self.pollingService.previousNetDevRaw
        let lastPollInterval = self.lastPollInterval
        let monitoringService = self.monitoringService
        let res = await Task.detached(priority: .medium) {
            return await monitoringService.parseFastPoll(
                raw: fastRaw,
                host: config,
                previousCPUSummary: previousCPUSummary,
                previousNetDevRaw: previousNetDevRaw,
                interval: lastPollInterval
            )
        }.value
        guard mayApplyResult(for: config.id) else { return }
        await applyFastPollResult(
            for: config.id,
            snapshot: res.0,
            cpuSummary: res.1,
            tempReading: res.2,
            diskstatsRaw: res.4,
            netDevRaw: res.5,
            fastStart: fastStart
        )
        guard mayApplyResult(for: config.id) else { return }

        // Slow-changing metrics (mounts, addresses, interface speeds, thermal).
        if pollingService.shouldRunSlowPoll(now: fastStart) {
            pollingService.lastSlowPollDate = fastStart

            // Parse static poll in background so main thread isn't stalled.
            do {
                let staticRaw = try await monitoringService.fetchStaticPollRaw(host: config)
                let parsed = await Task.detached(priority: .medium) { [staticRaw] in
                    Parsers.parseStaticPollSections(raw: staticRaw)
                }.value
                guard mayApplyResult(for: config.id) else { return }
                applyStaticPollEnrichment(parsed: parsed, for: config.id)
                await fetchSensorsTemperatureIfNeeded(for: config)
            } catch {
                // A host-key decision must reach the poll loop, not vanish in a log line.
                if let sshError = error as? SSHError {
                    switch sshError {
                    case .hostKeyMismatch, .hostKeyNotTrusted, .hostKeyStoreFailed:
                        throw error
                    default:
                        break
                    }
                }
                if error is HostKeyHoldRefusal { throw error }
                if mayApplyResult(for: config.id) { overview.volumesIncomplete = true }
                logger.warning("Static poll fetch failed: \(error.localizedDescription)")
            }

            // The sensors await can outlive this poll (endpoint edit, server switch, cancel): recheck before
            // starting or replacing the public-IP task for a stale endpoint.
            guard !Task.isCancelled, mayApplyResult(for: config.id) else { return }

            // Public IP uses a slow external HTTP call — fire-and-forget so it never
            // blocks the fast-metrics loop. It lands whenever curl finishes.
            let lowPowerMode = Foundation.ProcessInfo.processInfo.isLowPowerModeEnabled
            let publicIPAge = pollingService.lastPublicIPUpdated.map { fastStart.timeIntervalSince($0) }
            let shouldFetchPublicIP = config.publicIPEnabled
                && isSceneActive
                && !lowPowerMode
                && (publicIPAge ?? .infinity) >= PublicIPPolicy.repeatInterval(after: publicIPRecord)
            if shouldFetchPublicIP {
                publicIPTask?.cancel()
                let token = UUID()
                publicIPTaskToken = token
                publicIPTask = Task { [weak self] in
                    guard let self else { return }
                    defer {
                        if self.publicIPTaskToken == token {
                            self.publicIPTask = nil
                        }
                    }
                    let ip = try? await self.monitoringService.fetchPublicIPDirect(host: config)
                    guard self.mayApplyResult(for: config.id) else { return }
                    self.recordPublicIPResult(ip, at: Date())
                }
            }
        }
    }

    func applyStaticPollEnrichment(parsed: StaticPollResult, for serverID: UUID) {
        guard selectedServerID == serverID else { return }
        // Before the volumes, and also without any: those on screen are then the last ones that were read.
        overview.volumesIncomplete = parsed.mountsIncomplete
        let mounts = parsed.mounts
        if !mounts.isEmpty {
            let rootVolume = mounts.first(where: { $0.mountPoint == "/" })
            let volumes = mounts.map {
                DiskVolume(
                    mountPoint: $0.mountPoint,
                    totalBytes: $0.totalBytes,
                    usedBytes: $0.usedBytes,
                    fsType: $0.fsType
                )
            }

            var updated = overview
            if let rootVolume {
                updated.rootUsedBytes = rootVolume.usedBytes
                updated.rootTotalBytes = rootVolume.totalBytes
            }
            updated.volumes = volumes
            if rootVolume != nil { updated.rootObservedAt = Date() }
            overview = updated
        }

        let addrMap = parsed.addrMap
        let speedMap = parsed.speedMap
        let defaultRouteIface = parsed.defaultRouteIface

        let linkStates = parsed.linkStateMap
        if !addrMap.isEmpty || !speedMap.isEmpty || defaultRouteIface != nil || !linkStates.isEmpty {
            network = network.map { iface in
                let addrs = addrMap[iface.name]
                let mergedIpv4 = addrs?.0 ?? iface.ipv4
                let mergedIpv6 = addrs?.1 ?? iface.ipv6
                let mergedSpeed = speedMap[iface.name] ?? iface.speed
                let mergedDefaultRoute =
                    defaultRouteIface.map { $0 == iface.name } ?? iface.isDefaultRoute
                return NetworkInterfaceSample(
                    id: iface.id,
                    name: iface.name,
                    ipv4: mergedIpv4,
                    ipv6: mergedIpv6,
                    rxBytesPerSec: iface.rxBytesPerSec,
                    txBytesPerSec: iface.txBytesPerSec,
                    rxTotalBytes: iface.rxTotalBytes,
                    txTotalBytes: iface.txTotalBytes,
                    isUp: linkStates[iface.name].map { $0 == .up } ?? iface.isUp,
                    isDefaultRoute: mergedDefaultRoute,
                    speed: mergedSpeed,
                    rxHistory: iface.rxHistory,
                    txHistory: iface.txHistory,
                    linkState: linkStates[iface.name] ?? iface.linkState
                )
            }
        }

        if let temp = parsed.thermalTemp {
            pollingService.sensorsSourceServerID = nil  // thermal is the source again; the fallback stays quiet
            temperatures.cpu = TemperatureReading(
                id: "cpu-thermal",
                sensorName: "CPU",
                label: "CPU",
                currentCelsius: temp,
                highCelsius: 85.0,
                criticalCelsius: 100.0
            )
            var updated = overview
            updated.cpuTemperature = temperatures.cpu
            overview = updated
        }

        // Slow readings are recorded when this poll observed them, with that time.
        let observedRoot = parsed.mounts.first(where: { $0.mountPoint == "/" })
        persistSlowReadings(
            rootUsed: observedRoot?.usedBytes, rootTotal: observedRoot?.totalBytes,
            temperature: parsed.thermalTemp, serverID: serverID)
    }

    func applyFastPollResult(
        for serverID: UUID,
        snapshot: SystemSnapshot,
        cpuSummary: CPUSummary,
        tempReading: Double?,
        diskstatsRaw: String,
        netDevRaw: String,
        fastStart: Date
    ) async {
        guard mayApplyResult(for: serverID) else { return }
        // A late startup result must not replace a newer one: order by observation time (#62).
        guard PublicationOrder.mayPublish(observedAt: fastStart, newestPublished: lastFastPollDate) else { return }
        let interval = max(
            fastStart.timeIntervalSince(lastFastPollDate ?? fastStart),
            configuredPollInterval)
        let previousNetwork = network
        let previousDiskstats = pollingService.previousDiskstatsRaw
        let computed = await Task.detached(priority: .userInitiated) {
            let updatedInterfaces = PollingService.rateAwareNetwork(
                from: snapshot.interfaces,
                previous: previousNetwork
            )
            let currentDiskstats = Parsers.parseDiskstats(
                currentRaw: diskstatsRaw,
                previousRaw: previousDiskstats,
                intervalSeconds: interval
            )
            return (updatedInterfaces, currentDiskstats)
        }.value
        guard mayApplyResult(for: serverID) else { return }
        // Another publication may have landed while the rates were computed.
        guard PublicationOrder.mayPublish(observedAt: fastStart, newestPublished: lastFastPollDate) else { return }

        // Only a result that is still the newest touches CPU state, so a late seed adds no duplicate point.
        // The first CPU sample has no delta to compare with, so it is a waiting state, not a reading.
        let cpuIsWaiting = previousCPUSummary == nil
        previousCPUSummary = cpuSummary
        if !cpuIsWaiting {
            cpuHistory = ChartSeriesPolicy.retained(
                cpuHistory + [ChartSample(date: fastStart, value: cpuSummary.totalUsage)],
                now: fastStart, window: 30 * 60, maxCount: 1800)
        }

        // While the live stream is delivering frames it owns the active rates; this poll then adds metadata only.
        if NetworkStreamPolicy.streamOwnsRates(
            requested: isNetworkStreaming, lastFrameAt: lastNetworkFrameAt, now: Date())
        {
            network = PollingService.keepingRates(of: network, in: computed.0)
        } else {
            network = computed.0
        }
        pollingService.previousNetDevRaw = netDevRaw
        pollingService.previousDiskstatsRaw = diskstatsRaw
        lastFastPollDate = fastStart

        if let temp = tempReading {
            temperatures.cpu = TemperatureReading(
                id: "cpu-thermal",
                sensorName: "CPU",
                label: "CPU",
                currentCelsius: temp,
                highCelsius: 85.0,
                criticalCelsius: 100.0
            )
        }

        let fullSnapshot = SystemSnapshot(
            cpu: snapshot.cpu,
            memory: snapshot.memory,
            mounts: snapshot.mounts,
            disks: computed.1,
            interfaces: computed.0
        )

        var newOverview = overviewFromSnapshot(
            fullSnapshot, cpuTemp: temperatures.cpu?.currentCelsius,
            cpuIsWaiting: cpuIsWaiting
        )
        // fastPollCore omits [DF], so mounts come only from the static poll every ~60s.
        // Preserve the last known volumes so the storage section never flickers empty.
        if fullSnapshot.mounts.isEmpty {
            newOverview.volumes = overview.volumes
            newOverview.rootUsedBytes = overview.rootUsedBytes
            newOverview.rootTotalBytes = overview.rootTotalBytes
            // Keep the age of the cached capacity: this poll did not measure it again.
            newOverview.rootObservedAt = overview.rootObservedAt
            newOverview.volumesIncomplete = overview.volumesIncomplete
        }
        overview = newOverview
        persistMetricSnapshot(
            fullSnapshot: fullSnapshot,
            cpuUsage: cpuIsWaiting ? nil : cpuSummary.totalUsage,
            freshTemperature: tempReading,
            now: fastStart,
            serverID: serverID
        )
        // No catalogue write here: a fast poll changes no shortcut metadata (issue #63).
        lastUpdated = fastStart
        featurePollCoordinator.recordSuccess(.overview, at: fastStart)
    }

    /// A failed poll or refresh of `serverID`. A late failure from a server the user has since left
    /// says nothing about the selected one and changes nothing (D34).
    func handlePollError(_ error: Error, serverID: UUID) {
        if stopForHostKeyFailure(error, serverID: serverID) { return }
        guard selectedServerID == serverID else { return }
        consecutiveFailures += 1
        if !hasConnectedOnce {
            if connectionState != .connecting {
                connectionState = .connecting
            }
            return
        }
        let message = displayErrorMessage(error)
        featurePollCoordinator.recordError(.overview, message: message)
        connectionState = .error(message: message)
        appendSSHLog(
            SSHLogEntry(
                timestamp: Date(), direction: .error, command: "Poll Loop", content: "",
                duration: 0, error: error.localizedDescription))
    }

    func displayErrorMessage(_ error: Error) -> String {
        if let refusal = error as? HostKeyHoldRefusal { return displayErrorMessage(refusal.hostKeyError) }
        if let sshError = error as? SSHError {
            switch sshError {
            case .commandFailed(let message):
                let lower = message.lowercased()
                if lower.contains("__nodex") || lower.contains("printf")
                    || lower.contains("export path")
                {
                    return "SSH command failed. Tap to reconnect."
                }
                if message.contains("\n") || message.count > 140 {
                    return "SSH command failed. Tap to reconnect."
                }
                return sshError.localizedDescription
            case .authenticationFailed(let message), .hostKeyStoreFailed(let message):
                // Fixed texts of the app that name the cause: a rejection, a further step, no answer in time.
                return message
            case .connectionFailed(let message):
                let lower = message.lowercased()
                if lower.contains("__nodex") || lower.contains("printf")
                    || lower.contains("export path") || message.contains("\n")
                {
                    return "SSH connection failed. Tap to reconnect."
                }
                // Use diagnostic summary+suggestion for rich error messages produced by SSHDiagnostic
                return SSHDiagnostic.from(sshError).userMessage
            case .timeout:
                return "SSH command timed out. Tap to reconnect."
            case .parseError:
                return "SSH response error. Tap to reconnect."
            case .notImplemented:
                return sshError.localizedDescription
            case .hostKeyMismatch:
                return "Host key changed. Verify the fingerprint before reconnecting."
            case .hostKeyNotTrusted:
                return "Host key not trusted. Tap to reconnect."
            }
        }
        let description = error.localizedDescription
        if description.contains("\n") || description.count > 140 {
            return SSHDiagnostic.from(error).userMessage
        }
        return description
    }

    // MARK: - Capabilities

    func refreshCapabilities() async {
        if isDemoMode {
            capabilitiesReady = true
            capabilityDetectionError = nil
            return
        }

        guard connectionState == .connected else { return }
        let config = hostConfig
        capabilitiesCheckInFlight = true
        defer { capabilitiesCheckInFlight = false }
        do {
            let caps = try await monitoringService.fetchCapabilities(host: config)
            guard mayApplyResult(for: config.id) else { return }
            capabilities = caps
            // Only the capabilities, onto the row as saved now, never the copy taken before the await
            // (a host or credential saved from Settings meanwhile must survive).
            updateServerFields(config.id, [.capabilities(caps)])
            capabilitiesReady = true
            capabilityDetectionError = nil
        } catch {
            guard mayApplyResult(for: config.id) else { return }
            // A failed check is not a finished one: the guidance shows the failure and a retry, no list. An
            // earlier finished check on this connection stays valid.
            capabilityDetectionError = error.localizedDescription
        }
    }

    // MARK: - Distro Detection

    func detectAndUpdateDistro() async {
        let config = hostConfig
        do {
            let osRelease = try await sshClient.execute(
                on: config, plan: SSHCommand.detectDistro.plan(timeout: 5, readOnly: true))
            guard mayApplyResult(for: config.id) else { return }
            // Only the distro, onto the row as saved now: a host or credential saved from Settings
            // during the await must not be replaced by the copy taken before it. An unchanged distro
            // saves nothing and leaves the Shortcuts catalogue alone.
            guard let detected = detectDistro(from: osRelease), detected != hostConfig.distro else { return }
            updateServerFields(config.id, [.distro(detected)])
        } catch {
            // Best-effort; keep existing distro if detection fails.
        }
    }

    func detectDistro(from output: String) -> DistroFamily? {
        let lines = output.split(separator: "\n")
        var props: [String: String] = [:]

        for line in lines {
            let parts = line.split(separator: "=", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"")))
            }
            if parts.count == 2 {
                props[parts[0]] = parts[1].lowercased()
            }
        }

        if let id = props["ID"] {
            if id.contains("debian") || id.contains("ubuntu") || id.contains("pop")
                || id.contains("mint") || id.contains("elementary")
            {
                return .debian
            }
            if id.contains("almalinux") || id.contains("rocky") || id.contains("centos")
                || id.contains("rhel")
            {
                return .rhel
            }
            if id.contains("fedora") { return .fedora }
            if id.contains("opensuse") { return .opensuse }
            if id.contains("suse") || id.contains("sled") { return .suse }
            if id.contains("manjaro") || id.contains("arch") { return .arch }
        }

        let lower = output.lowercased()
        if lower.contains("debian") || lower.contains("ubuntu") || lower.contains("pop")
            || lower.contains("mint") || lower.contains("elementary")
        {
            return .debian
        }
        if lower.contains("almalinux") || lower.contains("rocky") || lower.contains("centos") {
            return .rhel
        }
        if lower.contains("fedora") { return .fedora }
        if lower.contains("rhel") || lower.contains("red hat") { return .rhel }
        if lower.contains("opensuse") { return .opensuse }
        if lower.contains("suse") || lower.contains("sled") { return .suse }
        if lower.contains("manjaro") || lower.contains("arch") { return .arch }

        return nil
    }

    // MARK: - Ad-hoc Refresh

    enum RefreshScope {
        case overview
        case network
        case services
        case alerts
        case docker
        case all
    }

    func refreshNow(scope: RefreshScope) async {
        guard connectionState == .connected else { return }
        switch scope {
        case .overview:
            await refreshMetricsNow()
            // An open Overview disclosure asked for alerts; refreshing the page refreshes them too.
            if monitorSession.requestedFeatures.contains(.alerts) { await refreshAlertsNow() }
        case .network:
            await refreshMetricsNow()
        case .services:
            await refreshServices()
        case .alerts:
            await refreshAlertsNow()
            await refreshServices()
        case .docker:
            // No known runtime: look again first, so one installed since the last check is found. A check
            // already running answers this refresh too.
            if !isDemoMode, hostConfig.capabilities?.hasDocker != true, !capabilitiesCheckInFlight {
                await refreshCapabilities()
            }
            await refreshDockerNow()
        case .all:
            await refreshMetricsNow()
            await refreshServices()
            await refreshAlertsNow()
        }
    }

    func refreshMetricsNow() async {
        if isDemoMode {
            await pollDemoOnce()
            return
        }

        guard connectionState == .connected else { return }
        let config = hostConfig
        do {
            try await performPollOnce()
            guard mayApplyResult(for: config.id) else { return }
            if config.publicIPEnabled, publicIP == nil {
                let ip = try? await monitoringService.fetchPublicIPDirect(host: config)
                guard mayApplyResult(for: config.id) else { return }
                recordPublicIPResult(ip, at: Date())
            }
        } catch {
            if Task.isCancelled { return }
            handlePollError(error, serverID: config.id)
        }
    }

    /// A host whose CPU temperature is reported only by lm-sensors has no [THERMAL] reading in the static poll.
    /// After a slow poll's static result is applied, the read-only sensors command runs once per connection
    /// when there is still no CPU reading; a result with readings is applied (never over a CPU reading the
    /// static poll produced), an empty or failed one is not asked again. Errors are not poll errors.
    func fetchSensorsTemperatureIfNeeded(for config: HostConfig) async {
        guard pollingService.sensorsFallbackSettledServerID != config.id else { return }
        // Once sensors supplied the CPU reading it is the source: every slow poll refreshes it (D98).
        let sensorsIsSource = pollingService.sensorsSourceServerID == config.id
        guard temperatures.cpu == nil || sensorsIsSource else { return }
        let readings = try? await monitoringService.fetchTemperatures(host: config)
        guard mayApplyResult(for: config.id) else { return }
        guard var merged = readings, merged.cpu != nil || merged.gpu != nil || !merged.all.isEmpty else {
            // Never had a sensors reading: not asked again on this connection. A source that returns nothing once
            // keeps its last reading and is asked again next time.
            if !sensorsIsSource { pollingService.sensorsFallbackSettledServerID = config.id }
            return
        }
        if !sensorsIsSource, let cpu = temperatures.cpu {
            merged.cpu = cpu  // the static poll's reading arrived meanwhile: it stays the source
            pollingService.sensorsFallbackSettledServerID = config.id
        } else if let cpu = merged.cpu {
            pollingService.sensorsSourceServerID = config.id
            // Read just now and the source, so it belongs in History; a reading kept from before does not.
            persistSlowReadings(
                rootUsed: nil, rootTotal: nil, temperature: cpu.currentCelsius, serverID: config.id)
        } else {
            // No CPU reading in this result (GPU or other sensors only): merged once, it never clears a CPU
            // reading or becomes the source; a first such result settles the fallback.
            merged.cpu = temperatures.cpu
            if !sensorsIsSource { pollingService.sensorsFallbackSettledServerID = config.id }
        }
        temperatures = merged
        var updated = overview
        updated.cpuTemperature = merged.cpu
        overview = updated
    }

    func prefetchOnboardingData(for config: HostConfig) async -> OnboardingPrefetch? {
        do {
            let (snapshot, cpuSummary, tempReading, _, diskstatsRaw, netDevRaw) =
                try await monitoringService.fetchFastPollDirect(
                    host: config,
                    previousCPUSummary: nil,
                    previousNetDevRaw: nil
                )
            let interval = Double(max(1, config.pollIntervalSeconds))
            let diskstats = Parsers.parseDiskstats(
                currentRaw: diskstatsRaw,
                previousRaw: nil,
                intervalSeconds: interval
            )
            let fullSnapshot = SystemSnapshot(
                cpu: snapshot.cpu,
                memory: snapshot.memory,
                mounts: snapshot.mounts,
                disks: diskstats,
                interfaces: snapshot.interfaces
            )
            var temps = SystemTemperatures()
            if let temp = tempReading {
                temps.cpu = TemperatureReading(
                    id: "cpu-thermal",
                    sensorName: "CPU",
                    label: "CPU",
                    currentCelsius: temp,
                    highCelsius: 85.0,
                    criticalCelsius: 100.0
                )
            }
            let overview = overviewFromSnapshot(
                fullSnapshot, cpuTemp: temps.cpu?.currentCelsius, cpuIsWaiting: true)
            let publicIP: String?
            if config.publicIPEnabled {
                publicIP = try? await monitoringService.fetchPublicIPDirect(host: config)
            } else {
                publicIP = nil
            }
            let capabilities = try? await monitoringService.fetchCapabilities(host: config)
            return OnboardingPrefetch(
                overview: overview,
                network: snapshot.interfaces,
                cpuSummary: cpuSummary,
                temperatures: temps,
                publicIP: publicIP,
                capabilities: capabilities,
                netDevRaw: netDevRaw,
                diskstatsRaw: diskstatsRaw,
                timestamp: Date()
            )
        } catch {
            return nil
        }
    }

    func applyOnboardingPrefetch(_ prefetch: OnboardingPrefetch) {
        overview = prefetch.overview
        network = prefetch.network
        temperatures = prefetch.temperatures
        cpuHistory = []  // the first CPU sample has no delta yet
        previousCPUSummary = prefetch.cpuSummary
        pollingService.previousNetDevRaw = prefetch.netDevRaw
        pollingService.previousDiskstatsRaw = prefetch.diskstatsRaw
        lastFastPollDate = prefetch.timestamp
        if hostConfig.publicIPEnabled {
            recordPublicIPResult(prefetch.publicIP, at: prefetch.timestamp)
            if prefetch.publicIP != nil {
                pollingService.lastSlowPollDate = prefetch.timestamp
            }
        }
        if let caps = prefetch.capabilities {
            capabilities = caps
            capabilitiesReady = true
            capabilityDetectionError = nil
        } else {
            capabilitiesReady = false
        }
        lastUpdated = prefetch.timestamp
    }

}
