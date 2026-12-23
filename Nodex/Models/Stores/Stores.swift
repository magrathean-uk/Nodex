import Foundation
import NodexCore
import os

struct AlertEngine: Sendable {
    func aggregateAlerts(
        events: [LogEvent],
        services: [ServiceInfo],
        lookbackMinutes: Int
    ) -> [AlertItem] {
        let listedServices = Set(services.map(\.name))
        let failedServices = Set(services.filter { $0.state == .failed }.map(\.name))
        var failedServiceEvents: [String: [LogEvent]] = [:]
        var grouped: [String: [LogEvent]] = [:]
        for event in events {
            if let source = event.sourceService, listedServices.contains(source) {
                // A failed service gets one critical alert below, with its log lines attached.
                if failedServices.contains(source) { failedServiceEvents[source, default: []].append(event) }
                continue
            }
            if let source = event.sourceService, isLoginSession(source) { continue }
            let key = "\(event.sourceService ?? "system")|\(event.message)"
            grouped[key, default: []].append(event)
        }

        var items: [AlertItem] = []

        for (_, groupedEvents) in grouped {
            guard let last = groupedEvents.max(by: { $0.timestamp < $1.timestamp }) else {
                continue
            }
            let severity = highestSeverity(in: groupedEvents)
            // Sources that are not a listed service: keep critical entries, and the errors of the kernel, which
            // logs out-of-memory kills and disk errors below critical. Its warnings (priority 4) stay out: every
            // packet a firewall drops is one.
            let isKernel = last.sourceService == nil || last.sourceService == "kernel"
            let hasError = groupedEvents.contains { $0.severity == .warning && ($0.priority ?? 3) <= 3 }
            guard severity == .critical || (isKernel && hasError) else {
                continue
            }
            let firstSeen = groupedEvents.compactMap { $0.timestamp }.min() ?? last.timestamp
            let lastSeen = groupedEvents.compactMap { $0.timestamp }.max() ?? last.timestamp
            let item = AlertItem(
                id: UUID(),
                title: last.message,
                // Not a service: a name here would be looked up in the service list and read as inactive.
                serviceName: nil,
                severity: severity,
                category: last.category == .service ? .system : last.category,
                timestamp: last.timestamp,
                message: last.message,
                rawLog: rawLog(of: groupedEvents),
                currentServiceState: .other("unknown"),
                firstSeen: firstSeen,
                lastSeen: lastSeen,
                occurrenceCount: groupedEvents.count,
                relatedLogs: relatedLogs(of: groupedEvents)
            )
            items.append(item)
        }

        // Every failed service is critical, whatever it logged
        for service in services where service.state == .failed {
            let serviceEvents = failedServiceEvents[service.name] ?? []
            let now = Date()
            let item = AlertItem(
                id: UUID(),
                title: "Service failed: \(service.name)",
                serviceName: service.name,
                severity: .critical,
                category: .service,
                timestamp: now,
                message: service.description.isEmpty ? "Service failed" : service.description,
                rawLog: serviceEvents.isEmpty ? service.description : rawLog(of: serviceEvents),
                currentServiceState: .failed,
                firstSeen: now,
                lastSeen: now,
                occurrenceCount: 1,
                relatedLogs: relatedLogs(of: serviceEvents)
            )
            items.append(item)
        }

        let cutoff = Date().addingTimeInterval(-Double(max(1, lookbackMinutes)) * 60.0)
        let filtered = items.filter { $0.lastSeen >= cutoff || !$0.isResolved }
        return filtered.sorted { $0.lastSeen > $1.lastSeen }
    }

    /// Entries of a login session say what someone typed, not how the server is. sudo logs a refusal at alert
    /// level there, Nodex's own check for passwordless sudo included.
    private func isLoginSession(_ source: String) -> Bool {
        source == "sudo" || source == "su"
            || (source.hasPrefix("session-") && source.hasSuffix(".scope"))
            || (source.hasPrefix("user@") && source.hasSuffix(".service"))
    }

    private func highestSeverity(in events: [LogEvent]) -> AlertSeverity {
        if events.contains(where: { $0.severity == .critical }) { return .critical }
        if events.contains(where: { $0.severity == .warning }) { return .warning }
        return .info
    }

    private func rawLog(of events: [LogEvent]) -> String {
        events
            .sorted(by: { $0.timestamp < $1.timestamp })
            .map {
                "[\($0.timestamp.formatted(date: .abbreviated, time: .standard))] \($0.message)"
            }
            .joined(separator: "\n")
    }

    private func relatedLogs(of events: [LogEvent]) -> [String] {
        events
            .sorted(by: { $0.timestamp < $1.timestamp })
            .suffix(10)
            .map {
                "\($0.timestamp.formatted(date: .omitted, time: .standard)) — \($0.message)"
            }
    }
}

// MARK: - Monitoring Service

actor MonitoringService {
    private let sshClient: any RemoteCommandExecutor

    init(sshClient: any RemoteCommandExecutor) {
        self.sshClient = sshClient
    }

    private func runtimeBinary(for host: HostConfig) -> ContainerRuntimeBinary {
        // Capabilities currently expose docker vs podman. Keep path variants allowlisted in core policy.
        let raw = host.capabilities?.isPodman == true ? "podman" : "docker"
        return (try? ContainerRuntimeBinary(discovered: raw)) ?? .docker
    }

    func fetchFastPollRaw(host: HostConfig) async throws -> String {
        try await sshClient.execute(on: host, plan: SSHCommand.fastPollCore.plan(timeout: 30, channel: .fast, readOnly: true))
    }

    func fetchFastPollRawDirect(host: HostConfig) async throws -> String {
        try await sshClient.execute(on: host, plan: SSHCommand.fastPoll.directPlan(timeout: 20, readOnly: true))
    }

    func fetchStaticPollRaw(host: HostConfig) async throws -> String {
        try await sshClient.execute(on: host, plan: SSHCommand.staticPoll.plan(timeout: 25, channel: .fast, readOnly: true))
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
            netStateRaw: staticSections?["NET_STATE"] ?? sections["NET_STATE"],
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
            printf '\\n[IP_ADDR]\\n'; ip -color=never -o addr show;
            printf '\\n[IP_ROUTE]\\n'; ip -color=never route show default;
            """

        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(command, timeout: 20, channel: .fast, readOnly: true)
        )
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
        let raw = try await sshClient.execute(on: host, plan: SSHCommand.slowPoll.plan(timeout: 12, readOnly: true))
        let sections = Parsers.splitSections(raw: raw)
        let ipInfo = Parsers.parsePublicIP(sections["PUBLIC_IP"] ?? "")
        return ipInfo.ipv4
    }

    func fetchPublicIPDirect(host: HostConfig) async throws -> String? {
        let raw = try await sshClient.execute(on: host, plan: SSHCommand.slowPoll.directPlan(timeout: 20, readOnly: true))
        let sections = Parsers.splitSections(raw: raw)
        let ipInfo = Parsers.parsePublicIP(sections["PUBLIC_IP"] ?? "")
        return ipInfo.ipv4
    }

    func fetchServices(host: HostConfig) async throws -> [ServiceInfo] {
        let raw = try await sshClient.execute(on: host, plan: SSHCommand.services.plan(timeout: 25, readOnly: true))
        return try parseServiceListing(raw)
    }

    func fetchServicesDirect(host: HostConfig) async throws -> [ServiceInfo] {
        let raw = try await sshClient.execute(on: host, plan: SSHCommand.services.directPlan(timeout: 18, readOnly: true))
        return try parseServiceListing(raw)
    }

    /// Without [SERVICES_END] systemctl failed (missing, no systemd, bus timeout): that is a failed read,
    /// never a server with no services.
    private func parseServiceListing(_ raw: String) throws -> [ServiceInfo] {
        let sections = Parsers.splitSections(raw: raw)
        guard sections["SERVICES_END"] != nil else {
            throw NSError(
                domain: "Nodex",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "systemctl could not list the services on this server."]
            )
        }
        return Parsers.parseServices(
            allRaw: sections["SERVICES"] ?? raw,
            failedRaw: sections["SERVICES_FAILED"]
        )
    }

    func fetchTemperatures(host: HostConfig) async throws -> SystemTemperatures {
        let raw = try await sshClient.execute(on: host, plan: SSHCommand.temperature.plan(timeout: 15, readOnly: true))
        return Parsers.parseTemperatures(from: raw)
    }

    func fetchCapabilities(host: HostConfig) async throws -> ServerCapabilities {
        // Not read-only: its tmux probe creates and kills a session, so a lost run is not sent again (D46).
        let raw = try await sshClient.execute(on: host, plan: SSHCommand.capabilities.plan(timeout: 15))
        return Parsers.parseCapabilities(from: raw)
    }

    func fetchDockerContainers(host: HostConfig) async throws -> [DockerContainer] {
        let cmd = SSHCommand.dockerList(binary: runtimeBinary(for: host).rawValue)
        let privilege: RemoteCommandPrivilege = host.capabilities?.dockerNeedsSudo == true ? .sudo : .user
        let raw = try await sshClient.execute(
            on: host,
            plan: cmd.plan(timeout: 15, privilege: privilege, readOnly: true)
        )
        return await Task.detached(priority: .userInitiated) {
            Parsers.parseDockerContainers(raw: raw)
        }.value
    }

    func fetchDockerStats(host: HostConfig) async throws -> [DockerContainerStats] {
        let cmd = SSHCommand.dockerStats(binary: runtimeBinary(for: host).rawValue)
        let privilege: RemoteCommandPrivilege = host.capabilities?.dockerNeedsSudo == true ? .sudo : .user
        let raw = try await sshClient.execute(
            on: host,
            plan: cmd.plan(timeout: 15, privilege: privilege, readOnly: true)
        )
        return await Task.detached(priority: .userInitiated) {
            Parsers.parseDockerStats(raw: raw)
        }.value
    }

    func performDockerAction(
        host: HostConfig,
        action: DockerCommandAction,
        containerID: String
    ) async throws -> String {
        let cmd = SSHCommand.dockerAction(
            binary: runtimeBinary(for: host).rawValue,
            action: action.rawValue,
            containerID: containerID
        )
        let privilege: RemoteCommandPrivilege = host.capabilities?.dockerNeedsSudo == true ? .sudo : .user
        return try await sshClient.execute(
            on: host,
            plan: cmd.plan(timeout: 20, privilege: privilege)
        )
    }

    func fetchDockerLogs(host: HostConfig, containerID: String, lines: Int = 100) async throws -> String {
        let cmd = SSHCommand.dockerLogs(
            binary: runtimeBinary(for: host).rawValue,
            containerID: containerID,
            lines: lines
        )
        let privilege: RemoteCommandPrivilege = host.capabilities?.dockerNeedsSudo == true ? .sudo : .user
        return try await sshClient.execute(
            on: host,
            plan: cmd.plan(timeout: 15, privilege: privilege, readOnly: true)
        )
    }

    func fetchRecentLogs(host: HostConfig, minutesBack: Int, lines: Int = 400, useRoot: Bool, windowEnd: Date? = nil) async throws
        -> [LogEvent]
    {
        let baseCommand = try HardenedCommandBuilder.recentJournalWindow(
            minutesBack: minutesBack,
            lines: lines,
            useRoot: useRoot,
            windowEnd: windowEnd
        )
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(
                baseCommand,
                timeout: 30,
                privilege: .user,
                readOnly: !useRoot  // sudo in the command text is never re-sent (D46)
            )
        )
        return try Parsers.parseJournalEvents(from: raw)
    }

    func fetchServiceJournal(host: HostConfig, serviceName: String, lines: Int, minutesBack: Int = 120, windowEnd: Date? = nil, useRoot: Bool)
        async throws -> [String]
    {
        let baseCommand = try HardenedCommandBuilder.serviceJournalWindow(
            unit: serviceName,
            minutesBack: minutesBack,
            lines: lines,
            useRoot: useRoot,
            windowEnd: windowEnd
        )
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(
                baseCommand,
                timeout: 30,
                privilege: .user,
                readOnly: !useRoot
            )
        )
        return
            raw
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    func fetchServiceDetails(host: HostConfig, serviceName: String, useRoot: Bool) async throws -> SystemdServiceDetails {
        let command = try HardenedCommandBuilder.serviceDetails(unit: serviceName, useRoot: useRoot)
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(
                command,
                timeout: 20,
                privilege: .user,
                readOnly: !useRoot
            )
        )
        guard let details = SystemdServiceDetailsPolicy.parse(raw) else {
            throw NSError(
                domain: "Nodex",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Service details were incomplete."]
            )
        }
        return details
    }

    func fetchServiceLogs(host: HostConfig, service: String, lines: Int, useRoot: Bool) async throws
        -> [LogEvent]
    {
        let validatedUnit = try SystemdUnitName(service, requireService: true).rawValue
        let safeLines = try BoundedRemoteInt.serviceLogLines(lines).value
        let baseCommand =
            "\(HardenedCommandBuilder.journalctl) -u \(try ShellArgument.quote(validatedUnit)) --output=json --no-pager --lines=\(safeLines)"
        let command = useRoot ? "sudo -n sh -c \(try ShellArgument.quote(baseCommand))" : baseCommand
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(
                command,
                timeout: 30,
                channel: .logs,
                privilege: .user,
                readOnly: !useRoot
            )
        )
        return try Parsers.parseJournalEvents(from: raw)
    }

    func fetchSupportBundleBase64(host: HostConfig, includeDocker: Bool) async throws -> String {
        let command = try SupportBundleCommandBuilder.archiveCommand(
            logLines: 800,
            includeDocker: includeDocker
        )
        // Not read-only: it writes a remote directory and archive, so a lost run is not sent again (D46).
        return try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(
                command,
                timeout: 90,
                channel: .logs,
                privilege: .user
            )
        )
    }

    func fetchLogExplorer(host: HostConfig, request: LogExplorerRequest, useRoot: Bool) async throws -> String {
        // The policy's command starts with journalctl; colour codes would end up in the log text.
        var command = "SYSTEMD_COLORS=0 " + (try LogExplorerPolicy.command(for: request))
        if useRoot {
            command = "sudo -n sh -c \(try ShellArgument.quote(command))"
        }
        return try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(command, timeout: 30, channel: .logs, privilege: .user, readOnly: !useRoot)
        )
    }

    func fetchProcessInspector(host: HostConfig, sort: NodexCore.ProcessSort, limit: Int) async throws -> String {
        let command = ProcessInspectorPolicy.listCommand(sort: sort, limit: limit)
        return try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(command, timeout: 20, channel: .ops, readOnly: true)
        )
    }

    func fetchStorageHealth(host: HostConfig) async throws -> StorageHealthReport {
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(StorageHealthPolicy.command, timeout: 45, channel: .ops, readOnly: true)
        )
        return StorageHealthPolicy.parse(raw)
    }

    func fetchSecurityUpdateReport(host: HostConfig) async throws -> SecurityUpdateReport {
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(SecurityUpdatePolicy.command, timeout: 45, channel: .ops, readOnly: true)
        )
        return SecurityUpdatePolicy.parse(raw)
    }

    func fetchAutoDiscoveryReport(host: HostConfig) async throws -> [DiscoveredWorkload] {
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(AutoDiscoveryPolicy.command, timeout: 30, channel: .ops, readOnly: true)
        )
        return AutoDiscoveryPolicy.discover(from: raw)
    }

    func runUptimeChecks(host: HostConfig, checks: [UptimeCheck]) async throws -> [UptimeCheckResult] {
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(UptimeCheckPolicy.command(for: checks), timeout: 45, channel: .ops, readOnly: true)
        )
        return UptimeCheckPolicy.parse(raw)
    }

    func fetchIntegrationMetrics(host: HostConfig) async throws -> [String: Double] {
        let command = """
        set +e
        printf '[PROMETHEUS]\\n'
        if command -v curl >/dev/null 2>&1; then curl -fsS --connect-timeout 2 --max-time 4 http://127.0.0.1:9100/metrics 2>/dev/null || true; fi
        printf '\\n[GLANCES]\\n'
        if command -v curl >/dev/null 2>&1; then curl -fsS --connect-timeout 2 --max-time 4 http://127.0.0.1:61208/api/4/all 2>/dev/null || true; fi
        printf '\\n[NETDATA]\\n'
        if command -v curl >/dev/null 2>&1; then curl -fsS --connect-timeout 2 --max-time 4 'http://127.0.0.1:19999/api/v1/data?chart=system.cpu&points=1' 2>/dev/null || true; fi
        """
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(command, timeout: 20, channel: .ops, readOnly: true)
        )
        let sections = Parsers.splitSections(raw: raw)
        var values = PrometheusTextParser.parse(sections["PROMETHEUS"] ?? "")
        values.merge(GlancesJSONParser.parse(sections["GLANCES"] ?? "")) { current, _ in current }
        values.merge(GlancesJSONParser.parse(sections["NETDATA"] ?? "")) { current, _ in current }
        return values
    }

    func fetchDockerLogExplorer(
        host: HostConfig,
        containerID: String,
        lines: Int,
        sinceMinutes: Int,
        search: String?,
        windowEnd: Date? = nil
    ) async throws -> String {
        let command = try DockerLogExplorerPolicy.command(
            runtime: runtimeBinary(for: host),
            container: containerID,
            lines: lines,
            sinceMinutes: sinceMinutes,
            search: search,
            windowEnd: windowEnd
        )
        let privilege: RemoteCommandPrivilege = host.capabilities?.dockerNeedsSudo == true ? .sudo : .user
        return try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(command, timeout: 30, channel: .logs, privilege: privilege, readOnly: true)
        )
    }

    func fetchDockerEvents(
        host: HostConfig,
        containerID: String,
        sinceMinutes: Int,
        windowEnd: Date? = nil
    ) async throws -> [DockerContainerEvent] {
        let command = try HardenedCommandBuilder.dockerEvents(
            binary: runtimeBinary(for: host),
            container: containerID,
            sinceMinutes: sinceMinutes,
            windowEnd: windowEnd
        )
        let privilege: RemoteCommandPrivilege = host.capabilities?.dockerNeedsSudo == true ? .sudo : .user
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(command, timeout: 30, channel: .logs, privilege: privilege, readOnly: true)
        )
        return await Task.detached(priority: .userInitiated) {
            Parsers.parseDockerEvents(raw: raw)
        }.value
    }

    /// Background-cycle variant of the health probe: one atomic composite
    /// command gathers exactly the facts the on-host rules need (CPU, memory,
    /// disk, failed services, ports, on-host HTTP, GPU). Command shape and
    /// parsing live in `BackgroundHostFactsPolicy` (NodexCore) under
    /// LogicChecks coverage. Throws when the device is locked (Keychain
    /// credential read fails inside SSH auth) — callers treat that as
    /// "no on-host facts this cycle", never as an error to surface.
    func fetchBackgroundHostFacts(
        host: HostConfig,
        rules: [HealthRule]
    ) async throws -> (facts: HealthFacts, coverage: BackgroundFactCoverage) {
        guard let command = try BackgroundHostFactsPolicy.command(for: rules) else {
            // Only reachable when no rule needs on-host data; callers guard on
            // a non-empty on-host rule list, and every rule kind maps to a
            // command section.
            return (HealthFacts(), .none)
        }
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(command, timeout: 25, channel: .ops, readOnly: true)
        )
        return BackgroundHostFactsPolicy.parse(raw)
    }

    func fetchHealthProbeFacts(host: HostConfig, rules: [HealthRule]) async throws -> HealthFacts {
        guard let command = try healthProbeCommand(for: rules) else {
            return HealthFacts()
        }
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(command, timeout: 30, channel: .ops, readOnly: true)
        )
        return parseHealthProbe(raw)
    }

    private func healthProbeCommand(for rules: [HealthRule]) throws -> String? {
        let ports = Set(
            rules.compactMap { rule -> Int? in
                guard case .portClosed(_, let port, _, let enabled) = rule, enabled else { return nil }
                return port
            }
        )
        let httpChecks = rules.compactMap { rule -> (name: String, url: String)? in
            guard case .httpCheck(_, let name, let url, _, let enabled) = rule, enabled else { return nil }
            return (name, url)
        }
        let needsGPU = rules.contains { rule in
            guard case .gpuThreshold(_, _, _, let enabled) = rule else { return false }
            return enabled
        }
        guard !ports.isEmpty || !httpChecks.isEmpty || needsGPU else { return nil }

        var command = """
        set +e
        printf '[PORTS]\\n'
        if command -v ss >/dev/null 2>&1; then
          ss -H -ltn 2>/dev/null | awk '{print $4}' | awk -F: '{print $NF}' | sort -nu
        elif command -v netstat >/dev/null 2>&1; then
          netstat -ltn 2>/dev/null | awk 'NR>2 {print $4}' | awk -F: '{print $NF}' | sort -nu
        fi
        """

        if !httpChecks.isEmpty {
            command += "\nprintf '[HTTP]\\n'\n"
            for check in httpChecks {
                command += """
                printf '%s\\t' \(try ShellArgument.quote(check.name))
                if command -v curl >/dev/null 2>&1; then
                  curl -fsS --connect-timeout 3 --max-time 5 \(try ShellArgument.quote(check.url)) >/dev/null && printf 'ok\\n' || printf 'fail\\n'
                elif command -v wget >/dev/null 2>&1; then
                  wget -q --timeout=5 --spider \(try ShellArgument.quote(check.url)) >/dev/null 2>&1 && printf 'ok\\n' || printf 'fail\\n'
                else
                  printf 'fail\\n'
                fi
                """
                command += "\n"
            }
        }

        if needsGPU {
            command += """
            printf '[GPU]\\n'
            if command -v nvidia-smi >/dev/null 2>&1; then
              nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits 2>/dev/null | head -n 1
            fi
            """
        }

        return command
    }

    private func parseHealthProbe(_ raw: String) -> HealthFacts {
        var section = ""
        var ports: Set<Int> = []
        var httpResults: [String: Bool] = [:]
        var gpuUsage: Double?

        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed == "[PORTS]" || trimmed == "[HTTP]" || trimmed == "[GPU]" {
                section = trimmed
                continue
            }

            switch section {
            case "[PORTS]":
                if let port = Int(trimmed) {
                    ports.insert(port)
                }
            case "[HTTP]":
                let parts = trimmed.split(separator: "\t", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    httpResults[parts[0]] = parts[1] == "ok"
                }
            case "[GPU]":
                if gpuUsage == nil, let value = Double(trimmed) {
                    gpuUsage = value
                }
            default:
                continue
            }
        }

        return HealthFacts(openPorts: ports, httpResults: httpResults, gpuUsage: gpuUsage)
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

    /// Streams through the view model's gated client, so a server held for a rejected credential or host key
    /// opens no connection (D42). A rejected credential or key, or the hold's refusal, ends the stream instead of
    /// retrying it; `onStop` hands that error to the view model.
    func startMonitoring(
        host: HostConfig,
        client: HostKeyGatedSSHClient,
        onStop: @escaping @Sendable (Error) async -> Void
    ) {
        cancelStream(resetSnapshot: true)
        streamTask = Task { [weak self] in
            guard let self else { return }
            await self.monitorLoop(host: host, client: client, onStop: onStop)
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

    private func monitorLoop(
        host: HostConfig,
        client: HostKeyGatedSSHClient,
        onStop: @Sendable (Error) async -> Void
    ) async {
        let command =
            "while true; do cat /proc/net/dev; printf '\\n__NDX_END__\\n'; sleep 0.5; done"

        while !Task.isCancelled {
            lastSnapshot = [:]
            var parser = NetworkStreamFrameParser(marker: "__NDX_END__", maxBufferedBytes: 256 * 1_024)
            do {
                let stream = try await client.executeStream(on: host, command: command)
                for try await chunk in stream {
                    if Task.isCancelled { break }
                    let snapshots = parser.appendString(chunk)
                    for snapshot in snapshots {
                        await processSnapshot(snapshot)
                    }
                }
            } catch {
                if Task.isCancelled { break }
                if Self.endsStream(error) {
                    for continuation in continuations.values { continuation.finish() }
                    continuations.removeAll()
                    await onStop(error)
                    return
                }
                Logger.network.error("Network stream error: \(error)")
            }

            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    /// Another connection would meet the same rejection, or the hold refuses it.
    private static func endsStream(_ error: Error) -> Bool {
        if error is HostKeyHoldRefusal { return true }
        switch error as? SSHError {
        case .authenticationFailed?, .hostKeyMismatch?, .hostKeyNotTrusted?: return true
        default: return false
        }
    }

    /// Clamped: counters come from the server, and a rate above Int64.max would trap on conversion.
    private static func bytesPerSecond(_ bytes: Int64, over seconds: TimeInterval) -> Int64 {
        let rate = Double(bytes) / seconds
        return rate < 9.2e18 ? Int64(rate) : Int64.max
    }

    private func processSnapshot(_ raw: String) async {
        let now = Date()
        var newRates: [String: (rx: Int64, tx: Int64)] = [:]
        var sawInterface = false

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
                let txBytes = Int64(stats[8]),
                rxBytes >= 0, txBytes >= 0
            else { continue }
            sawInterface = true

            if let previous = lastSnapshot[name] {
                let timeDiff = now.timeIntervalSince(previous.timestamp)
                if timeDiff > 0 {
                    let rxDiff = rxBytes - previous.rx
                    let txDiff = txBytes - previous.tx

                    if rxDiff >= 0 && txDiff >= 0 {
                        // Calculate rate per second
                        let rxRate = Self.bytesPerSecond(rxDiff, over: timeDiff)
                        let txRate = Self.bytesPerSecond(txDiff, over: timeDiff)
                        newRates[name] = (rx: rxRate, tx: txRate)
                    }
                }
            }

            lastSnapshot[name] = (rx: rxBytes, tx: txBytes, timestamp: now)
        }

        // A frame without a single readable interface is not a reading, so it never counts as live.
        guard sawInterface else { return }
        // Broadcast updates
        for continuation in continuations.values {
            continuation.yield(newRates)
        }
    }
}
