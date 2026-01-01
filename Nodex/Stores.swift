import Foundation

struct AlertEngine {
    func aggregateAlerts(
        events: [LogEvent],
        services: [ServiceInfo],
        lookbackMinutes: Int
    ) -> [AlertItem] {
        var grouped: [String: [LogEvent]] = [:]
        for event in events {
            let key = "\(event.sourceService ?? "system")|\(event.message)"
            grouped[key, default: []].append(event)
        }
        
        var items: [AlertItem] = []
        
        for (_, groupedEvents) in grouped {
            guard let last = groupedEvents.max(by: { $0.timestamp < $1.timestamp }) else { continue }
            let serviceName = groupedEvents.compactMap { $0.sourceService }.first
            let state = serviceState(for: serviceName, services: services)
            let severity = highestSeverity(in: groupedEvents)
            // Only surface journal alerts for failed services; keep high-severity system logs.
            if let serviceName, state != .failed {
                continue
            }
            if serviceName == nil && severity == .info {
                continue
            }
            let firstSeen = groupedEvents.compactMap { $0.timestamp }.min() ?? last.timestamp
            let lastSeen = groupedEvents.compactMap { $0.timestamp }.max() ?? last.timestamp
            let rawLog = groupedEvents
                .sorted(by: { $0.timestamp < $1.timestamp })
                .map { "[\($0.timestamp.formatted(date: .abbreviated, time: .standard))] \($0.message)" }
                .joined(separator: "\n")
            let relatedLogs = groupedEvents
                .sorted(by: { $0.timestamp < $1.timestamp })
                .suffix(10)
                .map { "\($0.timestamp.formatted(date: .omitted, time: .standard)) — \($0.message)" }
            
            let title = last.sourceService != nil ? last.message : last.message
            
            let item = AlertItem(
                id: UUID(),
                title: title,
                serviceName: serviceName,
                severity: severity,
                category: last.category,
                timestamp: last.timestamp,
                message: last.message,
                rawLog: rawLog,
                currentServiceState: state,
                firstSeen: firstSeen,
                lastSeen: lastSeen,
                occurrenceCount: groupedEvents.count,
                relatedLogs: Array(relatedLogs)
            )
            items.append(item)
        }
        
        // Add explicit failed services that may not have emitted logs recently
        for service in services where service.state == .failed {
            let exists = items.contains { $0.serviceName == service.name }
            guard !exists else { continue }
            let now = Date()
            let item = AlertItem(
                id: UUID(),
                title: "Service failed: \(service.name)",
                serviceName: service.name,
                severity: .critical,
                category: .service,
                timestamp: now,
                message: service.description.isEmpty ? "Service failed" : service.description,
                rawLog: service.description,
                currentServiceState: .failed,
                firstSeen: now,
                lastSeen: now,
                occurrenceCount: 1,
                relatedLogs: []
            )
            items.append(item)
        }
        
        let cutoff = Date().addingTimeInterval(-Double(max(1, lookbackMinutes)) * 60.0)
        let filtered = items.filter { $0.lastSeen >= cutoff || !$0.isResolved }
        return filtered.sorted { $0.lastSeen > $1.lastSeen }
    }
    
    private func highestSeverity(in events: [LogEvent]) -> AlertSeverity {
        if events.contains(where: { $0.severity == .critical }) { return .critical }
        if events.contains(where: { $0.severity == .warning }) { return .warning }
        return .info
    }
    
    private func serviceState(for serviceName: String?, services: [ServiceInfo]) -> ServiceState {
        guard let name = serviceName else { return .other("unknown") }
        guard let match = services.first(where: { $0.name == name }) else { return .other("unknown") }
        if match.state == .failed || match.activeState == "failed" || match.subState == "failed" {
            return .failed
        }
        if match.activeState == "active" && (match.subState == "running" || match.subState == "listening") {
            return .running
        }
        return .other(match.activeState)
    }
}

// MARK: - Monitoring Service

actor MonitoringService {
    private let sshClient: SSHClient
    
    init(sshClient: SSHClient) {
        self.sshClient = sshClient
    }
    
    func fetchFastPoll(host: HostConfig, previousCPUSummary: CPUSummary?, previousNetDevRaw: String?) async throws -> (SystemSnapshot, CPUSummary, Double?, String, String, String) {
        let raw = try await sshClient.execute(on: host, command: .fastPoll, timeout: 30)
        
        let sections = Parsers.splitSections(raw: raw)
        
        let cpuSummary = Parsers.parseCPU(
            from: sections["CPU_STAT"] ?? "",
            loadRaw: sections["LOAD"] ?? "",
            uptimeRaw: sections["UPTIME"] ?? "",
            previous: previousCPUSummary
        )
        
        let memoryInfo = Parsers.parseMemory(from: sections["MEMINFO"] ?? "")
        let mounts = Parsers.parseMounts(dfRaw: sections["DF"] ?? "")
        let diskstatsRaw = sections["DISKSTATS"] ?? ""
        let netDevRaw = sections["NET_DEV"] ?? ""
        let thermalTemp = Parsers.parseRawThermalTemp(raw: sections["THERMAL"] ?? "")
        
        let defaultRoute = Parsers.parseDefaultRoute(from: sections["IP_ROUTE"] ?? "")
        let interfaces = Parsers.parseInterfaces(
            netDevRaw: netDevRaw,
            ipAddrRaw: sections["IP_ADDR"] ?? "",
            previousNetDevRaw: previousNetDevRaw,
            intervalSeconds: max(1, Double(host.pollIntervalSeconds)),
            defaultRouteIface: defaultRoute
        )
        
        let snapshot = SystemSnapshot(
            cpu: cpuSummary,
            memory: memoryInfo,
            mounts: mounts,
            disks: [], 
            interfaces: interfaces
        )
        
        return (snapshot, cpuSummary, thermalTemp, raw, diskstatsRaw, netDevRaw)
    }
    
    func fetchNetworkStats(host: HostConfig) async throws -> ([NetworkInterfaceSample], String) {
        let command = """
        printf '[NET_DEV]\\n';   cat /proc/net/dev;
        printf '\\n[IP_ADDR]\\n'; ip -o addr show;
        printf '\\n[IP_ROUTE]\\n'; ip route show default;
        """
        
        let raw = try await sshClient.execute(on: host, rawCommand: command, timeout: 20)
        let sections = Parsers.splitSections(raw: raw)
        
        let defaultRoute = Parsers.parseDefaultRoute(from: sections["IP_ROUTE"] ?? "")
        let interfaces = Parsers.parseInterfaces(
            netDevRaw: sections["NET_DEV"] ?? "",
            ipAddrRaw: sections["IP_ADDR"] ?? "",
            previousNetDevRaw: nil,
            intervalSeconds: 1,
            defaultRouteIface: defaultRoute
        )
        
        return (interfaces, sections["NET_DEV"] ?? "")
    }
    
    func fetchPublicIP(host: HostConfig) async throws -> String? {
        let raw = try await sshClient.execute(on: host, command: .slowPoll, timeout: 20)
        let sections = Parsers.splitSections(raw: raw)
        let ipInfo = Parsers.parsePublicIP(sections["PUBLIC_IP"] ?? "")
        return ipInfo.ipv4
    }
    
    func fetchServices(host: HostConfig) async throws -> [ServiceInfo] {
        let raw = try await sshClient.execute(on: host, command: .services, timeout: 15)
        let sections = Parsers.splitSections(raw: raw)
        return Parsers.parseServices(
            allRaw: sections["SERVICES"] ?? raw,
            failedRaw: sections["SERVICES_FAILED"]
        )
    }
    
    func fetchTopProcesses(host: HostConfig) async throws -> [ProcessInfo] {
        let command = "ps -eo pid,ppid,user,%cpu,%mem,comm --sort=-%cpu | head -n 11"
        let raw = try await sshClient.execute(on: host, rawCommand: command, timeout: 15)
        return Parsers.parseTopProcesses(psRaw: raw)
    }
    
    func fetchTemperatures(host: HostConfig) async throws -> SystemTemperatures {
        let raw = try await sshClient.execute(on: host, command: .temperature, timeout: 15)
        return Parsers.parseTemperatures(from: raw)
    }
    
    func fetchCapabilities(host: HostConfig) async throws -> ServerCapabilities {
        let raw = try await sshClient.execute(on: host, command: .capabilities, timeout: 15)
        return Parsers.parseCapabilities(from: raw)
    }
    
    func fetchRecentLogs(host: HostConfig, minutesBack: Int) async throws -> [LogEvent] {
        let raw = try await sshClient.execute(on: host, command: .recentJournal(minutesBack: minutesBack), timeout: 20)
        return try Parsers.parseJournalEvents(from: raw)
    }
    
    func fetchSmartHealth(host: HostConfig, sudoPassword: String) async throws -> [SmartDeviceHealth] {
        let command = """
        printf '%s\\n' "\(sudoPassword)" | sudo -S sh -c '
        for dev in /dev/sd[a-z] /dev/nvme[0-9]n[0-9]; do
          if [ -b "$dev" ]; then
            printf "\\n[SMART_%s]\\n" "$(basename $dev)";
            smartctl -a "$dev" 2>/dev/null || echo "ACCESS_DENIED";
          fi
        done
        '
        """
        let raw = try await sshClient.execute(on: host, rawCommand: command, timeout: 60)
        return Parsers.parseSmartHealth(from: raw)
    }
}

// MARK: - Docker Service

actor DockerService {
    private let sshClient: SSHClient
    
    init(sshClient: SSHClient) {
        self.sshClient = sshClient
    }
    
    func fetchContainers(host: HostConfig) async throws -> ([DockerContainer], Bool) {
        let command = """
        printf '[DOCKER_PS]\\n'
        if command -v docker >/dev/null 2>&1; then
          docker ps -a --format '{{json .}}' 2>&1 || echo 'DOCKER_PERMISSION_DENIED'
        else
          echo 'NO_DOCKER'
        fi
        printf '\\n[DOCKER_STATS]\\n'
        if command -v docker >/dev/null 2>&1; then
          docker stats --no-stream --format '{{json .}}' 2>&1 || echo 'DOCKER_PERMISSION_DENIED'
        fi
        """
        
        let raw = try await sshClient.execute(on: host, rawCommand: command, timeout: 30)
        let containers = Parsers.parseDockerContainers(from: raw)
        let permissionDenied = raw.contains("DOCKER_PERMISSION_DENIED")
        
        return (containers, permissionDenied)
    }
    
    func fetchContainersWithSudo(host: HostConfig, sudoPassword: String) async throws -> ([DockerContainer], Bool) {
        let command = """
        printf '%s\\n' "\(sudoPassword)" | sudo -S sh -c '
        printf "[DOCKER_PS]\\n"
        if command -v docker >/dev/null 2>&1; then
          docker ps -a --format "{{json .}}" 2>&1 || echo "DOCKER_PERMISSION_DENIED"
        else
          echo "NO_DOCKER"
        fi
        printf "\\n[DOCKER_STATS]\\n"
        if command -v docker >/dev/null 2>&1; then
          docker stats --no-stream --format "{{json .}}" 2>&1 || echo "DOCKER_PERMISSION_DENIED"
        fi
        '
        """
        
        let raw = try await sshClient.execute(on: host, rawCommand: command, timeout: 30)
        let containers = Parsers.parseDockerContainers(from: raw)
        let permissionDenied = raw.contains("DOCKER_PERMISSION_DENIED") || raw.contains("incorrect password")
        
        return (containers, permissionDenied)
    }
    
    func fetchImages(host: HostConfig) async throws -> [DockerImage] {
        let command = """
        printf '[DOCKER_IMAGES]\\n'
        if command -v docker >/dev/null 2>&1; then
          docker images --format '{{json .}}' 2>/dev/null || echo 'NO_DOCKER'
        else
          echo 'NO_DOCKER'
        fi
        """
        
        let raw = try await sshClient.execute(on: host, rawCommand: command, timeout: 20)
        return Parsers.parseDockerImages(from: raw)
    }
    
    func performAction(_ action: DockerContainerAction, containerId: String, host: HostConfig) async throws -> String {
        let command = "docker \(action.rawValue) \(containerId)"
        return try await sshClient.execute(on: host, rawCommand: command, timeout: 60)
    }
}
