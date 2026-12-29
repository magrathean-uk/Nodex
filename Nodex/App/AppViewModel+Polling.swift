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

    /// What decides how often the selected server is read now.
    var pollingPolicyInput: PollingPolicyInput {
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
        return PollingPolicyInput(
            serverPollIntervalSeconds: hostConfig.pollIntervalSeconds,
            minimumInterval: minimumPollInterval,
            lastPingLatency: lastPingLatency,
            thermalState: thermalState,
            lowPowerMode: Foundation.ProcessInfo.processInfo.isLowPowerModeEnabled,
            sceneActive: isSceneActive
        )
    }

    var configuredPollInterval: TimeInterval {
        PollingCadencePolicy.coreInterval(pollingPolicyInput)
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
                        backgroundSignInWorked(for: serverID)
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
                        await reconnectWithBackoff(after: displayErrorMessage(error))
                        return
                    }
                }
            }

            let interval = PollingLifecyclePolicy.jitteredInterval(base: configuredPollInterval)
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
            // A switch of servers before this task runs cancels it: the poll would ask the new server.
            try Task.checkCancellation()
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

        // Always pull core metrics first so the Overview can paint ASAP.
        let fastRaw = try await monitoringService.fetchFastPollRaw(host: config)
        // The earlier counters and their time are taken together, after the read, so they belong to each other.
        // Counters from before a longer absence would give its average as the load now, so they are left out.
        let baselineInterval = RateBaselinePolicy.interval(
            since: lastFastPollDate, to: fastStart, pollInterval: configuredPollInterval)
        let previousCPUSummary = baselineInterval == nil ? nil : self.previousCPUSummary
        let previousNetDevRaw = baselineInterval == nil ? nil : self.pollingService.previousNetDevRaw
        let lastPollInterval = baselineInterval ?? configuredPollInterval
        self.lastPollInterval = lastPollInterval
        let monitoringService = self.monitoringService
        let res = await Task.detached(priority: .medium) {
            return await monitoringService.parseFastPoll(
                raw: fastRaw,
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
            netDevRaw: res.4,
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
        if !parsed.mounts.isEmpty {
            var updated = overview
            updated.volumes = parsed.mounts.map { DiskVolume(mount: $0) }
            updated.volumesObservedAt = Date()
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
            disk: observedRoot?.usagePercent, temperature: parsed.thermalTemp, serverID: serverID)
    }

    func applyFastPollResult(
        for serverID: UUID,
        snapshot: SystemSnapshot,
        cpuSummary: CPUSummary,
        tempReading: Double?,
        netDevRaw: String,
        fastStart: Date
    ) async {
        guard mayApplyResult(for: serverID) else { return }
        // A late startup result must not replace a newer one: order by observation time (#62).
        guard PublicationOrder.mayPublish(observedAt: fastStart, newestPublished: lastFastPollDate) else { return }
        let previousNetwork = network
        let updatedInterfaces = await Task.detached(priority: .userInitiated) {
            PollingService.rateAwareNetwork(from: snapshot.interfaces, previous: previousNetwork)
        }.value
        guard mayApplyResult(for: serverID) else { return }
        // Another publication may have landed while the rates were computed.
        guard PublicationOrder.mayPublish(observedAt: fastStart, newestPublished: lastFastPollDate) else { return }

        // Only a result that is still the newest touches CPU state, so a late seed adds no duplicate point.
        previousCPUSummary = cpuSummary
        // No usage (a first sample, a restarted server, unreadable counters) is a gap in the trend, not a zero.
        if let cpuUsage = cpuSummary.totalUsage {
            cpuHistory = ChartSeriesPolicy.retained(
                cpuHistory + [ChartSample(date: fastStart, value: cpuUsage)],
                now: fastStart, window: 30 * 60, maxCount: 1800)
        }

        // While the live stream is delivering frames it owns the active rates; this poll then adds metadata only.
        if NetworkStreamPolicy.streamOwnsRates(
            requested: isNetworkStreaming, lastFrameAt: lastNetworkFrameAt, now: Date())
        {
            network = PollingService.keepingRates(of: network, in: updatedInterfaces)
        } else {
            network = updatedInterfaces
        }
        pollingService.previousNetDevRaw = netDevRaw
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
            interfaces: updatedInterfaces
        )

        var newOverview = overviewFromSnapshot(fullSnapshot, cpuTemp: temperatures.cpu)
        // fastPollCore omits [DF], so mounts come only from the static poll every ~60s.
        // Preserve the last known volumes so the storage section never flickers empty.
        if fullSnapshot.mounts.isEmpty {
            newOverview.volumes = overview.volumes
            // Keep the age of the cached capacity: this poll did not measure it again.
            newOverview.volumesObservedAt = overview.volumesObservedAt
            newOverview.volumesIncomplete = overview.volumesIncomplete
        }
        overview = newOverview
        persistMetricSnapshot(
            fullSnapshot: fullSnapshot,
            cpuUsage: cpuSummary.totalUsage,
            freshTemperature: tempReading,
            now: fastStart,
            serverID: serverID
        )
        // No catalogue write here: a fast poll changes no shortcut metadata (issue #63).
        lastUpdated = fastStart
    }

    /// A failed poll or refresh of `serverID`. A late failure from a server the user has since left
    /// says nothing about the selected one and changes nothing (D34).
    func handlePollError(_ error: Error, serverID: UUID) {
        if stopForHostKeyFailure(error, serverID: serverID) { return }
        // The user disconnected meanwhile: the error says nothing about a connection that is wanted.
        guard selectedServerID == serverID, !isManuallyDisconnected else { return }
        consecutiveFailures += 1
        if !hasConnectedOnce {
            if connectionState != .connecting {
                connectionState = .connecting
            }
            return
        }
        connectionState = .error(message: displayErrorMessage(error))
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

    /// Checks what the server offers, or joins the check that is already running for it: a second probe would
    /// make services and containers wait on the same shell, and its failure could hide the first one's success.
    func refreshCapabilities() async {
        if isDemoMode {
            capabilitiesReady = true
            capabilityDetectionError = nil
            return
        }

        guard connectionState == .connected else { return }
        let config = hostConfig
        if let running = capabilitiesCheck, running.serverID == config.id {
            await running.task.value
            return
        }
        let token = UUID()
        let task = Task {
            // A teardown, or a check of another server, may have taken its place meanwhile.
            defer { if capabilitiesCheck?.token == token { capabilitiesCheck = nil } }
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
        capabilitiesCheck = (token, config.id, task)
        await task.value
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
            // Best-effort; keep existing distro if detection fails, and ask again on the next connection.
            if mayApplyResult(for: config.id) { distroDetectionAttempted = false }
        }
    }

    /// Nil for a distribution without a family of its own; the caller keeps what it has.
    func detectDistro(from output: String) -> DistroFamily? {
        LinuxDistroDetection.detect(osRelease: output).family.flatMap { DistroFamily(rawValue: $0.rawValue) }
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

    /// Refresh in the toolbar and a pull to refresh. Without a connection there is nothing to read, so they connect.
    func refreshOrConnect(scope: RefreshScope) async -> RefreshFeedback {
        guard connectionState != .connected else { return await refreshNow(scope: scope) }
        await connect()
        return connectionState == .connected ? .succeeded : .failed
    }

    /// Reads again what `scope` shows, and returns what became of that, not of a poll that landed meanwhile.
    @discardableResult
    func refreshNow(scope: RefreshScope) async -> RefreshFeedback {
        guard connectionState == .connected else { return .failed }
        let serverID = hostConfig.id
        // Each read asks the server that is selected when it starts, so a switch or a cancellation ends the refresh.
        func mayReadOn() -> Bool { !Task.isCancelled && hostConfig.id == serverID }
        var parts: [RefreshFeedback] = []
        switch scope {
        case .overview:
            parts.append(await refreshMetricsNow())
            // An open Overview disclosure asked for alerts; refreshing the page refreshes them too.
            if mayReadOn(), monitorSession.requestedFeatures.contains(.alerts) {
                parts.append(await refreshAlertsNow().refreshFeedback)
            }
        case .network:
            parts.append(await refreshMetricsNow())
        case .services:
            parts.append(await refreshServices().refreshFeedback)
        case .alerts:
            if mayReadOn() { parts += await refreshServicesAndAlerts() }
        case .docker:
            // No known runtime: look again first, so one installed since the last check is found. A check
            // already running answers this refresh too.
            if !isDemoMode, hostConfig.capabilities?.hasDocker != true {
                await refreshCapabilities()
                // That there is no runtime is an answer as well.
                parts.append(capabilityDetectionError == nil ? .succeeded : .failed)
            }
            if mayReadOn() { parts.append(await refreshDockerNow().refreshFeedback) }
        case .all:
            parts.append(await refreshMetricsNow())
            if mayReadOn() { parts += await refreshServicesAndAlerts() }
        }
        // Another server was selected meanwhile, or the refresh was given up: what is on screen now was not all refreshed.
        guard mayReadOn() else { return .skipped }
        return connectionState == .connected ? .combined(parts) : .failed
    }

    /// Reads services and alerts with one listing. The alerts are judged against the service list, so their check
    /// reads it first, and a listing that failed or came back empty fails the check: its result covers both.
    /// That check does not run without a connection, and in the demo it lists nothing. There the services are read
    /// by themselves, which can also end an outage, and the alerts after them.
    private func refreshServicesAndAlerts() async -> [RefreshFeedback] {
        guard isDemoMode || connectionState != .connected else { return [await refreshAlertsNow().refreshFeedback] }
        let serverID = hostConfig.id
        let listed = await refreshServices().refreshFeedback
        guard !Task.isCancelled, hostConfig.id == serverID else { return [listed] }
        return [listed, await refreshAlertsNow().refreshFeedback]
    }

    @discardableResult
    func refreshMetricsNow() async -> RefreshFeedback {
        if isDemoMode {
            await pollDemoOnce()
            return .succeeded
        }

        guard connectionState == .connected else { return .failed }
        let config = hostConfig
        let before = lastUpdated
        let attempt = connectionAttemptToken
        do {
            try await performPollOnce()
            guard mayApplyResult(for: config.id) else { return .skipped }
            let feedback: RefreshFeedback = lastUpdated == before ? .skipped : .succeeded
            if config.publicIPEnabled, publicIP == nil {
                let ip = try? await monitoringService.fetchPublicIPDirect(host: config)
                guard mayApplyResult(for: config.id) else { return .skipped }
                recordPublicIPResult(ip, at: Date())
            }
            return feedback
        } catch {
            if Task.isCancelled { return .skipped }
            // The poll it joined was ended by a disconnect, the background or a new attempt: no connection failed.
            if error is CancellationError || connectionAttemptToken != attempt {
                stopForHostKeyFailure(error, serverID: config.id)
                return .skipped
            }
            handlePollError(error, serverID: config.id)
            return .failed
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
                disk: nil, temperature: cpu.currentCelsius, serverID: config.id)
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

    /// Reads the first screen's data for a server that is not saved yet, on the connection its test opened.
    /// `capabilities` are the ones that test has just read.
    func prefetchOnboardingData(
        for config: HostConfig,
        using monitoringService: MonitoringService,
        capabilities: ServerCapabilities
    ) async -> OnboardingPrefetch? {
        do {
            let started = Date()
            let (snapshot, cpuSummary, tempReading, _, netDevRaw) =
                try await monitoringService.fetchFastPollDirect(
                    host: config,
                    previousCPUSummary: nil,
                    previousNetDevRaw: nil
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
            let overview = overviewFromSnapshot(snapshot, cpuTemp: temps.cpu)
            let publicIP: String?
            if config.publicIPEnabled {
                publicIP = try? await monitoringService.fetchPublicIPDirect(host: config)
            } else {
                publicIP = nil
            }
            return OnboardingPrefetch(
                overview: overview,
                network: snapshot.interfaces,
                cpuSummary: cpuSummary,
                temperatures: temps,
                publicIP: publicIP,
                capabilities: capabilities,
                netDevRaw: netDevRaw,
                timestamp: started
            )
        } catch {
            return nil
        }
    }

    /// A prefetch that ends after the first live poll is older than what is on screen, so it is dropped.
    func applyOnboardingPrefetch(_ prefetch: OnboardingPrefetch) {
        guard PublicationOrder.mayPublish(observedAt: prefetch.timestamp, newestPublished: lastFastPollDate)
        else { return }
        overview = prefetch.overview
        network = prefetch.network
        temperatures = prefetch.temperatures
        cpuHistory = []  // the first CPU sample has no delta yet
        previousCPUSummary = prefetch.cpuSummary
        pollingService.previousNetDevRaw = prefetch.netDevRaw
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

extension FeaturePollCoordinator.PollResult {
    var refreshFeedback: RefreshFeedback {
        switch self {
        case .success: .succeeded
        case .failure: .failed
        case .skipped: .skipped
        }
    }
}
