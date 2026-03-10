import Combine
import Foundation
import SwiftData
import SwiftUI

@Observable @MainActor
final class AppViewModel {
    enum HapticEvent: Equatable {
        case selection
        case light
        case medium
        case heavy
        case success
        case warning
        case error
    }

    // MARK: - Services
    private let sshClient: SSHClient
    private let monitoringService: MonitoringService
    private let networkMonitor = NetworkMonitorService()
    private let alertEngine = AlertEngine()
    private let metricsStore = MetricsStore.shared
    private var modelContext: ModelContext?

    // MARK: - State
    var connectionState: ConnectionState = .disconnected
    var servers: [HostConfig] = []
    var hasAnyServers: Bool { !servers.isEmpty }
    var selectedServerID: UUID?
    var overview: OverviewMetrics
    var network: [NetworkInterfaceSample] = []
    var services: [ServiceInfo] = []
    var alerts: [AlertItem] = []
    var processes: [ProcessInfo] = []
    var logEvents: [LogEvent] = []
    var sshLogs: [SSHLogEntry] = []
    var lastUpdated: Date?
    var publicIP: String?
    var lastServicesUpdated: Date?
    var lastPublicIPUpdated: Date?
    var cpuHistory: [Double] = []
    var servicesError: String?
    var autoConnect: Bool = true {
        didSet { saveAutoConnect() }
    }
    var capabilities: ServerCapabilities?
    var capabilitiesReady: Bool = false
    var capabilityDetectionError: String?
    var connectionQuality: ConnectionQuality = .unknown
    var lastPingLatency: TimeInterval?
    var isReconnecting: Bool = false
    var reconnectAttempt: Int = 0
    var temperatures: SystemTemperatures = SystemTemperatures()

    /// Set by RootTabView when the Alerts tab becomes active/inactive.
    /// Controls journal fetch depth: 400 lines when visible, 50 in background.
    var alertsExpanded: Bool = false

    var dockerContainers: [DockerContainer] = []
    var dockerStats: [String: DockerContainerStats] = [:]
    var dockerTabActive: Bool = false
    var isRefreshingDocker: Bool = false
    var dockerError: String? = nil

    private(set) var journalUseRoot: Bool = false
    var isNetworkStreaming: Bool = false
    var hapticTrigger: Int = 0
    var hapticEvent: HapticEvent = .selection

    struct OnboardingPrefetch {
        let overview: OverviewMetrics
        let network: [NetworkInterfaceSample]
        let cpuSummary: CPUSummary
        let temperatures: SystemTemperatures
        let publicIP: String?
        let capabilities: ServerCapabilities?
        let netDevRaw: String?
        let diskstatsRaw: String?
        let timestamp: Date
    }

    private struct AlertsAggregationResult: Sendable {
        let history: [String: AlertItem]
        let alerts: [AlertItem]
    }

    // MARK: - Internal State
    private var pollTask: Task<Void, Never>?
    private var inFlightPollOnceTask: Task<Void, Error>?
    private var heartbeatTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var servicesPollTask: Task<Void, Never>?
    private var alertsPollTask: Task<Void, Never>?
    private var dockerPollTask: Task<Void, Never>?
    private var seedTask: Task<Void, Never>?
    private var networkStreamTask: Task<Void, Never>?
    private var networkStreamToken = UUID()

    private var consecutiveFailures = 0
    private let maxConsecutiveFailures = 5
    private let maxReconnectAttempts = 10
    private let maxSSHLogEntries = 500
    private let alertRetentionSeconds: TimeInterval = 72 * 60 * 60
    private let userDefaultsServersKey = "com.nodex.servers"
    private let userDefaultsAutoConnectKey = "com.nodex.autoconnect"
    private let userDefaultsFavoriteServersKey = "com.nodex.favoriteServers"

    private var isManuallyDisconnected = false
    private var distroDetectionAttempted = false
    var favoriteServerIDs: Set<UUID> = []

    // Polling State Helpers
    private var previousCPUSummary: CPUSummary?
    private var previousNetDevRaw: String?
    private var previousDiskstatsRaw: String?
    private var lastFastPollDate: Date?
    private var lastSlowPollDate: Date?
    private var lastJournalTimestamp: Date?
    private var latencyHistory: [TimeInterval] = []
    private var lastPollInterval: TimeInterval = 2.0
    private let maxLatencyHistory = 10
    private var alertHistoryByServerID: [UUID: [String: AlertItem]] = [:]
    private var hasConnectedOnce = false
    
    // MARK: - Demo Mode
    var isDemoMode: Bool = UserDefaults.standard.bool(forKey: "isDemoMode") {
        didSet { UserDefaults.standard.set(isDemoMode, forKey: "isDemoMode") }
    }
    
    static let demoServerConfig = HostConfig(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000000") ?? UUID(),
        displayName: "Demo Server",
        hostname: "demo.nodex.app",
        port: 22,
        username: "demo",
        authMethod: .none,
        sudoKeychainID: nil,
        pollIntervalSeconds: 2,
        alertLookbackMinutes: 60,
        publicIPEnabled: true,
        distro: .debian
    )

    // MARK: - Initialization

    init() {
        self.sshClient = SSHClient.shared
        self.monitoringService = MonitoringService(sshClient: self.sshClient)
        self.overview = AppViewModel.makeEmptyOverview()
        loadAutoConnect()
        loadFavoriteServers()
    }

    func triggerHaptic(_ event: HapticEvent) {
        hapticEvent = event
        hapticTrigger += 1
    }

    func loadData() {
        // Called on view appear if needed
    }

    var hostConfig: HostConfig {
        get {
            guard let id = selectedServerID, let server = servers.first(where: { $0.id == id })
            else {
                return servers.first ?? AppViewModel.createDefaultServer()
            }
            return server
        }
        set {
            if let index = servers.firstIndex(where: { $0.id == newValue.id }) {
                servers[index] = newValue
                saveServers()
            }
        }
    }

    /// True if sudo commands can be attempted (either passwordless or password is saved or journal root already granted).
    var hasSudoAccess: Bool {
        // Use self.journalUseRoot (the live @Observable property) not hostConfig.journalUseRoot
        // so the banner dismisses immediately when enableJournalRoot() is called.
        hostConfig.passwordlessSudo || hostConfig.sudoKeychainID != nil || journalUseRoot
    }

    var hasDockerAccess: Bool {
        if isDemoMode { return true }
        guard let caps = hostConfig.capabilities else { return false }
        return caps.hasDocker
    }

    var shouldNavigateToSettings: Bool = false

    // MARK: - Connection Management

    func connect(assumeConnected: Bool = false, preservePrefetch: Bool = false) async {
        isManuallyDisconnected = false
        // Restore persisted journalUseRoot from stored config
        journalUseRoot = hostConfig.journalUseRoot
        if pollTask != nil {
            if connectionState == .connected {
                return
            }
            cancelAllTasks()
        }
        if connectionState != .connected {
            await sshClient.disconnect(server: hostConfig)
        }

        if isDemoMode {
            connectionState = .connected
            pollTask = Task { await self.pollLoop() }
            return
        }

        resetConnectionState(preservingPrefetch: preservePrefetch)
        servicesError = nil
        if assumeConnected {
            connectionState = .connected
        } else {
            connectionState = .connecting
        }

        let primeResult = await primeConnection()
        switch primeResult {
        case .success:
            connectionState = .connected
            if !assumeConnected {
                hasConnectedOnce = true
            }
            seedInitialSnapshotIfNeeded()
            seedServicesIfNeeded()
            seedPublicIPIfNeeded()
            pollTask = Task { await self.pollLoop() }
            startHeartbeat()
            // Pre-warm fast+ops channels in parallel so first poll has no cold-start delay.
            Task { await self.sshClient.prewarmChannels(for: self.hostConfig) }
        case .failure(let error):
            connectionState = .error(message: displayErrorMessage(error))
            if !isManuallyDisconnected {
                // Determine if this is an error we should retry from (e.g. connection timeout)
                // or if it's terminal (e.g. wrong password).
                if let sshError = error as? SSHError {
                    switch sshError {
                    case .authenticationFailed, .hostKeyMismatch, .hostKeyNotTrusted:
                        break // Terminal/User intervention needed
                    default:
                        await reconnectWithBackoff()
                    }
                } else {
                    await reconnectWithBackoff()
                }
            }
        }
        if !distroDetectionAttempted {
            distroDetectionAttempted = true
            Task { await self.detectAndUpdateDistro() }
        }
    }

    func disconnect() {
        isManuallyDisconnected = true
        cancelAllTasks()
        resetLiveData()
        resetConnectionState()
        connectionState = .disconnected

        Task {
            await stopNetworkStreaming()
            await sshClient.disconnect(server: hostConfig)
        }
    }

    func retryConnection() async {
        cancelAllTasks()
        await connect()
    }

    private func resetConnectionState(preservingPrefetch: Bool = false) {
        consecutiveFailures = 0
        reconnectAttempt = 0
        isReconnecting = false
        latencyHistory = []
        connectionQuality = .unknown
        hasConnectedOnce = false
        if !preservingPrefetch {
            previousCPUSummary = nil
            previousNetDevRaw = nil
            previousDiskstatsRaw = nil
            lastFastPollDate = nil
            lastSlowPollDate = nil
            capabilities = nil
            capabilitiesReady = false
            capabilityDetectionError = nil
        }
    }

    private func primeConnection() async -> Result<Void, Error> {
        do {
            _ = try await sshClient.executeDirect(on: hostConfig, rawCommand: "echo ok", timeout: 12)
            Task {
                _ = try? await self.sshClient.execute(
                    on: self.hostConfig, rawCommand: "echo ok", timeout: 12, channel: .fast)
            }
            Task {
                _ = try? await self.sshClient.execute(
                    on: self.hostConfig, rawCommand: "echo ok", timeout: 12, channel: .ops)
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func seedInitialSnapshotIfNeeded() {
        guard seedTask == nil, lastUpdated == nil else { return }
        let config = hostConfig
        seedTask = Task { [weak self] in
            guard let self else { return }
            do {
                let fastStart = Date()
                let (snapshot, cpuSummary, tempReading, _, diskstatsRaw, netDevRaw) =
                    try await self.monitoringService.fetchFastPollDirect(
                        host: config,
                        previousCPUSummary: self.previousCPUSummary,
                        previousNetDevRaw: self.previousNetDevRaw
                    )
                await self.applyFastPollResult(
                    snapshot: snapshot,
                    cpuSummary: cpuSummary,
                    tempReading: tempReading,
                    diskstatsRaw: diskstatsRaw,
                    netDevRaw: netDevRaw,
                    fastStart: fastStart
                )
            } catch {
                // Best-effort; poll loop will retry.
            }
            await MainActor.run {
                self.seedTask = nil
            }
        }
    }

    private func seedServicesIfNeeded() {
        guard services.isEmpty else { return }
        let config = hostConfig
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.monitoringService.fetchServicesDirect(host: config)
                await MainActor.run {
                    self.services = result
                    self.servicesError = nil
                    self.lastServicesUpdated = Date()
                }
            } catch {
                await MainActor.run {
                    self.servicesError = error.localizedDescription
                    self.lastServicesUpdated = Date()
                }
            }
        }
    }

    private func seedPublicIPIfNeeded() {
        guard lastPublicIPUpdated == nil else { return }
        let config = hostConfig
        guard config.publicIPEnabled else {
            publicIP = nil
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let ip = try? await self.monitoringService.fetchPublicIPDirect(host: config)
            await MainActor.run {
                self.publicIP = ip
                self.lastPublicIPUpdated = Date()
            }
        }
    }

    private func cancelAllTasks() {
        pollTask?.cancel()
        pollTask = nil
        inFlightPollOnceTask?.cancel()
        inFlightPollOnceTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        servicesPollTask?.cancel()
        servicesPollTask = nil
        alertsPollTask?.cancel()
        alertsPollTask = nil
        dockerPollTask?.cancel()
        dockerPollTask = nil
        seedTask = nil
        if networkStreamTask != nil {
            Task { await self.stopNetworkStreaming() }
        }
    }

    // MARK: - Polling Loop

    // MARK: - Polling Loop

    private let minimumPollInterval: TimeInterval = 2.0

    private var configuredPollInterval: TimeInterval {
        let base = max(minimumPollInterval, TimeInterval(hostConfig.pollIntervalSeconds))
        // Back off when the connection is struggling: poor latency means the server is busy or
        // the link is congested — polling harder would make it worse.
        guard let latency = lastPingLatency, latency > 0.4 else { return base }
        let factor: TimeInterval = latency > 1.0 ? 2.0 : 1.5
        return min(base * factor, 8.0)
    }

    private func pollLoop() async {
        defer { pollTask = nil }
        while !Task.isCancelled && !isManuallyDisconnected {
            if isDemoMode {
                await pollDemoOnce()
            } else {
                do {
                    try await performPollOnce()
                    consecutiveFailures = 0
                    if connectionState != .connected {
                        connectionState = .connected
                    }
                    hasConnectedOnce = true

                    if !capabilitiesReady {
                        await refreshCapabilities()
                    }
                } catch {
                    if Task.isCancelled { return }
                    handlePollError(error)
                    if consecutiveFailures >= maxConsecutiveFailures {
                        await reconnectWithBackoff()
                        return
                    }
                }
            }

            let interval = configuredPollInterval
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
    }

    private func performPollOnce() async throws {
        if let task = inFlightPollOnceTask {
            try await task.value
            return
        }

        let task = Task { [weak self] in
            guard let self else { return }
            try await self.pollOnce()
        }
        inFlightPollOnceTask = task
        defer { inFlightPollOnceTask = nil }
        try await task.value
    }

    private func pollOnce() async throws {
        let fastStart = Date()
        let elapsed = fastStart.timeIntervalSince(lastFastPollDate ?? fastStart)
        let interval = elapsed > 0 ? elapsed : configuredPollInterval
        self.lastPollInterval = interval  // Set the property here

        // Always pull core metrics first so the Overview can paint ASAP.
        let fastRaw = try await monitoringService.fetchFastPollRaw(host: hostConfig)
        let res = await Task.detached(priority: .medium) {
            return await self.monitoringService.parseFastPoll(
                raw: fastRaw,
                host: self.hostConfig,
                previousCPUSummary: self.previousCPUSummary,
                previousNetDevRaw: self.previousNetDevRaw,
                interval: self.lastPollInterval
            )
        }.value
        await applyFastPollResult(
            snapshot: res.0,
            cpuSummary: res.1,
            tempReading: res.2,
            diskstatsRaw: res.4,
            netDevRaw: res.5,
            fastStart: fastStart
        )

        // Slow-changing metrics (mounts, addresses, interface speeds, thermal).
        if shouldRunSlowPoll(now: fastStart) {
            lastSlowPollDate = fastStart

            // Parse static poll in background so main thread isn't stalled.
            if let staticRaw = try? await monitoringService.fetchStaticPollRaw(host: hostConfig) {
                let parsed = await Task.detached(priority: .medium) { [staticRaw] in
                    Parsers.parseStaticPollSections(raw: staticRaw)
                }.value
                applyStaticPollEnrichment(parsed: parsed)
            }

            // Public IP uses a slow external HTTP call — fire-and-forget so it never
            // blocks the fast-metrics loop. It lands whenever curl finishes.
            if hostConfig.publicIPEnabled {
                let capturedConfig = hostConfig
                Task { [weak self] in
                    guard let self else { return }
                    let ip = try? await self.monitoringService.fetchPublicIP(host: capturedConfig)
                    self.publicIP = ip ?? self.publicIP
                    self.lastPublicIPUpdated = Date()
                }
            }
        }
    }

    private func applyStaticPollEnrichment(parsed: StaticPollResult) {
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
            overview = updated
        }

        let addrMap = parsed.addrMap
        let speedMap = parsed.speedMap
        let defaultRouteIface = parsed.defaultRouteIface

        if !addrMap.isEmpty || !speedMap.isEmpty || defaultRouteIface != nil {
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
                    isUp: iface.isUp,
                    isDefaultRoute: mergedDefaultRoute,
                    speed: mergedSpeed,
                    rxHistory: iface.rxHistory,
                    txHistory: iface.txHistory
                )
            }
        }

        if let temp = parsed.thermalTemp {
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
    }

    private func applyFastPollResult(
        snapshot: SystemSnapshot,
        cpuSummary: CPUSummary,
        tempReading: Double?,
        diskstatsRaw: String,
        netDevRaw: String,
        fastStart: Date
    ) async {
        previousCPUSummary = cpuSummary
        cpuHistory.append(cpuSummary.totalUsage)
        if cpuHistory.count > 360 { cpuHistory.removeFirst() }

        let interval = max(
            fastStart.timeIntervalSince(lastFastPollDate ?? fastStart),
            configuredPollInterval)
        let previousNetwork = network
        let previousDiskstats = previousDiskstatsRaw
        let computed = await Task.detached(priority: .userInitiated) {
            let updatedInterfaces = Self.rateAwareNetwork(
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
        guard !Task.isCancelled else { return }

        network = computed.0
        previousNetDevRaw = netDevRaw
        previousDiskstatsRaw = diskstatsRaw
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
            fullSnapshot, processesCount: processes.count, cpuTemp: temperatures.cpu?.currentCelsius
        )
        // fastPollCore omits [DF], so mounts come only from the static poll every ~60s.
        // Preserve the last known volumes so the storage section never flickers empty.
        if fullSnapshot.mounts.isEmpty {
            newOverview.volumes = overview.volumes
            newOverview.rootUsedBytes = overview.rootUsedBytes
            newOverview.rootTotalBytes = overview.rootTotalBytes
        }
        overview = newOverview
        persistMetricSnapshot(fullSnapshot: fullSnapshot, cpuUsage: cpuSummary.totalUsage)
        updateWidgetData()
        lastUpdated = fastStart
    }

    private func handlePollError(_ error: Error) {
        consecutiveFailures += 1
        if !hasConnectedOnce {
            if connectionState != .connecting {
                connectionState = .connecting
            }
            return
        }
        connectionState = .error(message: displayErrorMessage(error))
        appendSSHLog(
            SSHLogEntry(
                timestamp: Date(), direction: .error, command: "Poll Loop", content: "",
                duration: 0, error: error.localizedDescription))
    }

    private func displayErrorMessage(_ error: Error) -> String {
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
            case .authenticationFailed:
                return "Authentication failed. Tap to reconnect."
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

    // MARK: - Reconnection

    private func reconnectWithBackoff() async {
        guard !isManuallyDisconnected, reconnectTask == nil else { return }

        isReconnecting = true
        reconnectTask = Task {
            while !Task.isCancelled && !isManuallyDisconnected
                && reconnectAttempt < maxReconnectAttempts
            {
                reconnectAttempt += 1
                let delay = min(pow(2.0, Double(reconnectAttempt)), 60.0)
                connectionState = .error(message: "Reconnecting in \(Int(delay))s...")

                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if isManuallyDisconnected { break }

                connectionState = .connecting

                do {
                    await sshClient.disconnect(server: hostConfig)
                    // Test connection
                    _ = try await sshClient.executeDirect(
                        on: hostConfig, rawCommand: "echo ok", timeout: 10)
                    // Success
                    consecutiveFailures = 0
                    reconnectAttempt = 0
                    isReconnecting = false
                    connectionState = .connected
                    reconnectTask = nil

                    if pollTask == nil {
                        pollTask = Task { await self.pollLoop() }
                    }
                    return
                } catch {
                    // Retry
                }
            }

            isReconnecting = false
            reconnectTask = nil
            if !isManuallyDisconnected {
                connectionState = .error(message: "Connection lost. Tap to reconnect.")
            }
        }
    }

    // MARK: - Capabilities

    func refreshCapabilities() async {
        guard connectionState == .connected else { return }
        do {
            let caps = try await monitoringService.fetchCapabilities(host: hostConfig)
            capabilities = caps
            var updated = hostConfig
            updated.capabilities = caps
            updateServer(updated)
            capabilitiesReady = true
            capabilityDetectionError = nil
        } catch {
            capabilitiesReady = true
            capabilityDetectionError = error.localizedDescription
        }
    }

    // MARK: - Distro Detection

    private func detectAndUpdateDistro() async {
        do {
            let osRelease = try await sshClient.execute(
                on: hostConfig, command: .detectDistro, timeout: 5, channel: .ops)
            guard let detected = detectDistro(from: osRelease) else { return }
            if detected != hostConfig.distro {
                var updated = hostConfig
                updated.distro = detected
                updateServer(updated)
            }
        } catch {
            // Best-effort; keep existing distro if detection fails.
        }
    }

    private func detectDistro(from output: String) -> DistroFamily? {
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
            await refreshTopProcesses()
        case .network:
            await refreshMetricsNow()
        case .services:
            await refreshServices()
        case .alerts:
            await refreshAlertsNow()
            await refreshServices()
        case .docker:
            await refreshDockerNow()
        case .all:
            await refreshMetricsNow()
            await refreshTopProcesses()
            await refreshServices()
            await refreshAlertsNow()
        }
    }

    func refreshMetricsNow() async {
        guard connectionState == .connected else { return }
        do {
            try await performPollOnce()
            if hostConfig.publicIPEnabled, publicIP == nil {
                publicIP = try? await monitoringService.fetchPublicIP(host: hostConfig)
                lastPublicIPUpdated = Date()
            }
        } catch {
            if Task.isCancelled { return }
            handlePollError(error)
        }
    }

    func refreshTemperatures() async {

        guard connectionState == .connected else { return }

        do {

            temperatures = try await monitoringService.fetchTemperatures(host: hostConfig)

        } catch {

            // log error

        }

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
                fullSnapshot, processesCount: 0, cpuTemp: temps.cpu?.currentCelsius)
            let publicIP: String?
            if config.publicIPEnabled {
                publicIP = try? await monitoringService.fetchPublicIP(host: config)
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
        cpuHistory = [prefetch.cpuSummary.totalUsage]
        previousCPUSummary = prefetch.cpuSummary
        previousNetDevRaw = prefetch.netDevRaw
        previousDiskstatsRaw = prefetch.diskstatsRaw
        lastFastPollDate = prefetch.timestamp
        if hostConfig.publicIPEnabled {
            publicIP = prefetch.publicIP
            lastPublicIPUpdated = prefetch.timestamp
            if prefetch.publicIP != nil {
                lastSlowPollDate = prefetch.timestamp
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

    // MARK: - Demo Mode Implementation

    func enableDemoMode() {
        isDemoMode = true
        // Add demo server if not present
        if !servers.contains(where: { $0.id == Self.demoServerConfig.id }) {
            servers.append(Self.demoServerConfig)
            saveServers()
        }
        selectedServerID = Self.demoServerConfig.id
        Task { await connect(assumeConnected: true) }
    }

    func disableDemoMode(removeDemoServer: Bool = true) {
        guard isDemoMode else { return }
        isDemoMode = false
        let demoID = Self.demoServerConfig.id

        if selectedServerID == demoID {
            disconnect()
            selectedServerID = nil
        }

        if removeDemoServer {
            servers.removeAll { $0.id == demoID }
            alertHistoryByServerID.removeValue(forKey: demoID)
        }

        if selectedServerID == nil {
            selectedServerID = servers.first?.id
        }
        saveServers()
    }

    func resetAppData() {
        disconnect()
        cancelAllTasks()
        resetLiveData()
        resetConnectionState()
        connectionState = .disconnected
        isManuallyDisconnected = false
        isReconnecting = false
        reconnectAttempt = 0
        consecutiveFailures = 0
        latencyHistory = []
        lastPollInterval = minimumPollInterval
        lastJournalTimestamp = nil
        journalUseRoot = false
        logEvents = []
        sshLogs = []
        temperatures = SystemTemperatures()
        alertHistoryByServerID.removeAll()
        distroDetectionAttempted = false
        hasConnectedOnce = false
        capabilities = nil
        capabilitiesReady = false
        capabilityDetectionError = nil
        isDemoMode = false
        servers.removeAll()
        selectedServerID = nil

        KeychainHelper.deleteAll()
        MetricsStore.shared.resetAll()

        if let context = modelContext {
            let serverDescriptor = FetchDescriptor<ServerConfigRecord>()
            if let records = try? context.fetch(serverDescriptor) {
                for record in records {
                    context.delete(record)
                }
            }

            let hostDescriptor = FetchDescriptor<KnownHostKeyRecord>()
            if let records = try? context.fetch(hostDescriptor) {
                for record in records {
                    context.delete(record)
                }
            }

            try? context.save()
        }

        if let bundleID = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleID)
        }
        UserDefaults.standard.removeObject(forKey: userDefaultsServersKey)
        UserDefaults.standard.removeObject(forKey: userDefaultsAutoConnectKey)
        UserDefaults.standard.removeObject(forKey: userDefaultsFavoriteServersKey)
        UserDefaults.standard.removeObject(forKey: "hasCompletedOnboarding")
        UserDefaults.standard.removeObject(forKey: BuildGate.devUnlockKey)
        UserDefaults.standard.removeObject(forKey: "isDemoMode")
        UserDefaults.standard.synchronize()

        autoConnect = true
        favoriteServerIDs = []
        saveServers()
    }

    private func pollDemoOnce() async {
        let fastStart = Date()
        
        // Randomize CPU
        let totalUsage = Double.random(in: 15...35)
        var cores: [CPUCoreSample] = []
        for i in 0..<4 {
            let usage = Double.random(in: 10...40)
            cores.append(CPUCoreSample(id: i, user: usage, system: 5, idle: 100 - usage - 5, iowait: 0, totalUsage: usage + 5))
        }
        let cpuSummary = CPUSummary(
            totalUsage: totalUsage,
            perCore: cores,
            load1: Double.random(in: 0.5...1.5),
            load5: Double.random(in: 0.8...1.2),
            load15: Double.random(in: 0.9...1.1),
            uptimeSeconds: 86400 * 3 + 3600 * 5,
            rawTotals: [:]
        )
        
        // Randomize Memory
        let memTotal: Int64 = 8 * 1024 * 1024 * 1024
        let memUsed: Int64 = Int64(Double(memTotal) * Double.random(in: 0.4...0.6))
        let memInfo = MemoryInfo(
            totalBytes: memTotal,
            usedBytes: memUsed,
            freeBytes: memTotal - memUsed,
            availableBytes: memTotal - memUsed + 1024*1024*100,
            cachedBytes: 1024*1024*500,
            buffersBytes: 1024*1024*100,
            swapTotalBytes: 0,
            swapUsedBytes: 0
        )
        
        // Network
        let rx = Double.random(in: 1000...500000)
        let tx = Double.random(in: 1000...200000)
        let net = NetworkInterfaceSample(
            id: "eth0", name: "eth0", ipv4: "192.168.1.50", ipv6: nil,
            rxBytesPerSec: rx, txBytesPerSec: tx,
            rxTotalBytes: 1000000, txTotalBytes: 1000000,
            isUp: true, isDefaultRoute: true, speed: "1000"
        )
        
        // Disks
        let root = DiskMount(
            id: "/", device: "/dev/sda1", mountPoint: "/", fsType: "ext4",
            totalBytes: 256 * 1024 * 1024 * 1024,
            usedBytes: 120 * 1024 * 1024 * 1024
        )
        
        let snapshot = SystemSnapshot(
            cpu: cpuSummary,
            memory: memInfo,
            mounts: [root],
            disks: [],
            interfaces: [net]
        )
        
        await applyFastPollResult(
            snapshot: snapshot,
            cpuSummary: cpuSummary,
            tempReading: Double.random(in: 40...55),
            diskstatsRaw: "",
            netDevRaw: "",
            fastStart: fastStart
        )
        
        // Demo public IP
        if publicIP == nil {
            publicIP = "203.0.113.42"
            lastPublicIPUpdated = Date()
        }
        
        // Mock Services if empty
        if services.isEmpty {
            await MainActor.run {
                services = [
                    ServiceInfo(id: "ssh", name: "ssh", description: "OpenBSD Secure Shell server", loadState: "loaded", activeState: "active", subState: "running", state: .running),
                    ServiceInfo(id: "docker", name: "docker", description: "Docker Application Container Engine", loadState: "loaded", activeState: "active", subState: "running", state: .running),
                    ServiceInfo(id: "nginx", name: "nginx", description: "A high performance web server", loadState: "loaded", activeState: "active", subState: "running", state: .running),
                    ServiceInfo(id: "fail2ban", name: "fail2ban", description: "Fail2Ban Service", loadState: "loaded", activeState: "active", subState: "running", state: .running),
                    ServiceInfo(id: "postgresql", name: "postgresql", description: "PostgreSQL RDBMS", loadState: "loaded", activeState: "active", subState: "running", state: .running),
                    ServiceInfo(id: "cron", name: "cron", description: "Regular background program processing daemon", loadState: "loaded", activeState: "active", subState: "running", state: .running)
                ]
            }
        }
        
        // Mock Alerts if empty
        if alerts.isEmpty {
            alerts = [
                AlertItem(
                    id: UUID(),
                    title: "High memory usage",
                    serviceName: nil,
                    severity: .warning,
                    category: .memory,
                    timestamp: Date().addingTimeInterval(-300),
                    message: "Memory usage exceeded 80% threshold",
                    rawLog: "",
                    currentServiceState: .running,
                    firstSeen: Date().addingTimeInterval(-300),
                    lastSeen: Date().addingTimeInterval(-60),
                    occurrenceCount: 3,
                    relatedLogs: []
                ),
                AlertItem(
                    id: UUID(),
                    title: "SSH login attempt blocked",
                    serviceName: "fail2ban",
                    severity: .info,
                    category: .service,
                    timestamp: Date().addingTimeInterval(-1800),
                    message: "Banned IP 192.168.1.100 after 5 failed attempts",
                    rawLog: "",
                    currentServiceState: .running,
                    firstSeen: Date().addingTimeInterval(-1800),
                    lastSeen: Date().addingTimeInterval(-1800),
                    occurrenceCount: 1,
                    relatedLogs: []
                )
            ]
        }
    }

    // MARK: - Feature Polling

    // (Network, Services, Docker, etc.)

    func startServicesPolling() {
        guard servicesPollTask == nil else { return }
        servicesPollTask = Task {
            // Stagger 10s so services don't fire at same time as first metrics poll.
            try? await Task.sleep(nanoseconds: 10 * 1_000_000_000)
            while !Task.isCancelled && !isManuallyDisconnected {
                await refreshServices()
                try? await Task.sleep(
                    nanoseconds: UInt64(max(30, hostConfig.pollIntervalSeconds)) * 1_000_000_000)
            }
        }
    }

    func stopServicesPolling() {
        servicesPollTask?.cancel()
        servicesPollTask = nil
    }

    func startAlertsPolling() {
        guard alertsPollTask == nil else { return }
        alertsPollTask = Task {
            // Stagger 25s so alerts don't fire at same time as services (10s) or metrics.
            try? await Task.sleep(nanoseconds: 25 * 1_000_000_000)
            while !Task.isCancelled && !isManuallyDisconnected {
                await refreshAlertsNow()
                try? await Task.sleep(
                    nanoseconds: UInt64(max(60, hostConfig.pollIntervalSeconds * 2)) * 1_000_000_000
                )
            }
        }
    }

    func stopAlertsPolling() {
        alertsPollTask?.cancel()
        alertsPollTask = nil
    }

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
                let interval = max(10.0, self.configuredPollInterval * 2)
                try? await Task.sleep(for: .seconds(interval))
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

    func refreshAlertsNow() async {
        if isDemoMode { return }
        guard connectionState == .connected else { return }
        do {
            let now = Date()
            // Fetch fewer lines when Alerts tab isn't visible — reduces SSH payload + parse time.
            let lineCount = alertsExpanded ? 400 : 50
            let events = try await monitoringService.fetchRecentLogs(
                host: hostConfig,
                minutesBack: hostConfig.alertLookbackMinutes,
                lines: lineCount,
                useRoot: journalUseRoot
            )
            let serverID = hostConfig.id
            let servicesSnapshot = services
            let historySnapshot = alertHistoryByServerID[serverID] ?? [:]
            let lookbackMinutes = hostConfig.alertLookbackMinutes
            let retentionSeconds = alertRetentionSeconds
            let alertEngine = alertEngine

            let result = await Task.detached(priority: .userInitiated) {
                    var history = historySnapshot
                    let incomingAlerts = alertEngine.aggregateAlerts(
                        events: events,
                        services: servicesSnapshot,
                        lookbackMinutes: lookbackMinutes
                    )
                    var newKeys = Set<String>()

                    func serviceState(for name: String?) -> ServiceState {
                        guard let name,
                            let match = servicesSnapshot.first(where: { $0.name == name })
                        else { return .other("inactive") }
                        return match.state
                    }

                    for alert in incomingAlerts {
                        let key = Self.alertKey(for: alert)
                        newKeys.insert(key)
                        if var existing = history[key] {
                            existing.lastSeen = max(existing.lastSeen, alert.lastSeen)
                            existing.firstSeen = min(existing.firstSeen, alert.firstSeen)
                            existing.occurrenceCount = max(existing.occurrenceCount, alert.occurrenceCount)
                            existing.currentServiceState = alert.currentServiceState
                            existing.severity = Self.maxSeverity(existing.severity, alert.severity)
                            existing.timestamp = alert.timestamp
                            existing.message = alert.message
                            existing.title = alert.title
                            existing.rawLog = alert.rawLog
                            existing.relatedLogs = alert.relatedLogs
                            existing.category = alert.category
                            history[key] = existing
                        } else {
                            history[key] = alert
                        }
                    }

                    for (key, var alert) in history {
                        if let serviceName = alert.serviceName {
                            alert.currentServiceState = serviceState(for: serviceName)
                        } else if !newKeys.contains(key) {
                            alert.currentServiceState = .other("inactive")
                        }
                        history[key] = alert
                    }

                    let cutoff = now.addingTimeInterval(-retentionSeconds)
                    history = history.filter { _, alert in
                        if alert.isResolved {
                            return alert.lastSeen >= cutoff
                        }
                        return true
                    }

                    let sortedAlerts = history.values.sorted { $0.lastSeen > $1.lastSeen }
                    return AlertsAggregationResult(history: history, alerts: sortedAlerts)
            }.value

            alertHistoryByServerID[serverID] = result.history
            alerts = result.alerts
        } catch {
            // log error
        }
    }

    func enableJournalRoot(password: String) async -> Bool {
        if isDemoMode {
            journalUseRoot = true
            return true
        }
        // For passwordless sudo users, skip primeSudoTicket entirely
        if hostConfig.passwordlessSudo {
            journalUseRoot = true
            persistJournalUseRoot(true)
            return true
        }
        do {
            try await sshClient.primeSudoTicket(
                on: hostConfig, password: password, channel: .ops)
            await sshClient.cacheSudoPassword(for: hostConfig, password: password)
            journalUseRoot = true
            persistJournalUseRoot(true)
            return true
        } catch {
            // Ticket priming failed but mark as enabled anyway if sudo appears to work
            // (e.g. first call on a new channel). The caller will surface the error only
            // if we return false.
            return false
        }
    }

    func disableJournalRoot() {
        journalUseRoot = false
        persistJournalUseRoot(false)
    }

    private func persistJournalUseRoot(_ value: Bool) {
        var updated = hostConfig
        updated.journalUseRoot = value
        updateServer(updated)
    }

    func fetchServiceLogs(service: String) async -> [LogEvent] {
        if isDemoMode {
            return [
                LogEvent(
                    id: UUID(),
                    timestamp: Date(),
                    category: .system,
                    severity: .info,
                    message: "Started \(service) service",
                    sourceService: "system"
                ),
                LogEvent(
                    id: UUID(),
                    timestamp: Date().addingTimeInterval(-60),
                    category: .service,
                    severity: .info,
                    message: "Configuration loaded",
                    sourceService: service
                )
            ]
        }
        guard connectionState == .connected else { return [] }
        do {
            return try await monitoringService.fetchServiceLogs(
                host: hostConfig, service: service, lines: 50, useRoot: journalUseRoot)
        } catch {
            return []
        }
    }

    /// Get cached sudo password for the current session, or load from Keychain if saved
    func getSudoPassword() async -> String? {
        if isDemoMode { return "demo" }
        if hostConfig.passwordlessSudo { return "" }
        // First check session cache
        if let cached = await sshClient.getCachedSudoPassword(for: hostConfig) {
            return cached
        }
        // Try loading from Keychain if saved during onboarding
        if let keychainID = hostConfig.sudoKeychainID,
            let data = KeychainHelper.read(id: keychainID),
            let password = String(data: data, encoding: .utf8)
        {
            return password
        }
        return nil
    }

    func fetchServiceJournal(serviceName: String, lines: Int = 200) async throws -> [String] {
        if isDemoMode {
            return [
                "Oct 10 10:00:00 demo systemd[1]: Starting \(serviceName)...",
                "Oct 10 10:00:01 demo systemd[1]: Started \(serviceName).",
                "Oct 10 10:05:00 demo \(serviceName)[1234]: Processing incoming request...",
                "Oct 10 10:10:00 demo \(serviceName)[1234]: Request handled successfully."
            ]
        }
        guard connectionState == .connected else {
            throw NSError(
                domain: "Nodex",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Not connected to the server."]
            )
        }
        return try await monitoringService.fetchServiceJournal(
            host: hostConfig,
            serviceName: serviceName,
            lines: lines,
            useRoot: journalUseRoot
        )
    }

    func refreshServices() async {
        if isDemoMode { return }
        if connectionState == .disconnected || connectionState == .connecting {
            servicesError = nil
            return
        }
        servicesError = nil
        do {
            services = try await monitoringService.fetchServices(host: hostConfig)
            servicesError = nil
            lastServicesUpdated = Date()
            if case .error = connectionState {
                connectionState = .connected
            }
        } catch {
            servicesError = error.localizedDescription
            lastServicesUpdated = Date()
        }
    }

    func refreshTopProcesses() async {
        if isDemoMode {
            await MainActor.run {
                processes = [
                    ProcessInfo(id: 1, pid: 1, ppid: 0, user: "root", cpuPercent: 0.1, memPercent: 0.5, command: "systemd"),
                    ProcessInfo(id: 234, pid: 234, ppid: 1, user: "root", cpuPercent: 12.5, memPercent: 4.2, command: "python3 backend.py"),
                    ProcessInfo(id: 456, pid: 456, ppid: 1, user: "www-data", cpuPercent: 5.2, memPercent: 8.1, command: "nginx worker"),
                    ProcessInfo(id: 789, pid: 789, ppid: 1, user: "postgres", cpuPercent: 2.1, memPercent: 15.3, command: "postgres")
                ]
            }
            return
        }
        do {
            processes = try await monitoringService.fetchTopProcesses(host: hostConfig)
        } catch {
            // log error
        }
    }

    // MARK: - Actions (Service, Process, Power)

    func manageService(_ serviceName: String, action: ServiceAction, sudoPassword: String?) async
        -> QuickActionResult
    {
        if isDemoMode {
            try? await Task.sleep(nanoseconds: 500_000_000)
            triggerHaptic(.success)
            return .success("simulated success")
        }
        do {
            let command = action.command(for: serviceName)
            let shouldUseSudo = action.requiresSudo && (hostConfig.passwordlessSudo || sudoPassword?.isEmpty == false)
            let res: String
            if shouldUseSudo {
                try await sshClient.primeSudoTicket(
                    on: hostConfig, password: sudoPassword ?? "", channel: .ops)
                res = try await sshClient.executeWithSudo(
                    on: hostConfig, rawCommand: command, timeout: 30, channel: .ops)
            } else {
                res = try await sshClient.execute(
                    on: hostConfig, rawCommand: command, timeout: 30, channel: .ops)
            }
            if action.refreshesServices {
                Task { await refreshServices() }
            }
            triggerHaptic(.success)
            let trimmed = res.trimmingCharacters(in: .whitespacesAndNewlines)
            return .success(trimmed.isEmpty ? "Done" : trimmed)
        } catch {
            triggerHaptic(.error)
            return .failure(error.localizedDescription)
        }
    }

    func killProcess(pid: Int, signal: ProcessSignal = .term, sudoPassword: String?) async
        -> QuickActionResult
    {
        if isDemoMode {
             try? await Task.sleep(nanoseconds: 500_000_000)
             triggerHaptic(.success)
            // remove from list manually
             processes.removeAll { $0.pid == pid }
             return .success("Killed \(pid)")
        }
        do {
            let base = "kill \(signal.flag) \(pid)"
            let hasSudo = hostConfig.passwordlessSudo || (sudoPassword != nil && !sudoPassword!.isEmpty)
            if hasSudo {
                try await sshClient.primeSudoTicket(
                    on: hostConfig, password: sudoPassword ?? "", channel: .ops)
                _ = try await sshClient.executeWithSudo(
                    on: hostConfig, rawCommand: base, timeout: 15, channel: .ops)
            } else {
                _ = try await sshClient.execute(
                    on: hostConfig, rawCommand: base, timeout: 15, channel: .ops)
            }
            await refreshTopProcesses()
            triggerHaptic(.success)
            return .success("Killed \(pid)")
        } catch {
            triggerHaptic(.error)
            return .failure(error.localizedDescription)
        }
    }

    func serverPowerAction(_ action: ServerPowerAction, sudoPassword: String) async
        -> QuickActionResult
    {
        if isDemoMode {
            try? await Task.sleep(nanoseconds: 500_000_000)
            triggerHaptic(.success)
            return .success("\(action.displayName) initiated")
        }
        do {
            try await sshClient.primeSudoTicket(
                on: hostConfig, password: sudoPassword, channel: .ops)
            _ = try await sshClient.executeWithSudo(
                on: hostConfig, rawCommand: action.command, timeout: 15, channel: .ops)
            triggerHaptic(.success)
            if action == .reboot || action == .shutdown { disconnect() }
            return .success("\(action.displayName) initiated")
        } catch {
            if action == .reboot || action == .shutdown {
                disconnect()
                return .success("\(action.displayName) initiated (disconnected)")
            }
            triggerHaptic(.error)
            return .failure(error.localizedDescription)
        }
    }

    // MARK: - Helpers & Data Management

    nonisolated private static func rateAwareNetwork(
        from interfaces: [NetworkInterfaceSample],
        previous: [NetworkInterfaceSample]
    ) -> [NetworkInterfaceSample] {
        let maxNetworkHistorySamples = 240
        let previousByName = Dictionary(
            uniqueKeysWithValues: previous.map { ($0.name, $0) }
        )
        var updatedInterfaces: [NetworkInterfaceSample] = []
        // Simple rate calc: assume 1s interval roughly, or just push to history.
        // Real implementation would use timestamps. For UI sparklines, raw history is fine.

        for interface in interfaces {
            let previousSample = previousByName[interface.name]
            var rxHist = previousSample?.rxHistory ?? []
            var txHist = previousSample?.txHistory ?? []

            rxHist.append(interface.rxBytesPerSec)
            txHist.append(interface.txBytesPerSec)
            if rxHist.count > maxNetworkHistorySamples {
                rxHist.removeFirst(rxHist.count - maxNetworkHistorySamples)
            }
            if txHist.count > maxNetworkHistorySamples {
                txHist.removeFirst(txHist.count - maxNetworkHistorySamples)
            }

            let sample = NetworkInterfaceSample(
                id: interface.id,
                name: interface.name,
                ipv4: interface.ipv4Address,
                ipv6: interface.ipv6Address,
                rxBytesPerSec: interface.rxBytesPerSec,
                txBytesPerSec: interface.txBytesPerSec,
                rxTotalBytes: interface.rxTotalBytes,
                txTotalBytes: interface.txTotalBytes,
                isUp: interface.isUp,
                isDefaultRoute: interface.isDefaultRoute,
                speed: interface.speed,
                rxHistory: rxHist,
                txHistory: txHist
            )
            updatedInterfaces.append(sample)
        }
        return updatedInterfaces
    }

    func addServer(_ server: HostConfig) {
        if isDemoMode && server.id != Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return
        }
        if !servers.contains(where: { $0.id == server.id }) {
            servers.append(server)
            saveServers()
            selectServer(server.id)
        }
    }

    func selectServer(_ id: UUID) {
        if isDemoMode && id != Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return
        }
        if selectedServerID != id {
            disconnect()
            selectedServerID = id
            saveServers()
        }
    }

    func switchServerAndReconnect(_ id: UUID) async {
        guard selectedServerID != id else {
            if connectionState != .connected {
                await connect()
            }
            return
        }
        selectServer(id)
        await connect()
    }

    func updateServer(_ server: HostConfig) {
        if let idx = servers.firstIndex(where: { $0.id == server.id }) {
            let previous = servers[idx]
            servers[idx] = server
            if server.id == selectedServerID, previous.publicIPEnabled != server.publicIPEnabled {
                publicIP = nil
                lastPublicIPUpdated = nil
                lastSlowPollDate = nil
            }
            saveServers()
        }
    }

    func deleteServer(_ id: UUID) {
        if isDemoMode && id == Self.demoServerConfig.id {
            triggerHaptic(.warning)
            return
        }
        if let server = servers.first(where: { $0.id == id }) {
            // Cleanup Keychain
            switch server.authMethod {
            case .password(let kid), .keyData(let kid):
                KeychainHelper.delete(id: kid)
            default: break
            }
            if let sudoID = server.sudoKeychainID {
                KeychainHelper.delete(id: sudoID)
            }
            // Disconnect if active
            if selectedServerID == id {
                disconnect()
                selectedServerID = nil
            }
        }
        servers.removeAll { $0.id == id }
        alertHistoryByServerID.removeValue(forKey: id)
        favoriteServerIDs.remove(id)
        saveFavoriteServers()
        if selectedServerID == nil {
            selectedServerID = servers.first?.id
        }
        saveServers()
    }

    private func saveServers() {
        guard let context = modelContext else {
            // Fallback to UserDefaults if context not available
            if let data = try? JSONEncoder().encode(servers) {
                UserDefaults.standard.set(data, forKey: userDefaultsServersKey)
            }
            return
        }

        // Delete existing records
        let descriptor = FetchDescriptor<ServerConfigRecord>()
        if let existing = try? context.fetch(descriptor) {
            for record in existing {
                context.delete(record)
            }
        }

        // Insert current servers
        for server in servers {
            let record = ServerConfigRecord(from: server)
            context.insert(record)
        }

        try? context.save()
    }

    private func loadServers() {
        if let context = modelContext {
            let descriptor = FetchDescriptor<ServerConfigRecord>(
                sortBy: [SortDescriptor(\.createdAt)]
            )

            if let records = try? context.fetch(descriptor) {
                servers = records.map { $0.toHostConfig() }
            }
        } else {
            // Fallback to UserDefaults if context not available
            if let data = UserDefaults.standard.data(forKey: userDefaultsServersKey),
                let decoded = try? JSONDecoder().decode([HostConfig].self, from: data)
            {
                servers = decoded
            }
        }

        normalizeKeychainIDsIfNeeded()
        let validIDs = Set(servers.map(\.id))
        let prunedFavorites = favoriteServerIDs.intersection(validIDs)
        if prunedFavorites != favoriteServerIDs {
            favoriteServerIDs = prunedFavorites
            saveFavoriteServers()
        }
    }

    /// Called from the app entry point to inject the SwiftData context
    func setModelContext(_ context: ModelContext) {
        self.modelContext = context
        loadServers()
        if isDemoMode && !servers.contains(where: { $0.id == Self.demoServerConfig.id }) {
            isDemoMode = false
        }
        if selectedServerID == nil {
            selectedServerID = servers.first?.id
        }
    }

    private func normalizeKeychainIDsIfNeeded() {
        guard !servers.isEmpty else { return }
        var updatedServers: [HostConfig] = []
        var didChange = false

        for server in servers {
            var updated = server
            let targetAuthID = KeychainID.auth(for: server.id)
            switch server.authMethod {
            case .password(let id):
                if migrateKeychainData(from: id, to: targetAuthID) {
                    updated.authMethod = .password(keychainID: targetAuthID)
                    didChange = true
                }
            case .keyData(let id):
                if migrateKeychainData(from: id, to: targetAuthID) {
                    updated.authMethod = .keyData(keychainID: targetAuthID)
                    didChange = true
                }
            case .keyFile, .none:
                break
            }

            if let sudoID = server.sudoKeychainID {
                let targetSudoID = KeychainID.sudo(for: server.id)
                if migrateKeychainData(from: sudoID, to: targetSudoID) {
                    updated.sudoKeychainID = targetSudoID
                    didChange = true
                }
            }

            updatedServers.append(updated)
        }

        if didChange {
            servers = updatedServers
            saveServers()
        }
    }

    private func migrateKeychainData(from oldID: String, to newID: String) -> Bool {
        guard oldID != newID else { return false }
        guard let data = KeychainHelper.read(id: oldID) else { return false }
        do {
            try KeychainHelper.save(id: newID, data: data)
            KeychainHelper.delete(id: oldID)
            return true
        } catch {
            return false
        }
    }

    private func saveAutoConnect() {
        UserDefaults.standard.set(autoConnect, forKey: userDefaultsAutoConnectKey)
    }

    func isFavoriteServer(_ id: UUID) -> Bool {
        favoriteServerIDs.contains(id)
    }

    func toggleFavoriteServer(_ id: UUID) {
        if favoriteServerIDs.contains(id) {
            favoriteServerIDs.remove(id)
        } else {
            favoriteServerIDs.insert(id)
        }
        saveFavoriteServers()
    }

    var serversSortedForSwitcher: [HostConfig] {
        servers.sorted { lhs, rhs in
            let leftFavorite = favoriteServerIDs.contains(lhs.id)
            let rightFavorite = favoriteServerIDs.contains(rhs.id)
            if leftFavorite != rightFavorite {
                return leftFavorite && !rightFavorite
            }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    private func saveFavoriteServers() {
        if let data = try? JSONEncoder().encode(Array(favoriteServerIDs)) {
            UserDefaults.standard.set(data, forKey: userDefaultsFavoriteServersKey)
        }
    }

    private func loadFavoriteServers() {
        guard let data = UserDefaults.standard.data(forKey: userDefaultsFavoriteServersKey),
            let decoded = try? JSONDecoder().decode([UUID].self, from: data)
        else {
            favoriteServerIDs = []
            return
        }
        favoriteServerIDs = Set(decoded)
    }

    private func loadAutoConnect() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: userDefaultsAutoConnectKey) == nil {
            autoConnect = true
            defaults.set(true, forKey: userDefaultsAutoConnectKey)
        } else {
            autoConnect = defaults.bool(forKey: userDefaultsAutoConnectKey)
        }
    }

    private func shouldRunSlowPoll(now: Date) -> Bool {
        guard let last = lastSlowPollDate else { return true }
        return now.timeIntervalSince(last) >= 60
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task {
            while !Task.isCancelled && !isManuallyDisconnected {
                // TCP keepalive handles OS-level probing; this just measures round-trip latency.
                try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                if connectionState == .connected {
                    let start = Date()
                    do {
                        _ = try await sshClient.execute(
                            on: hostConfig, rawCommand: "echo ok", timeout: 10, channel: .ops)
                        let latency = Date().timeIntervalSince(start)
                        updateConnectionQuality(latency: latency)
                    } catch {
                        // Heartbeat failed — connection quality tracking paused
                    }
                }
            }
        }
    }

    private func updateConnectionQuality(latency: TimeInterval) {
        lastPingLatency = latency
        latencyHistory.append(latency)
        if latencyHistory.count > 10 { latencyHistory.removeFirst() }
        let avg = latencyHistory.reduce(0, +) / Double(latencyHistory.count)
        connectionQuality =
            avg < 0.2 ? .excellent : (avg < 0.5 ? .good : (avg < 1.0 ? .fair : .poor))
    }

    private func persistMetricSnapshot(fullSnapshot: SystemSnapshot, cpuUsage: Double) {
        guard !isDemoMode else { return }

        let memPercent =
            fullSnapshot.memory.totalBytes > 0
            ? (Double(fullSnapshot.memory.usedBytes) / Double(fullSnapshot.memory.totalBytes)) * 100
            : 0
        let rootVolume = fullSnapshot.mounts.first(where: { $0.mountPoint == "/" })
        let diskPercent =
            rootVolume.map {
                $0.totalBytes > 0 ? (Double($0.usedBytes) / Double($0.totalBytes)) * 100 : 0
            } ?? 0
        let totalRx = fullSnapshot.interfaces.reduce(Int64(0)) { partial, iface in
            partial + iface.rxTotalBytes
        }
        let totalTx = fullSnapshot.interfaces.reduce(Int64(0)) { partial, iface in
            partial + iface.txTotalBytes
        }

        metricsStore.addRecord(
            serverId: hostConfig.id,
            cpu: cpuUsage,
            memory: memPercent,
            disk: diskPercent,
            temperature: temperatures.cpu?.currentCelsius,
            networkRx: totalRx,
            networkTx: totalTx
        )
    }

    private func updateWidgetData() {
        // Implement widget sharing if needed
    }

    private func appendSSHLog(_ entry: SSHLogEntry) {
        sshLogs.append(entry)
        if sshLogs.count > maxSSHLogEntries { sshLogs.removeFirst() }
    }

    nonisolated private static func alertKey(for alert: AlertItem) -> String {
        let service = alert.serviceName ?? "system"
        return "\(service)|\(alert.category.rawValue)|\(alert.message)"
    }

    nonisolated private static func maxSeverity(_ lhs: AlertSeverity, _ rhs: AlertSeverity) -> AlertSeverity {
        let rank: (AlertSeverity) -> Int = { severity in
            switch severity {
            case .info: return 0
            case .warning: return 1
            case .critical: return 2
            }
        }
        return rank(lhs) >= rank(rhs) ? lhs : rhs
    }

    private func serviceState(for name: String) -> ServiceState {
        if let match = services.first(where: { $0.name == name }) {
            return match.state
        }
        return .other("inactive")
    }

    private func resetLiveData() {
        overview = AppViewModel.makeEmptyOverview()
        network = []
        services = []
        alerts = []
        processes = []
        publicIP = nil
        lastUpdated = nil
        lastServicesUpdated = nil
        lastPublicIPUpdated = nil
        cpuHistory = []
        dockerContainers = []
        dockerStats = [:]
        dockerError = nil
    }

    func stopNetworkStreaming() async {
        networkStreamTask?.cancel()
        networkStreamTask = nil
        networkStreamToken = UUID()
        isNetworkStreaming = false
        await networkMonitor.stopMonitoring()
    }

    func startNetworkStreaming() {
        guard connectionState == .connected else { return }
        networkStreamTask?.cancel()
        let token = UUID()
        networkStreamToken = token
        isNetworkStreaming = true
        networkStreamTask = Task { [weak self] in
            guard let self else { return }
            await networkMonitor.startMonitoring(host: hostConfig)
            defer {
                Task { @MainActor in
                    guard self.networkStreamToken == token else { return }
                    self.isNetworkStreaming = false
                    self.networkStreamTask = nil
                }
            }

            for await rates in await networkMonitor.updates() {
                guard !Task.isCancelled else { break }

                // Re-map the network array to apply updates
                self.network = self.network.map { sample in
                    guard let rate = rates[sample.name] else { return sample }
                    return NetworkInterfaceSample(
                        id: sample.id,
                        name: sample.name,
                        ipv4: sample.ipv4,
                        ipv6: sample.ipv6,
                        rxBytesPerSec: Double(rate.rx),
                        txBytesPerSec: Double(rate.tx),
                        rxTotalBytes: sample.rxTotalBytes,
                        txTotalBytes: sample.txTotalBytes,
                        isUp: sample.isUp,
                        isDefaultRoute: sample.isDefaultRoute,
                        speed: sample.speed,
                        rxHistory: sample.rxHistory,
                        txHistory: sample.txHistory
                    )
                }
            }
        }
    }

    private static func makeEmptyOverview() -> OverviewMetrics {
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
            processCount: 0,
            uptimeSeconds: 0
        )
    }

    static func createDefaultServer() -> HostConfig {
        HostConfig(
            id: UUID(),
            displayName: "Demo Server",
            hostname: "192.168.1.100",
            port: 22,
            username: "root",
            authMethod: .none,
            pollIntervalSeconds: 10,
            alertLookbackMinutes: 60
        )
    }

    private func overviewFromSnapshot(
        _ snapshot: SystemSnapshot, processesCount: Int, cpuTemp: Double?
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
            processCount: processesCount,
            uptimeSeconds: Int64(snapshot.cpu.uptimeSeconds)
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
