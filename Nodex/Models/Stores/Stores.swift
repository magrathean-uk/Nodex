import Foundation
import os

struct AlertEngine: Sendable {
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
            guard let last = groupedEvents.max(by: { $0.timestamp < $1.timestamp }) else {
                continue
            }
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
            let rawLog =
                groupedEvents
                .sorted(by: { $0.timestamp < $1.timestamp })
                .map {
                    "[\($0.timestamp.formatted(date: .abbreviated, time: .standard))] \($0.message)"
                }
                .joined(separator: "\n")
            let relatedLogs =
                groupedEvents
                .sorted(by: { $0.timestamp < $1.timestamp })
                .suffix(10)
                .map {
                    "\($0.timestamp.formatted(date: .omitted, time: .standard)) — \($0.message)"
                }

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
        guard let match = services.first(where: { $0.name == name }) else {
            return .other("unknown")
        }
        if match.state == .failed || match.activeState == "failed" || match.subState == "failed" {
            return .failed
        }
        if match.activeState == "active"
            && (match.subState == "running" || match.subState == "listening")
        {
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

    func fetchFastPollRaw(host: HostConfig) async throws -> String {
        try await sshClient.execute(on: host, command: .fastPollCore, timeout: 30, channel: .fast)
    }

    func fetchFastPollRawDirect(host: HostConfig) async throws -> String {
        try await sshClient.executeDirect(on: host, command: .fastPoll, timeout: 20)
    }

    func fetchStaticPollRaw(host: HostConfig) async throws -> String {
        try await sshClient.execute(on: host, command: .staticPoll, timeout: 25, channel: .fast)
    }

    func fetchFastPollDirect(
        host: HostConfig,
        previousCPUSummary: CPUSummary?,
        previousNetDevRaw: String?
    ) async throws -> (SystemSnapshot, CPUSummary, Double?, String, String, String) {
        let raw = try await fetchFastPollRawDirect(host: host)
        return parseFastPoll(
            raw: raw,
            host: host,
            previousCPUSummary: previousCPUSummary,
            previousNetDevRaw: previousNetDevRaw,
            interval: Double(max(1, host.pollIntervalSeconds))
        )
    }

    func parseFastPoll(
        raw: String,
        host: HostConfig,
        previousCPUSummary: CPUSummary?,
        previousNetDevRaw: String?,
        interval: TimeInterval,
        staticRaw: String? = nil
    ) -> (SystemSnapshot, CPUSummary, Double?, String, String, String) {
        let sections = Parsers.splitSections(raw: raw)
        let staticSections = staticRaw.map { Parsers.splitSections(raw: $0) }

        let cpuSummary = Parsers.parseCPU(
            from: sections["CPU_STAT"] ?? "",
            loadRaw: sections["LOAD"] ?? "",
            uptimeRaw: sections["UPTIME"] ?? "",
            previous: previousCPUSummary
        )

        let memoryInfo = Parsers.parseMemory(from: sections["MEMINFO"] ?? "")
        let mounts = Parsers.parseMounts(dfRaw: staticSections?["DF"] ?? sections["DF"] ?? "")
        let diskstatsRaw = sections["DISKSTATS"] ?? ""
        let netDevRaw = sections["NET_DEV"] ?? ""
        let netSpeedRaw = staticSections?["NET_SPEED"] ?? sections["NET_SPEED"]
        let thermalTemp = Parsers.parseRawThermalTemp(
            raw: staticSections?["THERMAL"] ?? sections["THERMAL"] ?? ""
        )

        let defaultRoute = Parsers.parseDefaultRoute(
            from: staticSections?["IP_ROUTE"] ?? sections["IP_ROUTE"] ?? ""
        )
        let interfaces = Parsers.parseInterfaces(
            netDevRaw: netDevRaw,
            ipAddrRaw: staticSections?["IP_ADDR"] ?? sections["IP_ADDR"] ?? "",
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

        let raw = try await sshClient.execute(
            on: host, rawCommand: command, timeout: 20, channel: .fast)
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
        // Use .ops channel so the public IP lookup (can take 3–5 sec) never blocks .fast metrics
        let raw = try await sshClient.execute(
            on: host, command: .slowPoll, timeout: 12, channel: .ops)
        let sections = Parsers.splitSections(raw: raw)
        let ipInfo = Parsers.parsePublicIP(sections["PUBLIC_IP"] ?? "")
        return ipInfo.ipv4
    }

    func fetchPublicIPDirect(host: HostConfig) async throws -> String? {
        let raw = try await sshClient.executeDirect(on: host, command: .slowPoll, timeout: 20)
        let sections = Parsers.splitSections(raw: raw)
        let ipInfo = Parsers.parsePublicIP(sections["PUBLIC_IP"] ?? "")
        return ipInfo.ipv4
    }

    func fetchServices(host: HostConfig) async throws -> [ServiceInfo] {
        let raw = try await sshClient.execute(
            on: host, command: .services, timeout: 25, channel: .ops)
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
        let raw = try await sshClient.execute(
            on: host, rawCommand: command, timeout: 15, channel: .ops)
        return Parsers.parseTopProcesses(psRaw: raw)
    }

    func fetchTemperatures(host: HostConfig) async throws -> SystemTemperatures {
        let raw = try await sshClient.execute(
            on: host, command: .temperature, timeout: 15, channel: .ops)
        return Parsers.parseTemperatures(from: raw)
    }

    func fetchCapabilities(host: HostConfig) async throws -> ServerCapabilities {
        let raw = try await sshClient.execute(
            on: host, command: .capabilities, timeout: 15, channel: .ops)
        return Parsers.parseCapabilities(from: raw)
    }

    func fetchDockerContainers(host: HostConfig) async throws -> [DockerContainer] {
        let binary = host.capabilities?.isPodman == true ? "podman" : "docker"
        let cmd = SSHCommand.dockerList(binary: binary)
        let raw: String
        if host.capabilities?.dockerNeedsSudo == true {
            raw = try await sshClient.executeWithSudo(on: host, rawCommand: cmd.raw, timeout: 15, channel: .ops)
        } else {
            raw = try await sshClient.execute(on: host, command: cmd, timeout: 15, channel: .ops)
        }
        return await Task.detached(priority: .userInitiated) {
            Parsers.parseDockerContainers(raw: raw)
        }.value
    }

    func fetchDockerStats(host: HostConfig) async throws -> [DockerContainerStats] {
        let binary = host.capabilities?.isPodman == true ? "podman" : "docker"
        let cmd = SSHCommand.dockerStats(binary: binary)
        let raw: String
        if host.capabilities?.dockerNeedsSudo == true {
            raw = try await sshClient.executeWithSudo(on: host, rawCommand: cmd.raw, timeout: 15, channel: .ops)
        } else {
            raw = try await sshClient.execute(on: host, command: cmd, timeout: 15, channel: .ops)
        }
        return await Task.detached(priority: .userInitiated) {
            Parsers.parseDockerStats(raw: raw)
        }.value
    }

    func performDockerAction(host: HostConfig, action: String, containerID: String) async throws -> String {
        let binary = host.capabilities?.isPodman == true ? "podman" : "docker"
        let cmd = SSHCommand.dockerAction(binary: binary, action: action, containerID: containerID)
        if host.capabilities?.dockerNeedsSudo == true {
            return try await sshClient.executeWithSudo(on: host, rawCommand: cmd.raw, timeout: 20, channel: .ops)
        } else {
            return try await sshClient.execute(on: host, command: cmd, timeout: 20, channel: .ops)
        }
    }

    func fetchDockerLogs(host: HostConfig, containerID: String, lines: Int = 100) async throws -> String {
        let binary = host.capabilities?.isPodman == true ? "podman" : "docker"
        let cmd = SSHCommand.dockerLogs(binary: binary, containerID: containerID, lines: lines)
        if host.capabilities?.dockerNeedsSudo == true {
            return try await sshClient.executeWithSudo(on: host, rawCommand: cmd.raw, timeout: 15, channel: .ops)
        } else {
            return try await sshClient.execute(on: host, command: cmd, timeout: 15, channel: .ops)
        }
    }

    func fetchRecentLogs(host: HostConfig, minutesBack: Int, lines: Int = 400, useRoot: Bool) async throws
        -> [LogEvent]
    {
        let baseCommand =
            "journalctl --since='-\(minutesBack) minutes' --output=json --no-pager --lines=\(max(1, lines))"
        let raw: String
        if useRoot {
            raw = try await sshClient.executeWithSudo(
                on: host, rawCommand: baseCommand, timeout: 30, channel: .ops)
        } else {
            raw = try await sshClient.execute(
                on: host, rawCommand: baseCommand, timeout: 30, channel: .ops)
        }
        return try Parsers.parseJournalEvents(from: raw)
    }

    func fetchServiceJournal(host: HostConfig, serviceName: String, lines: Int, useRoot: Bool)
        async throws -> [String]
    {
        let sanitizedUnit = Self.sanitizeUnit(serviceName)
        let baseCommand = "journalctl -xeu '\(sanitizedUnit)' --no-pager --lines=\(max(1, lines))"
        let raw: String
        if useRoot {
            raw = try await sshClient.executeWithSudo(
                on: host, rawCommand: baseCommand, timeout: 30, channel: .ops)
        } else {
            raw = try await sshClient.execute(
                on: host, rawCommand: baseCommand, timeout: 30, channel: .ops)
        }
        return
            raw
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    func fetchServiceLogs(host: HostConfig, service: String, lines: Int, useRoot: Bool) async throws
        -> [LogEvent]
    {
        let sanitizedUnit = Self.sanitizeUnit(service)
        let baseCommand =
            "journalctl -u '\(sanitizedUnit)' --output=json --no-pager --lines=\(max(1, lines))"
        let raw: String
        if useRoot {
            raw = try await sshClient.executeWithSudo(
                on: host, rawCommand: baseCommand, timeout: 30, channel: .logs)
        } else {
            raw = try await sshClient.execute(
                on: host, rawCommand: baseCommand, timeout: 30, channel: .logs)
        }
        return try Parsers.parseJournalEvents(from: raw)
    }

    /// Sanitizes a systemd unit name to prevent shell injection.
    private static func sanitizeUnit(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.@:"))
        return String(name.unicodeScalars.filter { allowed.contains($0) })
    }

}

// MARK: - Network Streaming

actor NetworkMonitorService {
    private var streamTask: Task<Void, Never>?
    private var lastSnapshot: [String: (rx: Int64, tx: Int64, timestamp: Date)] = [:]
    private var continuations: [UUID: AsyncStream<[String: (rx: Int64, tx: Int64)]>.Continuation] =
        [:]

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
        cancelStream(resetSnapshot: true)
        streamTask = Task { [weak self] in
            guard let self else { return }
            await self.monitorLoop(host: host)
        }
    }

    func stopMonitoring() {
        cancelStream(resetSnapshot: true)
        for continuation in continuations.values {
            continuation.finish()
        }
        continuations.removeAll()
    }

    private func cancelStream(resetSnapshot: Bool) {
        streamTask?.cancel()
        streamTask = nil
        if resetSnapshot {
            lastSnapshot = [:]
        }
    }

    private func monitorLoop(host: HostConfig) async {
        let command =
            "while true; do cat /proc/net/dev; printf '\\n__NDX_END__\\n'; sleep 0.5; done"

        while !Task.isCancelled {
            lastSnapshot = [:]
            var buffer = ""
            do {
                let stream = try await SSHClient.shared.executeStream(on: host, command: command)
                for try await chunk in stream {
                    if Task.isCancelled { break }
                    buffer += chunk
                    if buffer.count > 10_000_000 {
                        buffer = String(buffer.suffix(1_000_000))
                    }
                    while let range = buffer.range(of: "__NDX_END__") {
                        let snapshot = String(buffer[..<range.lowerBound])
                        buffer.removeSubrange(..<range.upperBound)
                        await processSnapshot(snapshot)
                    }
                }
            } catch {
                if Task.isCancelled { break }
                Logger.network.error("Network stream error: \(error)")
            }

            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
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
                let txBytes = Int64(stats[8])
            else { continue }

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
