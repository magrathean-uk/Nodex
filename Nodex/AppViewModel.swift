import Combine
import Foundation
import SwiftUI

@MainActor
final class AppViewModel: ObservableObject {
    // MARK: - Services
    private let sshClient: SSHClient
    private let monitoringService: MonitoringService
    private let dockerService: DockerService
    private let alertEngine = AlertEngine()
    
    // MARK: - Published State
    @Published var connectionState: ConnectionState = .disconnected
    @Published var servers: [HostConfig] = []
    @Published var selectedServerID: UUID?
    @Published var overview: OverviewMetrics
    @Published var network: [NetworkInterfaceSample] = []
    @Published var services: [ServiceInfo] = []
    @Published var alerts: [AlertItem] = []
    @Published var processes: [ProcessInfo] = []
    @Published var logEvents: [LogEvent] = []
    @Published var sshLogs: [SSHLogEntry] = []
    @Published var lastUpdated: Date?
    @Published var publicIP: String?
    @Published var cpuHistory: [Double] = []
    @Published var servicesError: String?
    @Published var autoConnect: Bool = true {
        didSet { saveAutoConnect() }
    }
    @Published var capabilities: ServerCapabilities?
    @Published var capabilitiesReady: Bool = false
    @Published var capabilityDetectionError: String?
    @Published var connectionQuality: ConnectionQuality = .unknown
    @Published var lastPingLatency: TimeInterval?
    @Published var isReconnecting: Bool = false
    @Published var reconnectAttempt: Int = 0
    @Published var temperatures: SystemTemperatures = SystemTemperatures()
    @Published var smartHealth: [SmartDeviceHealth] = []
    @Published var dockerContainers: [DockerContainer] = []
    @Published var dockerImages: [DockerImage] = []
    @Published var dockerPermissionDenied: Bool = false

    // MARK: - Internal State
    private var pollTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var servicesPollTask: Task<Void, Never>?
    private var alertsPollTask: Task<Void, Never>?
    
    private var consecutiveFailures = 0
    private let maxConsecutiveFailures = 5
    private let maxReconnectAttempts = 10
    private let maxSSHLogEntries = 500
    private let userDefaultsServersKey = "com.nodex.servers"
    private let userDefaultsAutoConnectKey = "com.nodex.autoconnect"
    
    private var isManuallyDisconnected = false
    private var distroDetectionAttempted = false
    
    // Polling State Helpers
    private var previousCPUSummary: CPUSummary?
    private var previousNetDevRaw: String?
    private var previousDiskstatsRaw: String?
    private var lastFastPollDate: Date?
    private var lastSlowPollDate: Date?
    private var lastJournalTimestamp: Date?
    private var latencyHistory: [TimeInterval] = []
    private let maxLatencyHistory = 10
    
    // MARK: - Initialization
    
    init() {
        self.sshClient = SSHClient.shared
        self.monitoringService = MonitoringService(sshClient: self.sshClient)
        self.dockerService = DockerService(sshClient: self.sshClient)
        self.overview = AppViewModel.makeEmptyOverview()
        
        loadServers()
        loadAutoConnect()
        
        if selectedServerID == nil {
            selectedServerID = servers.first?.id
        }
    }
    
    func loadData() {
        // Called on view appear if needed
    }
    
    var hostConfig: HostConfig {
        get {
            guard let id = selectedServerID, let server = servers.first(where: { $0.id == id }) else {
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
    
    // MARK: - Connection Management
    
    func connect() async {
        isManuallyDisconnected = false
        guard pollTask == nil else { return }
        
        resetConnectionState()
        connectionState = .connecting
        
        pollTask = Task { await self.pollLoop() }
        startHeartbeat()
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
            await sshClient.disconnect(server: hostConfig)
        }
    }
    
    func retryConnection() async {
        cancelAllTasks()
        await connect()
    }
    
    private func resetConnectionState() {
        consecutiveFailures = 0
        reconnectAttempt = 0
        isReconnecting = false
        previousCPUSummary = nil
        previousNetDevRaw = nil
        previousDiskstatsRaw = nil
        lastFastPollDate = nil
        lastSlowPollDate = nil
        latencyHistory = []
        connectionQuality = .unknown
        capabilities = nil
        capabilitiesReady = false
        capabilityDetectionError = nil
    }
    
    private func cancelAllTasks() {
        pollTask?.cancel()
        pollTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        servicesPollTask?.cancel()
        servicesPollTask = nil
        alertsPollTask?.cancel()
        alertsPollTask = nil
    }
    
    // MARK: - Polling Loop
    
    private func pollLoop() async {
        while !Task.isCancelled && !isManuallyDisconnected {
            do {
                try await pollOnce()
                consecutiveFailures = 0
                connectionState = .connected
                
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
            
            try? await Task.sleep(nanoseconds: UInt64(max(1, hostConfig.pollIntervalSeconds)) * 1_000_000_000)
        }
    }
    
    private func pollOnce() async throws {
        let fastStart = Date()
        
        // Use MonitoringService
        let (snapshot, cpuSummary, tempReading, _, diskstatsRaw, netDevRaw) = try await monitoringService.fetchFastPoll(
            host: hostConfig,
            previousCPUSummary: previousCPUSummary,
            previousNetDevRaw: previousNetDevRaw
        )
        
        // Update history
        previousCPUSummary = cpuSummary
        cpuHistory.append(cpuSummary.totalUsage)
        if cpuHistory.count > 360 { cpuHistory.removeFirst() }
        
        // Network Logic
        let updatedInterfaces = rateAwareNetwork(from: snapshot.interfaces)
        network = updatedInterfaces
        previousNetDevRaw = netDevRaw
        
        // Disk I/O Logic (Stateful diffing)
        let interval = max(fastStart.timeIntervalSince(lastFastPollDate ?? fastStart), Double(hostConfig.pollIntervalSeconds))
        let currentDiskstats = Parsers.parseDiskstats(
            currentRaw: diskstatsRaw,
            previousRaw: previousDiskstatsRaw,
            intervalSeconds: interval
        )
        previousDiskstatsRaw = diskstatsRaw
        lastFastPollDate = fastStart
        
        // Temperatures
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
        
        // Final Snapshot
        let fullSnapshot = SystemSnapshot(
            cpu: snapshot.cpu,
            memory: snapshot.memory,
            mounts: snapshot.mounts,
            disks: currentDiskstats,
            interfaces: updatedInterfaces
        )
        
        overview = overviewFromSnapshot(fullSnapshot, processesCount: processes.count, cpuTemp: temperatures.cpu?.currentCelsius)
        
        // Notifications
        checkMetricThresholds(snapshot: fullSnapshot, cpuUsage: cpuSummary.totalUsage)
        
        // Update Widget
        updateWidgetData()
        
        // Slow Poll (Public IP)
        if shouldRunSlowPoll(now: fastStart) {
            if let ip = try? await monitoringService.fetchPublicIP(host: hostConfig) {
                publicIP = ip
            }
            lastSlowPollDate = fastStart
        }
        
        lastUpdated = Date()
    }
    
    private func handlePollError(_ error: Error) {
        consecutiveFailures += 1
        connectionState = .error(message: error.localizedDescription)
        appendSSHLog(SSHLogEntry(timestamp: Date(), direction: .error, command: "Poll Loop", content: "", duration: 0, error: error.localizedDescription))
    }
    
    // MARK: - Reconnection
    
    private func reconnectWithBackoff() async {
        guard !isManuallyDisconnected, reconnectTask == nil else { return }
        
        isReconnecting = true
        reconnectTask = Task {
            while !Task.isCancelled && !isManuallyDisconnected && reconnectAttempt < maxReconnectAttempts {
                reconnectAttempt += 1
                let delay = min(pow(2.0, Double(reconnectAttempt)), 60.0)
                connectionState = .error(message: "Reconnecting in \(Int(delay))s...")
                
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if isManuallyDisconnected { break }
                
                connectionState = .connecting
                
                do {
                    // Test connection
                    _ = try await sshClient.execute(on: hostConfig, rawCommand: "echo ok", timeout: 10)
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
            let osRelease = try await sshClient.execute(on: hostConfig, command: .detectDistro, timeout: 5)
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
            if id.contains("debian") || id.contains("ubuntu") || id.contains("pop") || id.contains("mint") || id.contains("elementary") { return .debian }
            if id.contains("almalinux") || id.contains("rocky") || id.contains("centos") || id.contains("rhel") { return .rhel }
            if id.contains("fedora") { return .fedora }
            if id.contains("opensuse") { return .opensuse }
            if id.contains("suse") || id.contains("sled") { return .suse }
            if id.contains("manjaro") || id.contains("arch") { return .arch }
        }
        
        let lower = output.lowercased()
        if lower.contains("debian") || lower.contains("ubuntu") || lower.contains("pop") || lower.contains("mint") || lower.contains("elementary") { return .debian }
        if lower.contains("almalinux") || lower.contains("rocky") || lower.contains("centos") { return .rhel }
        if lower.contains("fedora") { return .fedora }
        if lower.contains("rhel") || lower.contains("red hat") { return .rhel }
        if lower.contains("opensuse") { return .opensuse }
        if lower.contains("suse") || lower.contains("sled") { return .suse }
        if lower.contains("manjaro") || lower.contains("arch") { return .arch }
        
        return nil
    }
    
        // MARK: - Ad-hoc Refresh
    
        
    
        func refreshTemperatures() async {
    
            guard connectionState == .connected else { return }
    
            do {
    
                temperatures = try await monitoringService.fetchTemperatures(host: hostConfig)
    
            } catch {
    
                // log error
    
            }
    
        }
    
        
    
        func refreshSmartHealth(sudoPassword: String) async {
    
            guard connectionState == .connected else { return }
    
            guard capabilities?.hasSmart == true else { return }
    
            do {
    
                smartHealth = try await monitoringService.fetchSmartHealth(host: hostConfig, sudoPassword: sudoPassword)
    
            } catch {
    
                // log error
    
            }
    
        }
    
    
    
        // MARK: - Feature Polling
    
    // (Network, Services, Docker, etc.)
    
    func startServicesPolling() {
        guard servicesPollTask == nil else { return }
        servicesPollTask = Task {
            while !Task.isCancelled && !isManuallyDisconnected {
                await refreshServices()
                try? await Task.sleep(nanoseconds: UInt64(max(30, hostConfig.pollIntervalSeconds)) * 1_000_000_000)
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
            while !Task.isCancelled && !isManuallyDisconnected {
                await refreshAlertsNow()
                try? await Task.sleep(nanoseconds: UInt64(max(60, hostConfig.pollIntervalSeconds * 2)) * 1_000_000_000)
            }
        }
    }
    
    func stopAlertsPolling() {
        alertsPollTask?.cancel()
        alertsPollTask = nil
    }
    
    func refreshAlertsNow() async {
        guard connectionState == .connected else { return }
        do {
            let events = try await monitoringService.fetchRecentLogs(host: hostConfig, minutesBack: hostConfig.alertLookbackMinutes)
            let newAlerts = alertEngine.aggregateAlerts(
                events: events,
                services: services,
                lookbackMinutes: hostConfig.alertLookbackMinutes
            )
            self.logEvents = events
            self.alerts = newAlerts
        } catch {
            // log error
        }
    }
    
    func refreshServices() async {
        do {
            services = try await monitoringService.fetchServices(host: hostConfig)
            servicesError = nil
        } catch {
            servicesError = error.localizedDescription
        }
    }
    
    func refreshTopProcesses() async {
        do {
            processes = try await monitoringService.fetchTopProcesses(host: hostConfig)
        } catch {
            // log error
        }
    }
    
    func refreshDockerContainers(sudoPassword: String? = nil) async {
        do {
            let containers: [DockerContainer]
            let denied: Bool
            
            if let password = sudoPassword, !password.isEmpty {
                (containers, denied) = try await dockerService.fetchContainersWithSudo(host: hostConfig, sudoPassword: password)
            } else {
                (containers, denied) = try await dockerService.fetchContainers(host: hostConfig)
            }
            
            dockerContainers = containers
            dockerPermissionDenied = denied
        } catch {
            // log error
        }
    }
    
    func refreshDockerImages() async {
        do {
            dockerImages = try await dockerService.fetchImages(host: hostConfig)
        } catch {
            // log error
        }
    }
    
    func manageDockerContainer(_ containerId: String, action: DockerContainerAction) async -> QuickActionResult {
        do {
            let result = try await dockerService.performAction(action, containerId: containerId, host: hostConfig)
            await refreshDockerContainers()
            HapticManager.success()
            return .success(result.isEmpty ? "Success" : result)
        } catch {
            HapticManager.error()
            return .failure(error.localizedDescription)
        }
    }
    
    // MARK: - Actions (Service, Process, Power)
    
    func manageService(_ serviceName: String, action: ServiceAction, sudoPassword: String?) async -> QuickActionResult {
        let cmd = sudoPassword != nil ? "printf '%s\n' \"\(sudoPassword!)\" | sudo -S systemctl \(action.rawValue) \(serviceName)" : "systemctl \(action.rawValue) \(serviceName)"
        do {
            let res = try await sshClient.execute(on: hostConfig, rawCommand: cmd, timeout: 30)
            await refreshServices()
            HapticManager.success()
            return .success(res.isEmpty ? "Done" : res)
        } catch {
            HapticManager.error()
            return .failure(error.localizedDescription)
        }
    }
    
    func killProcess(pid: Int, signal: ProcessSignal = .term, sudoPassword: String?) async -> QuickActionResult {
        let cmd = sudoPassword != nil ? "printf '%s\n' \"\(sudoPassword!)\" | sudo -S kill \(signal.flag) \(pid)" : "kill \(signal.flag) \(pid)"
        do {
            _ = try await sshClient.execute(on: hostConfig, rawCommand: cmd, timeout: 15)
            await refreshTopProcesses()
            HapticManager.success()
            return .success("Killed \(pid)")
        } catch {
            HapticManager.error()
            return .failure(error.localizedDescription)
        }
    }
    
    func serverPowerAction(_ action: ServerPowerAction, sudoPassword: String) async -> QuickActionResult {
        let cmd = "printf '%s\n' \"\(sudoPassword)\" | sudo -S \(action.command)"
        do {
            _ = try await sshClient.execute(on: hostConfig, rawCommand: cmd, timeout: 15)
            HapticManager.success()
            if action == .reboot || action == .shutdown { disconnect() }
            return .success("\(action.displayName) initiated")
        } catch {
            if action == .reboot || action == .shutdown {
                disconnect()
                return .success("\(action.displayName) initiated (disconnected)")
            }
            HapticManager.error()
            return .failure(error.localizedDescription)
        }
    }
    
    // MARK: - Helpers & Data Management
    
    private func rateAwareNetwork(from interfaces: [NetworkInterfaceSample]) -> [NetworkInterfaceSample] {
        var updatedInterfaces: [NetworkInterfaceSample] = []
        // Simple rate calc: assume 1s interval roughly, or just push to history
        // Real implementation would use timestamps. For UI sparklines, raw history is fine.
        
        for var interface in interfaces {
            let previous = network.first(where: { $0.name == interface.name })
            var rxHist = previous?.rxHistory ?? []
            var txHist = previous?.txHistory ?? []
            
            rxHist.append(interface.rxBytesPerSec)
            txHist.append(interface.txBytesPerSec)
            
            if rxHist.count > 60 { rxHist.removeFirst() }
            if txHist.count > 60 { txHist.removeFirst() }
            
            interface.rxHistory = rxHist
            interface.txHistory = txHist
            updatedInterfaces.append(interface)
        }
        return updatedInterfaces
    }
    
    func addServer(_ server: HostConfig) {
        if !servers.contains(where: { $0.id == server.id }) {
            servers.append(server)
            saveServers()
            selectServer(server.id)
        }
    }
    
    func selectServer(_ id: UUID) {
        if selectedServerID != id {
            disconnect()
            selectedServerID = id
            saveServers()
        }
    }
    
    func updateServer(_ server: HostConfig) {
        if let idx = servers.firstIndex(where: { $0.id == server.id }) {
            servers[idx] = server
            saveServers()
        }
    }
    
    func deleteServer(_ id: UUID) {
        if let server = servers.first(where: { $0.id == id }) {
            // Cleanup Keychain
            switch server.authMethod {
            case .password(let kid), .keyData(let kid):
                KeychainHelper.delete(id: kid)
            default: break
            }
            // Disconnect if active
            if selectedServerID == id {
                disconnect()
                selectedServerID = nil
            }
        }
        servers.removeAll { $0.id == id }
        if selectedServerID == nil {
            selectedServerID = servers.first?.id
        }
        saveServers()
    }
    
    private func saveServers() {
        if let data = try? JSONEncoder().encode(servers) {
            UserDefaults.standard.set(data, forKey: userDefaultsServersKey)
        }
    }
    
    private func loadServers() {
        if let data = UserDefaults.standard.data(forKey: userDefaultsServersKey),
           let decoded = try? JSONDecoder().decode([HostConfig].self, from: data) {
            servers = decoded
        }
    }
    
    private func saveAutoConnect() {
        UserDefaults.standard.set(autoConnect, forKey: userDefaultsAutoConnectKey)
    }
    
    private func loadAutoConnect() {
        autoConnect = UserDefaults.standard.bool(forKey: userDefaultsAutoConnectKey)
    }
    
    private func shouldRunSlowPoll(now: Date) -> Bool {
        guard let last = lastSlowPollDate else { return true }
        return now.timeIntervalSince(last) >= 60
    }
    
    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task {
            while !Task.isCancelled && !isManuallyDisconnected {
                try? await Task.sleep(nanoseconds: 30 * 1_000_000_000)
                if connectionState == .connected {
                    let start = Date()
                    do {
                        _ = try await sshClient.execute(on: hostConfig, rawCommand: "echo ok", timeout: 10)
                        let latency = Date().timeIntervalSince(start)
                        updateConnectionQuality(latency: latency)
                    } catch {
                        // Heartbeat failed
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
        connectionQuality = avg < 0.2 ? .excellent : (avg < 0.5 ? .good : (avg < 1.0 ? .fair : .poor))
    }
    
    private func checkMetricThresholds(snapshot: SystemSnapshot, cpuUsage: Double) {
        let memPercent = snapshot.memory.totalBytes > 0 ? (Double(snapshot.memory.usedBytes) / Double(snapshot.memory.totalBytes)) * 100 : 0
        let rootVolume = snapshot.mounts.first(where: { $0.mountPoint == "/" })
        let diskPercent = rootVolume.map { $0.totalBytes > 0 ? (Double($0.usedBytes) / Double($0.totalBytes)) * 100 : 0 } ?? 0
        
        NotificationManager.shared.processMetrics(
            cpu: cpuUsage,
            memory: memPercent,
            disk: diskPercent,
            serverName: hostConfig.displayName
        )
    }
    
    private func updateWidgetData() {
        // Implement widget sharing if needed
    }
    
    private func appendSSHLog(_ entry: SSHLogEntry) {
        sshLogs.append(entry)
        if sshLogs.count > maxSSHLogEntries { sshLogs.removeFirst() }
    }
    
    private func resetLiveData() {
        overview = AppViewModel.makeEmptyOverview()
        network = []
        services = []
        alerts = []
        processes = []
        publicIP = nil
        lastUpdated = nil
        cpuHistory = []
    }
    
    private static func makeEmptyOverview() -> OverviewMetrics {
        OverviewMetrics(
            timestamp: Date(),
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
    
    private func overviewFromSnapshot(_ snapshot: SystemSnapshot, processesCount: Int, cpuTemp: Double?) -> OverviewMetrics {
        let rootVolume = snapshot.mounts.first(where: { $0.mountPoint == "/" })
        let volumes = snapshot.mounts.map {
            DiskVolume(
                mountPoint: $0.mountPoint,
                totalBytes: $0.totalBytes,
                usedBytes: $0.usedBytes,
                fsType: $0.fsType
            )
        }
        
        let cpuTemperature: CpuTemperature? = cpuTemp != nil ? CpuTemperature(current: cpuTemp, high: 85.0) : nil
        
        return OverviewMetrics(
            timestamp: Date(),
            cpuUsagePercent: snapshot.cpu.totalUsage,
            cpuCores: snapshot.cpu.perCore.map { CpuCoreLoad(id: $0.id, usagePercent: $0.totalUsage) },
            cpuTemperature: cpuTemperature,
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
