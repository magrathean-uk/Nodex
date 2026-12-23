import Foundation
import NodexCore

// MARK: - Monitoring Service

extension HostConfig {
    /// Capabilities currently expose docker vs podman. Path variants stay allowlisted in core policy.
    var containerRuntime: ContainerRuntimeBinary {
        (try? ContainerRuntimeBinary(discovered: capabilities?.isPodman == true ? "podman" : "docker")) ?? .docker
    }

    /// Nil when the sign-in account cannot list the containers with its own rights.
    var ownContainerRuntime: ContainerRuntimeBinary? {
        capabilities?.dockerNeedsSudo == true ? nil : containerRuntime
    }
}

actor MonitoringService {
    private let sshClient: any RemoteCommandExecutor

    init(sshClient: any RemoteCommandExecutor) {
        self.sshClient = sshClient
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
    ) async throws -> (SystemSnapshot, CPUSummary, Double?, String, String) {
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
    ) -> (SystemSnapshot, CPUSummary, Double?, String, String) {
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
            interfaces: interfaces
        )

        return (snapshot, cpuSummary, thermalTemp, raw, netDevRaw)
    }

    /// Always on its own channel: behind a firewall that drops outgoing traffic the lookup takes many seconds, and
    /// an action on the .ops shell would have to wait for it.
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
        let loaded = Parsers.parseServices(
            allRaw: sections["SERVICES"] ?? raw,
            failedRaw: sections["SERVICES_FAILED"]
        )
        return Parsers.addingInstalledServices(
            to: loaded,
            unitFiles: sections["SERVICES_INSTALLED"] ?? "",
            links: sections["SERVICES_LINKS"] ?? ""
        )
    }

    func fetchTemperatures(host: HostConfig) async throws -> SystemTemperatures {
        let raw = try await sshClient.execute(on: host, plan: SSHCommand.temperature.plan(timeout: 15, readOnly: true))
        // Off this actor, which every poll of every server goes through.
        return await Task.detached(priority: .userInitiated) {
            Parsers.parseTemperatures(from: raw)
        }.value
    }

    func fetchCapabilities(host: HostConfig) async throws -> ServerCapabilities {
        // Not read-only: its tmux probe creates and kills a session, so a lost run is not sent again (D46).
        let raw = try await sshClient.execute(on: host, plan: SSHCommand.capabilities.plan(timeout: 15))
        return Parsers.parseCapabilities(from: raw)
    }

    func fetchDockerContainers(host: HostConfig, access: ContainerAccess) async throws -> [DockerContainer] {
        let cmd = SSHCommand.dockerList(binary: host.containerRuntime.rawValue)
        let raw = try await sshClient.execute(
            on: host,
            plan: cmd.plan(timeout: 15, privilege: access.privilege, readOnly: true),
            sudoPassword: access.sudoPassword
        )
        return await Task.detached(priority: .userInitiated) {
            Parsers.parseDockerContainers(raw: raw)
        }.value
    }

    func fetchDockerStats(host: HostConfig, access: ContainerAccess) async throws -> [DockerContainerStats] {
        let cmd = SSHCommand.dockerStats(binary: host.containerRuntime.rawValue)
        let raw = try await sshClient.execute(
            on: host,
            plan: cmd.plan(timeout: 15, privilege: access.privilege, readOnly: true),
            sudoPassword: access.sudoPassword
        )
        return await Task.detached(priority: .userInitiated) {
            Parsers.parseDockerStats(raw: raw)
        }.value
    }

    func performDockerAction(
        host: HostConfig,
        action: DockerCommandAction,
        containerID: String,
        access: ContainerAccess
    ) async throws -> String {
        let cmd = SSHCommand.dockerAction(
            binary: host.containerRuntime.rawValue,
            action: action.rawValue,
            containerID: containerID
        )
        return try await sshClient.execute(
            on: host,
            plan: cmd.plan(timeout: ActionTimeoutPolicy.container(action: action), privilege: access.privilege),
            sudoPassword: access.sudoPassword
        )
    }

    /// How a journal read is sent. A root read is a sudo plan, so that the password unlocks sudo on the terminal that
    /// then runs the command: sudo keeps its ticket per terminal. A sudo plan is never sent twice (D46).
    private func journalPlan(
        _ command: String, timeout: TimeInterval, channel: RemoteCommandChannel = .ops, useRoot: Bool
    ) -> RemoteCommandPlan {
        RemoteCommandPlan.shell(
            command, timeout: timeout, channel: channel, privilege: useRoot ? .sudo : .user, readOnly: !useRoot)
    }

    func fetchRecentLogs(
        host: HostConfig, minutesBack: Int, lines: Int = 400, useRoot: Bool, sudoPassword: String? = nil,
        windowEnd: Date? = nil, failedUnits: [String] = []
    ) async throws -> JournalReading {
        let baseCommand = try HardenedCommandBuilder.recentJournalWindow(
            minutesBack: minutesBack,
            lines: lines,
            useRoot: false,
            windowEnd: windowEnd,
            failedUnits: failedUnits
        )
        let raw = try await sshClient.execute(
            on: host,
            plan: journalPlan(baseCommand, timeout: 30, useRoot: useRoot),
            sudoPassword: sudoPassword
        )
        return try Parsers.parseJournal(from: raw)
    }

    func fetchServiceJournal(host: HostConfig, serviceName: String, lines: Int, minutesBack: Int = 120, windowEnd: Date? = nil, useRoot: Bool, sudoPassword: String? = nil)
        async throws -> ServiceJournalPage
    {
        let baseCommand = try HardenedCommandBuilder.serviceJournalWindow(
            unit: serviceName,
            minutesBack: minutesBack,
            lines: lines,
            useRoot: false,
            windowEnd: windowEnd
        )
        let raw = try await sshClient.execute(
            on: host,
            plan: journalPlan(baseCommand, timeout: 30, useRoot: useRoot),
            sudoPassword: sudoPassword
        )
        return ServiceJournalPage(raw: LogText.withoutTerminalCodes(raw), limit: lines)
    }

    func fetchServiceDetails(host: HostConfig, serviceName: String, useRoot: Bool, sudoPassword: String? = nil)
        async throws -> SystemdServiceDetails
    {
        let command = try HardenedCommandBuilder.serviceDetails(unit: serviceName, useRoot: false)
        let raw = try await sshClient.execute(
            on: host,
            plan: journalPlan(command, timeout: 20, useRoot: useRoot),
            sudoPassword: sudoPassword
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

    func fetchServiceLogs(
        host: HostConfig, service: String, lines: Int, useRoot: Bool, sudoPassword: String? = nil
    ) async throws -> [LogEvent] {
        let validatedUnit = try SystemdUnitName(service, requireService: true).rawValue
        let safeLines = try BoundedRemoteInt.serviceLogLines(lines).value
        let baseCommand =
            "\(HardenedCommandBuilder.journalctl) -u \(try ShellArgument.quote(validatedUnit)) --output=json --no-pager --lines=\(safeLines)"
        let raw = try await sshClient.execute(
            on: host,
            plan: journalPlan(baseCommand, timeout: 30, channel: .logs, useRoot: useRoot),
            sudoPassword: sudoPassword
        )
        return try Parsers.parseJournalEvents(from: raw)
    }

    func fetchSupportBundleBase64(host: HostConfig, includeDocker: Bool) async throws -> String {
        let command = SupportBundleCommandBuilder.archiveCommand(includeDocker: includeDocker)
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

    /// The bundle's journal extract, as the server prints it; SupportBundleAttachmentPolicy redacts it.
    func fetchSupportBundleJournal(host: HostConfig) async throws -> String {
        let command = try SupportBundleCommandBuilder.journalCommand(logLines: 800)
        return try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(command, timeout: 30, channel: .logs, privilege: .user, readOnly: true)
        )
    }

    func fetchLogExplorer(
        host: HostConfig, request: LogExplorerRequest, useRoot: Bool, sudoPassword: String? = nil
    ) async throws -> String {
        let command = try LogExplorerPolicy.command(for: request)
        let raw = try await sshClient.execute(
            on: host,
            plan: journalPlan(command, timeout: 30, channel: .logs, useRoot: useRoot),
            sudoPassword: sudoPassword
        )
        return LogText.withoutTerminalCodes(raw)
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

    func fetchAutoDiscoveryReport(host: HostConfig) async throws -> AutoDiscoveryReport {
        let hostPart = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(AutoDiscoveryPolicy.hostCommand, timeout: 30, channel: .ops, readOnly: true)
        )
        // Only the container list needs the rights of the Docker screen; a refusal there leaves the rest valid.
        let privilege: RemoteCommandPrivilege = host.capabilities?.dockerNeedsSudo == true ? .sudo : .user
        let containerPart: String
        do {
            containerPart = try await sshClient.execute(
                on: host,
                plan: RemoteCommandPlan.shell(
                    AutoDiscoveryPolicy.containersCommand, timeout: 30, channel: .ops, privilege: privilege, readOnly: true)
            )
        } catch SSHError.commandFailed(_) where privilege == .sudo {
            containerPart = AutoDiscoveryPolicy.containersRefused
        } catch is RemoteCommandOutcomeUnknown {
            // A lost read changes nothing on the server; without its section the list counts as not checked.
            containerPart = ""
        }
        return AutoDiscoveryPolicy.discover(from: hostPart + "\n" + containerPart)
    }

    func runUptimeChecks(host: HostConfig, checks: [UptimeCheck]) async throws -> [UptimeCheckResult] {
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(
                UptimeCheckPolicy.command(for: checks), timeout: UptimeCheckPolicy.timeout(for: checks),
                channel: .ops, readOnly: true)
        )
        return UptimeCheckPolicy.parse(raw)
    }

    func fetchIntegrationMetrics(host: HostConfig) async throws -> IntegrationMetricsReport {
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(IntegrationMetricsPolicy.command, timeout: 20, channel: .ops, readOnly: true)
        )
        return IntegrationMetricsPolicy.parse(raw)
    }

    func fetchDockerLogExplorer(
        host: HostConfig,
        containerID: String,
        lines: Int,
        sinceMinutes: Int,
        search: String?,
        windowEnd: Date? = nil,
        access: ContainerAccess
    ) async throws -> String {
        let command = try DockerLogExplorerPolicy.command(
            runtime: host.containerRuntime,
            container: containerID,
            lines: lines,
            sinceMinutes: sinceMinutes,
            search: search,
            windowEnd: windowEnd
        )
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(command, timeout: 30, channel: .logs, privilege: access.privilege, readOnly: true),
            sudoPassword: access.sudoPassword
        )
        return LogText.withoutTerminalCodes(raw)
    }

    func fetchDockerEvents(
        host: HostConfig,
        containerID: String,
        sinceMinutes: Int,
        windowEnd: Date? = nil,
        access: ContainerAccess
    ) async throws -> [DockerContainerEvent] {
        let command = try HardenedCommandBuilder.dockerEvents(
            binary: host.containerRuntime,
            container: containerID,
            sinceMinutes: sinceMinutes,
            windowEnd: windowEnd
        )
        let raw = try await sshClient.execute(
            on: host,
            plan: RemoteCommandPlan.shell(command, timeout: 30, channel: .logs, privilege: access.privilege, readOnly: true),
            sudoPassword: access.sudoPassword
        )
        return await Task.detached(priority: .userInitiated) {
            Parsers.parseDockerEvents(raw: raw)
        }.value
    }

    /// The health probe for a connected server: one atomic composite
    /// command gathers exactly the facts the on-host rules need (CPU, memory,
    /// disk, failed services, ports, on-host HTTP, GPU, containers). Command shape and
    /// parsing live in `BackgroundHostFactsPolicy` (NodexCore) under
    /// LogicChecks coverage. The background cycle sends the same plan on a connection of
    /// its own (AppViewModel+BackgroundAlerts).
    func fetchBackgroundHostFacts(
        host: HostConfig,
        rules: [HealthRule]
    ) async throws -> (facts: HealthFacts, coverage: BackgroundFactCoverage) {
        guard let plan = try BackgroundHostFactsPolicy.plan(for: rules, containerRuntime: host.ownContainerRuntime) else {
            // No rule needs on-host data, or only container rules do and this
            // account cannot list the containers by itself.
            return (HealthFacts(), .none)
        }
        let raw = try await sshClient.execute(
            on: host,
            plan: plan
        )
        return BackgroundHostFactsPolicy.parse(raw)
    }
}
