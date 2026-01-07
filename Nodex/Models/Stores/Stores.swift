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
            if serviceName != nil && state != .failed {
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
    
    func fetchFastPoll(host: HostConfig, previousCPUSummary: CPUSummary?, previousNetDevRaw: String?, interval: TimeInterval) async throws -> (SystemSnapshot, CPUSummary, Double?, String, String, String) {
        let raw = try await sshClient.execute(on: host, command: .fastPoll, timeout: 30, channel: .fast)
        return parseFastPoll(
            raw: raw,
            host: host,
            previousCPUSummary: previousCPUSummary,
            previousNetDevRaw: previousNetDevRaw,
            interval: interval
        )
    }

    func fetchFastPollDirect(host: HostConfig, previousCPUSummary: CPUSummary?, previousNetDevRaw: String?) async throws -> (SystemSnapshot, CPUSummary, Double?, String, String, String) {
        let raw = try await sshClient.executeDirect(on: host, command: .fastPoll, timeout: 20)
        return parseFastPoll(
            raw: raw,
            host: host,
            previousCPUSummary: previousCPUSummary,
            previousNetDevRaw: previousNetDevRaw,
            interval: 1.0 // Default for one-off
        )
    }

    private func parseFastPoll(
        raw: String,
        host: HostConfig,
        previousCPUSummary: CPUSummary?,
        previousNetDevRaw: String?,
        interval: TimeInterval
    ) -> (SystemSnapshot, CPUSummary, Double?, String, String, String) {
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
        let netSpeedRaw = sections["NET_SPEED"]
        let thermalTemp = Parsers.parseRawThermalTemp(raw: sections["THERMAL"] ?? "")

        let defaultRoute = Parsers.parseDefaultRoute(from: sections["IP_ROUTE"] ?? "")
        let interfaces = Parsers.parseInterfaces(
            netDevRaw: netDevRaw,
            ipAddrRaw: sections["IP_ADDR"] ?? "",
            netSpeedRaw: netSpeedRaw,
            previousNetDevRaw: previousNetDevRaw,
            intervalSeconds: max(0.1, interval),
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
        
        let raw = try await sshClient.execute(on: host, rawCommand: command, timeout: 20, channel: .fast)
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
        let raw = try await sshClient.execute(on: host, command: .slowPoll, timeout: 20, channel: .fast)
        let sections = Parsers.splitSections(raw: raw)
        let ipInfo = Parsers.parsePublicIP(sections["PUBLIC_IP"] ?? "")
        return ipInfo.ipv4
    }

    func fetchPublicIPDirect(host: HostConfig) async throws -> String? {
        let raw = try await sshClient.executeDirect(on: host, command: .slowPoll, timeout: 12)
        let sections = Parsers.splitSections(raw: raw)
        let ipInfo = Parsers.parsePublicIP(sections["PUBLIC_IP"] ?? "")
        return ipInfo.ipv4
    }
    
    func fetchServices(host: HostConfig) async throws -> [ServiceInfo] {
        let raw = try await sshClient.execute(on: host, command: .services, timeout: 25, channel: .ops)
        let sections = Parsers.splitSections(raw: raw)
        return Parsers.parseServices(
            allRaw: sections["SERVICES"] ?? raw,
            failedRaw: sections["SERVICES_FAILED"]
        )
    }

    func fetchServicesDirect(host: HostConfig) async throws -> [ServiceInfo] {
        let raw = try await sshClient.executeDirect(on: host, command: .services, timeout: 18)
        let sections = Parsers.splitSections(raw: raw)
        return Parsers.parseServices(
            allRaw: sections["SERVICES"] ?? raw,
            failedRaw: sections["SERVICES_FAILED"]
        )
    }
    
    func fetchTopProcesses(host: HostConfig) async throws -> [ProcessInfo] {
        let command = "ps -eo pid,ppid,user,%cpu,%mem,comm --sort=-%cpu | head -n 11"
        let raw = try await sshClient.execute(on: host, rawCommand: command, timeout: 15, channel: .ops)
        return Parsers.parseTopProcesses(psRaw: raw)
    }
    
    func fetchTemperatures(host: HostConfig) async throws -> SystemTemperatures {
        let raw = try await sshClient.execute(on: host, command: .temperature, timeout: 15, channel: .ops)
        return Parsers.parseTemperatures(from: raw)
    }
    
    func fetchCapabilities(host: HostConfig) async throws -> ServerCapabilities {
        let raw = try await sshClient.execute(on: host, command: .capabilities, timeout: 15, channel: .ops)
        return Parsers.parseCapabilities(from: raw)
    }
    
    func fetchRecentLogs(host: HostConfig, minutesBack: Int, useRoot: Bool) async throws -> [LogEvent] {
        let baseCommand = "journalctl --since='-\(minutesBack) minutes' --output=json --no-pager --lines=400"
        let raw: String
        if useRoot {
            raw = try await sshClient.executeWithSudo(on: host, rawCommand: baseCommand, timeout: 30, channel: .ops)
        } else {
            raw = try await sshClient.execute(on: host, rawCommand: baseCommand, timeout: 30, channel: .ops)
        }
        return try Parsers.parseJournalEvents(from: raw)
    }

    func fetchServiceJournal(host: HostConfig, serviceName: String, lines: Int, useRoot: Bool) async throws -> [String] {
        let escapedUnit = serviceName.replacingOccurrences(of: "'", with: "'\"'\"'")
        let baseCommand = "journalctl -xeu '\(escapedUnit)' --no-pager --lines=\(max(1, lines))"
        let raw: String
        if useRoot {
            raw = try await sshClient.executeWithSudo(on: host, rawCommand: baseCommand, timeout: 30, channel: .ops)
        } else {
            raw = try await sshClient.execute(on: host, rawCommand: baseCommand, timeout: 30, channel: .ops)
        }
        return raw
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
    
    func fetchServiceLogs(host: HostConfig, service: String, lines: Int, useRoot: Bool) async throws -> [LogEvent] {
        let escapedUnit = service.replacingOccurrences(of: "'", with: "'\"'\"'")
        let baseCommand = "journalctl -u '\(escapedUnit)' --output=json --no-pager --lines=\(max(1, lines))"
        let raw: String
        if useRoot {
            raw = try await sshClient.executeWithSudo(on: host, rawCommand: baseCommand, timeout: 30, channel: .logs)
        } else {
            raw = try await sshClient.execute(on: host, rawCommand: baseCommand, timeout: 30, channel: .logs)
        }
        return try Parsers.parseJournalEvents(from: raw)
    }

    func fetchSmartHealth(host: HostConfig) async throws -> [SmartDeviceHealth] {
        let command = """
        if command -v smartctl >/dev/null 2>&1; then
          for dev in /dev/sd[a-z] /dev/nvme[0-9]n[0-9]; do
            if [ -b "$dev" ]; then
              printf "\\n[SMART_%s]\\n" "$(basename $dev)";
              smartctl -a "$dev" 2>/dev/null || echo "ACCESS_DENIED";
            fi
          done
        else
          echo "NO_SMARTCTL"
        fi
        """
        let raw = try await sshClient.executeWithSudo(on: host, rawCommand: command, timeout: 60, channel: .ops)
        return Parsers.parseSmartHealth(from: raw)
    }
}

// MARK: - Docker Service

actor DockerService {
    private let sshClient: SSHClient
    
    init(sshClient: SSHClient) {
        self.sshClient = sshClient
    }
    
    func fetchContainers(host: HostConfig, useSudo: Bool) async throws -> ([DockerContainer], Bool) {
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
        let raw: String
        var permissionDenied = false
        let shouldSudo = useSudo && host.username.lowercased() != "root"
        if shouldSudo {
            let result = try await sshClient.executeWithStatus(
                on: host,
                rawCommand: sudoWrapped(command),
                timeout: 30,
                channel: .ops
            )
            raw = result.output
            let lower = raw.lowercased()
            let sudoError = lower.contains("sudo:") || lower.contains("password is required")
            permissionDenied = sudoError || raw.contains("DOCKER_PERMISSION_DENIED") || result.exitCode != 0
        } else {
            raw = try await sshClient.execute(on: host, rawCommand: command, timeout: 30, channel: .ops)
            permissionDenied = raw.contains("DOCKER_PERMISSION_DENIED")
        }
        let containers = Parsers.parseDockerContainers(from: raw)
        
        return (containers, permissionDenied)
    }

    func fetchImages(host: HostConfig, useSudo: Bool) async throws -> [DockerImage] {
        let command = """
        printf '[DOCKER_IMAGES]\\n'
        if command -v docker >/dev/null 2>&1; then
          docker images --format '{{json .}}' 2>/dev/null || echo 'NO_DOCKER'
        else
          echo 'NO_DOCKER'
        fi
        """
        let raw: String
        let shouldSudo = useSudo && host.username.lowercased() != "root"
        if shouldSudo {
            let result = try await sshClient.executeWithStatus(
                on: host,
                rawCommand: sudoWrapped(command),
                timeout: 20,
                channel: .ops
            )
            raw = result.output
        } else {
            raw = try await sshClient.execute(on: host, rawCommand: command, timeout: 20, channel: .ops)
        }
        return Parsers.parseDockerImages(from: raw)
    }
    
    func performAction(_ action: DockerContainerAction, containerId: String, host: HostConfig, useSudo: Bool) async throws -> String {
        let command = "docker \(action.rawValue) \(containerId)"
        if useSudo {
            return try await sshClient.executeWithSudo(on: host, rawCommand: command, timeout: 60, channel: .ops)
        }
        return try await sshClient.execute(on: host, rawCommand: command, timeout: 60, channel: .ops)
    }

    private func sudoWrapped(_ command: String) -> String {
        let escaped = command.replacingOccurrences(of: "'", with: "'\"'\"'")
        return "sudo -n sh -c '\(escaped)'"
    }
}

// MARK: - Network Streaming

actor NetworkMonitorService {
    private var streamTask: Task<Void, Never>?
    private var lastSnapshot: [String: (rx: Int64, tx: Int64, timestamp: Date)] = [:]
    private var continuations: [UUID: AsyncStream<[String: (rx: Int64, tx: Int64)]>.Continuation] = [:]
    
    func updates() -> AsyncStream<[String: (rx: Int64, tx: Int64)]> {
        AsyncStream { continuation in
            let id = UUID()
            self.continuations[id] = continuation
            
            continuation.onTermination = { [weak self] _ in
                Task { [weak self] in
                    await self?.removeContinuation(id: id)
                }
            }
        }
    }
    
    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
    }
    
    func startMonitoring(host: HostConfig) {
        stopMonitoring()
        
        streamTask = Task {
            do {
                // Buffer to handle partial chunks
                var buffer = ""
                // Use a dedicated marker to split snapshots
                let command = "while true; do cat /proc/net/dev; printf '\\n__NDX_END__\\n'; sleep 0.5; done"
                
                let stream = try await SSHClient.shared.executeStream(on: host, command: command)
                
                for try await chunk in stream {
                    buffer += chunk
                    while let range = buffer.range(of: "__NDX_END__") {
                        let snapshot = String(buffer[..<range.lowerBound])
                        buffer.removeSubrange(..<range.upperBound)
                        await processSnapshot(snapshot)
                    }
                }
            } catch {
                print("Network stream error: \(error)")
                // Simple retry
                if !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    if !Task.isCancelled {
                        startMonitoring(host: host)
                    }
                }
            }
        }
    }
    
    func stopMonitoring() {
        streamTask?.cancel()
        streamTask = nil
        lastSnapshot = [:]
        for continuation in continuations.values {
            continuation.finish()
        }
        continuations.removeAll()
    }
    
    private func processSnapshot(_ raw: String) async {
        let now = Date()
        var newRates: [String: (rx: Int64, tx: Int64)] = [:]
        
        let lines = raw.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            
            guard let colonIndex = trimmed.firstIndex(of: ":") else { continue }
            let name = String(trimmed[..<colonIndex]).trimmingCharacters(in: .whitespaces)
            let statsPart = String(trimmed[trimmed.index(after: colonIndex)...])
            
            let stats = statsPart.split(separator: " ", omittingEmptySubsequences: true)
            
            guard stats.count >= 9,
                  let rxBytes = Int64(stats[0]),
                  let txBytes = Int64(stats[8]) else { continue }
            
            if let previous = lastSnapshot[name] {
                let timeDiff = now.timeIntervalSince(previous.timestamp)
                if timeDiff > 0 {
                    let rxDiff = rxBytes - previous.rx
                    let txDiff = txBytes - previous.tx
                    
                    if rxDiff >= 0 && txDiff >= 0 {
                        // Calculate rate per second
                        let rxRate = Int64(Double(rxDiff) / timeDiff)
                        let txRate = Int64(Double(txDiff) / timeDiff)
                        newRates[name] = (rx: rxRate, tx: txRate)
                    }
                }
            }
            
            lastSnapshot[name] = (rx: rxBytes, tx: txBytes, timestamp: now)
        }
        
        // Broadcast updates
        for continuation in continuations.values {
            continuation.yield(newRates)
        }
    }
}
