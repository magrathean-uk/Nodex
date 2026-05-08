import Foundation

public struct SSHConfigForwardRule: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(bindHost ?? ""):\(bindPort)->\(targetHost):\(targetPort)" }
    public var bindHost: String?
    public var bindPort: Int
    public var targetHost: String
    public var targetPort: Int

    public init(bindHost: String? = nil, bindPort: Int, targetHost: String, targetPort: Int) {
        self.bindHost = bindHost
        self.bindPort = bindPort
        self.targetHost = targetHost
        self.targetPort = targetPort
    }
}

public struct SSHConfigHostCandidate: Codable, Equatable, Identifiable, Sendable {
    public var id: String { alias }
    public var alias: String
    public var hostname: String
    public var username: String?
    public var port: Int
    public var identityFile: String?
    public var proxyJump: String?
    public var localForwards: [SSHConfigForwardRule]

    public init(
        alias: String,
        hostname: String,
        username: String? = nil,
        port: Int = 22,
        identityFile: String? = nil,
        proxyJump: String? = nil,
        localForwards: [SSHConfigForwardRule] = []
    ) {
        self.alias = alias
        self.hostname = hostname
        self.username = username
        self.port = port
        self.identityFile = identityFile
        self.proxyJump = proxyJump
        self.localForwards = localForwards
    }
}

public enum SSHConfigImportPolicy {
    public static func parse(_ raw: String) -> [SSHConfigHostCandidate] {
        var hosts: [SSHConfigHostCandidate] = []
        var currentAliases: [String] = []
        var currentValues: [String: String] = [:]
        var currentForwards: [SSHConfigForwardRule] = []

        func flush() {
            guard !currentAliases.isEmpty else { return }
            for alias in currentAliases where isImportableAlias(alias) {
                let hostname = currentValues["hostname"] ?? alias
                let port = currentValues["port"].flatMap(Int.init).map { min(max($0, 1), 65_535) } ?? 22
                hosts.append(
                    SSHConfigHostCandidate(
                        alias: alias,
                        hostname: hostname,
                        username: currentValues["user"],
                        port: port,
                        identityFile: currentValues["identityfile"],
                        proxyJump: currentValues["proxyjump"],
                        localForwards: currentForwards
                    )
                )
            }
            currentAliases = []
            currentValues = [:]
            currentForwards = []
        }

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = stripComment(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard let keyPart = parts.first else { continue }
            let key = keyPart.lowercased()
            let value = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""

            if key == "host" {
                flush()
                let aliases = value.split(whereSeparator: { $0 == " " || $0 == "\t" })
                currentAliases = aliases.map { String($0) }
                continue
            }

            guard !currentAliases.isEmpty else { continue }
            switch key {
            case "hostname", "user", "port", "identityfile", "proxyjump":
                currentValues[key] = value
            case "localforward":
                if let forward = parseLocalForward(value) {
                    currentForwards.append(forward)
                }
            default:
                continue
            }
        }

        flush()
        return hosts
    }

    private static func isImportableAlias(_ alias: String) -> Bool {
        !alias.isEmpty && !alias.contains("*") && !alias.contains("?") && !alias.hasPrefix("!")
    }

    private static func stripComment(_ line: String) -> String {
        var inQuote = false
        var result = ""
        for character in line {
            if character == "\"" {
                inQuote.toggle()
            }
            if character == "#", !inQuote {
                break
            }
            result.append(character)
        }
        return result
    }

    private static func parseLocalForward(_ value: String) -> SSHConfigForwardRule? {
        let parts = value.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard parts.count >= 2 else { return nil }
        guard let bind = parseEndpoint(parts[0], defaultHost: nil),
              let target = parseEndpoint(parts[1], defaultHost: "127.0.0.1")
        else { return nil }
        return SSHConfigForwardRule(
            bindHost: bind.host,
            bindPort: bind.port,
            targetHost: target.host ?? "127.0.0.1",
            targetPort: target.port
        )
    }

    private static func parseEndpoint(_ value: String, defaultHost: String?) -> (host: String?, port: Int)? {
        let components = value.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if components.count == 1 {
            guard let port = Int(components[0]), (1...65_535).contains(port) else { return nil }
            return (defaultHost, port)
        }
        guard let portPart = components.last,
              let port = Int(portPart),
              (1...65_535).contains(port)
        else { return nil }
        let host = components.dropLast().joined(separator: ":")
        return (host.isEmpty ? defaultHost : host, port)
    }
}

public enum HealthRuleSeverity: String, Codable, Equatable, Sendable {
    case info
    case warning
    case critical
}

public enum HealthMetric: String, Codable, Equatable, Sendable {
    case cpu
    case memory
    case disk
}

public enum HealthRule: Codable, Equatable, Identifiable, Sendable {
    case threshold(id: UUID, metric: HealthMetric, warning: Double, critical: Double, enabled: Bool)
    case serviceFailed(id: UUID, serviceName: String, severity: HealthRuleSeverity, enabled: Bool)
    case portClosed(id: UUID, port: Int, severity: HealthRuleSeverity, enabled: Bool)
    case httpCheck(id: UUID, name: String, url: String, severity: HealthRuleSeverity, enabled: Bool)
    case gpuThreshold(id: UUID, warning: Double, critical: Double, enabled: Bool)

    public var id: UUID {
        switch self {
        case .threshold(let id, _, _, _, _),
             .serviceFailed(let id, _, _, _),
             .portClosed(let id, _, _, _),
             .httpCheck(let id, _, _, _, _),
             .gpuThreshold(let id, _, _, _):
            return id
        }
    }

    public var enabled: Bool {
        switch self {
        case .threshold(_, _, _, _, let enabled),
             .serviceFailed(_, _, _, let enabled),
             .portClosed(_, _, _, let enabled),
             .httpCheck(_, _, _, _, let enabled),
             .gpuThreshold(_, _, _, let enabled):
            return enabled
        }
    }
}

public struct HealthFacts: Equatable, Sendable {
    public var cpuUsage: Double?
    public var memoryUsage: Double?
    public var diskUsage: Double?
    public var failedServices: Set<String>
    public var openPorts: Set<Int>
    public var httpResults: [String: Bool]
    public var gpuUsage: Double?

    public init(
        cpuUsage: Double? = nil,
        memoryUsage: Double? = nil,
        diskUsage: Double? = nil,
        failedServices: Set<String> = [],
        openPorts: Set<Int> = [],
        httpResults: [String: Bool] = [:],
        gpuUsage: Double? = nil
    ) {
        self.cpuUsage = cpuUsage
        self.memoryUsage = memoryUsage
        self.diskUsage = diskUsage
        self.failedServices = failedServices
        self.openPorts = openPorts
        self.httpResults = httpResults
        self.gpuUsage = gpuUsage
    }
}

public struct HealthFinding: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var ruleID: UUID
    public var title: String
    public var message: String
    public var severity: HealthRuleSeverity

    public init(ruleID: UUID, title: String, message: String, severity: HealthRuleSeverity) {
        self.id = "\(ruleID.uuidString)|\(title)"
        self.ruleID = ruleID
        self.title = title
        self.message = message
        self.severity = severity
    }
}

public enum HealthRuleEngine {
    public static func evaluate(rules: [HealthRule], facts: HealthFacts) -> [HealthFinding] {
        rules.compactMap { rule in
            guard rule.enabled else { return nil }
            switch rule {
            case .threshold(let id, let metric, let warning, let critical, _):
                guard let value = value(for: metric, facts: facts), value >= warning else { return nil }
                let severity: HealthRuleSeverity = value >= critical ? .critical : .warning
                return HealthFinding(
                    ruleID: id,
                    title: "\(metric.rawValue.uppercased()) threshold",
                    message: "\(metric.rawValue.uppercased()) is \(format(value))%",
                    severity: severity
                )
            case .serviceFailed(let id, let serviceName, let severity, _):
                guard facts.failedServices.contains(serviceName) else { return nil }
                return HealthFinding(
                    ruleID: id,
                    title: "Service failed: \(serviceName)",
                    message: "\(serviceName) is in failed state.",
                    severity: severity
                )
            case .portClosed(let id, let port, let severity, _):
                guard !facts.openPorts.contains(port) else { return nil }
                return HealthFinding(
                    ruleID: id,
                    title: "Expected port \(port) is closed",
                    message: "No listener was reported for TCP port \(port).",
                    severity: severity
                )
            case .httpCheck(let id, let name, _, let severity, _):
                guard facts.httpResults[name] == false else { return nil }
                return HealthFinding(
                    ruleID: id,
                    title: "HTTP check failed: \(name)",
                    message: "\(name) did not return a healthy response.",
                    severity: severity
                )
            case .gpuThreshold(let id, let warning, let critical, _):
                guard let value = facts.gpuUsage, value >= warning else { return nil }
                let severity: HealthRuleSeverity = value >= critical ? .critical : .warning
                return HealthFinding(
                    ruleID: id,
                    title: "GPU threshold",
                    message: "GPU usage is \(format(value))%",
                    severity: severity
                )
            }
        }
    }

    private static func value(for metric: HealthMetric, facts: HealthFacts) -> Double? {
        switch metric {
        case .cpu: return facts.cpuUsage
        case .memory: return facts.memoryUsage
        case .disk: return facts.diskUsage
        }
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.1f", value)
    }
}

public enum SupportBundleCommandBuilder {
    public static func archiveCommand(logLines: Int, includeDocker: Bool) throws -> String {
        let count = try BoundedRemoteInt.recentJournalLines(logLines).value
        let dockerBlock = includeDocker
            ? """
              if command -v docker >/dev/null 2>&1; then
                docker ps -a > "$d/docker-ps.txt" 2>&1 || true
                docker stats --no-stream > "$d/docker-stats.txt" 2>&1 || true
              elif command -v podman >/dev/null 2>&1; then
                podman ps -a > "$d/podman-ps.txt" 2>&1 || true
                podman stats --no-stream > "$d/podman-stats.txt" 2>&1 || true
              fi
              """
            : "true"

        return """
        set -eu
        d="$(mktemp -d)"
        trap 'rm -rf "$d"' EXIT
        umask 077
        {
          printf 'generated_at='; date -u +%Y-%m-%dT%H:%M:%SZ
          printf 'kernel='; uname -a 2>/dev/null || true
          printf 'uptime='; cat /proc/uptime 2>/dev/null || true
        } > "$d/manifest.txt"
        cat /etc/os-release > "$d/os-release.txt" 2>&1 || true
        cat /proc/meminfo > "$d/meminfo.txt" 2>&1 || true
        df -hPT > "$d/df.txt" 2>&1 || true
        systemctl --failed --type=service --no-pager > "$d/systemd-failed.txt" 2>&1 || true
        journalctl --no-pager --lines=\(count) > "$d/journal.txt" 2>&1 || true
        \(dockerBlock)
        tar -czf "$d/nodex-support.tgz" -C "$d" .
        base64 < "$d/nodex-support.tgz"
        """
    }
}

public enum QuickCommandSnippetMode: String, Codable, CaseIterable, Sendable {
    case insertOnly
    case sendWithConfirmation
}

public struct QuickCommandSnippet: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var command: String
    public var mode: QuickCommandSnippetMode

    public init(id: UUID = UUID(), title: String, command: String, mode: QuickCommandSnippetMode) {
        self.id = id
        self.title = title
        self.command = command
        self.mode = mode
    }
}

public enum QuickCommandSnippetPolicy {
    public static func normalized(_ snippet: QuickCommandSnippet) -> QuickCommandSnippet {
        QuickCommandSnippet(
            id: snippet.id,
            title: snippet.title.trimmingCharacters(in: .whitespacesAndNewlines),
            command: snippet.command.trimmingCharacters(in: .whitespacesAndNewlines),
            mode: snippet.mode
        )
    }

    public static func validate(_ snippet: QuickCommandSnippet) -> String? {
        let value = normalized(snippet)
        guard !value.title.isEmpty else { return "Title is required." }
        guard value.title.count <= 80 else { return "Title is too long." }
        guard !value.command.isEmpty else { return "Command is required." }
        guard value.command.utf8.count <= 4_096 else { return "Command is too long." }
        guard !value.command.unicodeScalars.contains(where: { $0.value == 0 }) else {
            return "Command contains unsupported control characters."
        }
        return nil
    }
}

public struct NetworkStreamFrameParser: Sendable {
    private let marker: Data
    private let maxBufferedBytes: Int
    private var buffer = Data()
    public private(set) var wasTrimmed = false

    public init(marker: String, maxBufferedBytes: Int) {
        self.marker = Data(marker.utf8)
        self.maxBufferedBytes = max(1, maxBufferedBytes)
    }

    public var bufferedByteCount: Int { buffer.count }

    public mutating func append(_ data: Data) -> [String] {
        guard !data.isEmpty else { return [] }
        buffer.append(data)
        var frames: [String] = []
        while let range = buffer.range(of: marker) {
            let frame = buffer[..<range.lowerBound]
            frames.append(String(decoding: frame, as: UTF8.self))
            buffer.removeSubrange(..<range.upperBound)
        }
        if buffer.count > maxBufferedBytes {
            buffer = buffer.suffix(maxBufferedBytes)
            wasTrimmed = true
        }
        return frames
    }

    public mutating func appendString(_ string: String) -> [String] {
        append(Data(string.utf8))
    }
}

public struct CommandMetricSample: Codable, Equatable, Sendable {
    public var label: String
    public var duration: TimeInterval
    public var outputBytes: Int
    public var timedOut: Bool
    public var fallbackUsed: Bool
    public var timestamp: Date

    public init(
        label: String,
        duration: TimeInterval,
        outputBytes: Int,
        timedOut: Bool,
        fallbackUsed: Bool,
        timestamp: Date
    ) {
        self.label = label
        self.duration = duration
        self.outputBytes = outputBytes
        self.timedOut = timedOut
        self.fallbackUsed = fallbackUsed
        self.timestamp = timestamp
    }
}

public struct CommandMetricsSummary: Equatable, Sendable {
    public var totalCommands: Int
    public var averageDuration: TimeInterval
    public var fallbackCount: Int
    public var timeoutCount: Int
}

public struct CommandMetricsRecorder: Sendable {
    public private(set) var recent: [CommandMetricSample] = []
    private let maxEntries: Int

    public init(maxEntries: Int = 200) {
        self.maxEntries = max(1, maxEntries)
    }

    public mutating func record(_ sample: CommandMetricSample) {
        recent.append(sample)
        if recent.count > maxEntries {
            recent.removeFirst(recent.count - maxEntries)
        }
    }

    public var summary: CommandMetricsSummary {
        guard !recent.isEmpty else {
            return CommandMetricsSummary(totalCommands: 0, averageDuration: 0, fallbackCount: 0, timeoutCount: 0)
        }
        return CommandMetricsSummary(
            totalCommands: recent.count,
            averageDuration: recent.map(\.duration).reduce(0, +) / Double(recent.count),
            fallbackCount: recent.filter(\.fallbackUsed).count,
            timeoutCount: recent.filter(\.timedOut).count
        )
    }
}

public enum AppLockPolicy {
    public static func shouldLock(
        enabled: Bool,
        backgroundedAt: Date?,
        now: Date = .now,
        graceSeconds: TimeInterval = 30
    ) -> Bool {
        guard enabled, let backgroundedAt else { return false }
        return now.timeIntervalSince(backgroundedAt) >= max(0, graceSeconds)
    }
}

public enum LogExplorerSeverity: String, Codable, CaseIterable, Sendable {
    case info
    case warning
    case critical

    var journalPriority: String {
        switch self {
        case .info: return "info"
        case .warning: return "warning"
        case .critical: return "crit"
        }
    }
}

public struct LogExplorerRequest: Codable, Equatable, Sendable {
    public var minutesBack: Int
    public var lines: Int
    public var severity: LogExplorerSeverity?
    public var service: String?
    public var search: String?

    public init(
        minutesBack: Int,
        lines: Int,
        severity: LogExplorerSeverity? = nil,
        service: String? = nil,
        search: String? = nil
    ) {
        self.minutesBack = minutesBack
        self.lines = lines
        self.severity = severity
        self.service = service
        self.search = search
    }
}

public enum LogExplorerPolicy {
    public static func command(for request: LogExplorerRequest) throws -> String {
        let lookback = try BoundedRemoteInt.journalLookbackMinutes(request.minutesBack).value
        let count = try BoundedRemoteInt(valueClamped: request.lines, field: "Journal lines", min: 1, max: 2_000)
        var command = "journalctl --since='-\(lookback) minutes' --no-pager --output=short-iso --lines=\(count.value)"
        if let severity = request.severity {
            command += " -p \(severity.journalPriority)"
        }
        if let service = request.service?.trimmingCharacters(in: .whitespacesAndNewlines), !service.isEmpty {
            let unit = try SystemdUnitName(service, requireService: true)
            command += " -u \(try ShellArgument.quote(unit.rawValue))"
        }
        if let search = request.search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            guard search.count <= 120 else { throw CommandSafetyError.tooLong("log search", max: 120) }
            command += " | grep -i -- \(try ShellArgument.quote(search, field: "log search")) || true"
        }
        return command
    }
}

public enum ProcessSort: String, Codable, CaseIterable, Sendable {
    case cpu
    case memory
    case pid

    var psSortToken: String {
        switch self {
        case .cpu: return "-%cpu"
        case .memory: return "-%mem"
        case .pid: return "pid"
        }
    }
}

public enum ProcessInspectorPolicyError: Error, Equatable, Sendable {
    case invalidPID
    case invalidPriority
}

public enum ProcessInspectorPolicy {
    public static func listCommand(sort: ProcessSort, limit: Int) -> String {
        let clamped = max(5, min(limit, 200))
        return "ps -eo pid,ppid,user,%cpu,%mem,stat,etime,comm,args --sort=\(sort.psSortToken) | head -n \(clamped + 1)"
    }

    public static func reniceCommand(pid: Int, priority: Int) throws -> String {
        try validatePID(pid)
        guard (-20...19).contains(priority) else { throw ProcessInspectorPolicyError.invalidPriority }
        return "renice -n \(priority) -p \(pid)"
    }

    public static func openFilesCommand(pid: Int, limit: Int) throws -> String {
        try validatePID(pid)
        let clamped = max(1, min(limit, 200))
        return "lsof -p \(pid) 2>/dev/null | head -n \(clamped)"
    }

    public static func socketsCommand(pid: Int) throws -> String {
        try validatePID(pid)
        return "ss -tpn 2>/dev/null | grep -E 'pid=\(pid),' || true"
    }

    private static func validatePID(_ pid: Int) throws {
        guard (1...4_194_304).contains(pid) else { throw ProcessInspectorPolicyError.invalidPID }
    }
}

public enum LinuxMonitorSeverity: String, Codable, Equatable, Sendable {
    case info
    case warning
    case critical
}

public struct LinuxMonitorFinding: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var message: String
    public var severity: LinuxMonitorSeverity

    public init(title: String, message: String, severity: LinuxMonitorSeverity) {
        self.id = "\(severity.rawValue)|\(title)|\(message)"
        self.title = title
        self.message = message
        self.severity = severity
    }
}

public struct StorageHealthReport: Equatable, Sendable {
    public var findings: [LinuxMonitorFinding]

    public init(findings: [LinuxMonitorFinding]) {
        self.findings = findings
    }
}

public enum StorageHealthPolicy {
    public static var command: String {
        """
        set +e
        printf '[DF]\\n'; df -B1 -PT 2>/dev/null || true
        printf '\\n[INODES]\\n'; df -Pi 2>/dev/null || true
        printf '\\n[SMART]\\n'
        for d in /dev/sd? /dev/nvme?n?; do
          [ -e "$d" ] || continue
          if command -v smartctl >/dev/null 2>&1; then smartctl -H "$d" 2>/dev/null | sed "s#^#$d: #"; fi
          if command -v nvme >/dev/null 2>&1 && printf '%s' "$d" | grep -q nvme; then nvme smart-log "$d" 2>/dev/null | sed "s#^#$d: #"; fi
        done
        printf '\\n[RAID]\\n'; cat /proc/mdstat 2>/dev/null || true
        printf '\\n[FILESYSTEM]\\n'; dmesg 2>/dev/null | grep -Ei 'ext4|xfs|btrfs|zfs|i/o error|filesystem error' | tail -n 60 || true
        """
    }

    public static func parse(_ raw: String) -> StorageHealthReport {
        let sections = splitSections(raw)
        var findings: [LinuxMonitorFinding] = []

        for line in (sections["DF"] ?? "").split(separator: "\n").dropFirst() {
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 7, let percent = percentValue(parts[5]), percent >= 90 else { continue }
            findings.append(.init(title: "Low disk space", message: "\(parts[6]) is \(percent)% full.", severity: percent >= 97 ? .critical : .warning))
        }

        for line in (sections["INODES"] ?? "").split(separator: "\n").dropFirst() {
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 6, let percent = percentValue(parts[4]), percent >= 90 else { continue }
            findings.append(.init(title: "Low inode headroom", message: "\(parts[5]) uses \(percent)% of inodes.", severity: percent >= 97 ? .critical : .warning))
        }

        for line in (sections["SMART"] ?? "").split(separator: "\n") {
            let lower = line.lowercased()
            if lower.contains("failed") || lower.contains("critical warning") && !lower.contains(": 0") {
                findings.append(.init(title: "SMART failure", message: String(line), severity: .critical))
            }
        }

        let raid = sections["RAID"] ?? ""
        if raid.contains("[U_]") || raid.contains("[_U]") || raid.lowercased().contains("recovery") {
            findings.append(.init(title: "RAID degraded", message: "RAID state needs attention.", severity: .critical))
        }

        if (sections["FILESYSTEM"] ?? "").localizedCaseInsensitiveContains("error") {
            findings.append(.init(title: "Filesystem errors", message: "Kernel log contains filesystem errors.", severity: .warning))
        }

        return StorageHealthReport(findings: findings)
    }
}

public struct SecurityUpdateReport: Equatable, Sendable {
    public var pendingUpdates: Int
    public var rebootRequired: Bool
    public var openPorts: [Int]
    public var failedLoginCount: Int
    public var findings: [LinuxMonitorFinding]
}

public enum SecurityUpdatePolicy {
    public static var command: String {
        """
        set +e
        printf '[UPDATES]\\n'
        if command -v apt >/dev/null 2>&1; then apt list --upgradable 2>/dev/null | tail -n +2
        elif command -v dnf >/dev/null 2>&1; then dnf check-update 2>/dev/null || true
        elif command -v zypper >/dev/null 2>&1; then zypper list-updates 2>/dev/null || true
        elif command -v pacman >/dev/null 2>&1; then pacman -Qu 2>/dev/null || true
        fi
        printf '\\n[PORTS]\\n'
        if command -v ss >/dev/null 2>&1; then ss -H -ltn 2>/dev/null; else netstat -ltn 2>/dev/null || true; fi
        printf '\\n[SSH_FAILURES]\\n'; journalctl -u ssh -u sshd --since='-24 hours' --no-pager 2>/dev/null | grep -Ei 'failed password|invalid user' | tail -n 100 || true
        printf '\\n[REBOOT]\\n'; [ -f /var/run/reboot-required ] && printf 'required\\n' || true
        """
    }

    public static func parse(_ raw: String) -> SecurityUpdateReport {
        let sections = splitSections(raw)
        let pending = (sections["UPDATES"] ?? "")
            .split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .count
        let ports = Set(
            (sections["PORTS"] ?? "")
                .split(separator: "\n")
                .compactMap { listeningPort(String($0)) }
        )
        let failedLogins = (sections["SSH_FAILURES"] ?? "")
            .split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .count
        let reboot = (sections["REBOOT"] ?? "").localizedCaseInsensitiveContains("required")
        var findings: [LinuxMonitorFinding] = []
        if pending > 0 {
            findings.append(.init(title: "Pending updates", message: "\(pending) package update\(pending == 1 ? "" : "s") available.", severity: pending >= 20 ? .critical : .warning))
        }
        if reboot {
            findings.append(.init(title: "Reboot required", message: "A package or kernel update requested reboot.", severity: .warning))
        }
        if failedLogins > 0 {
            findings.append(.init(title: "SSH login failures", message: "\(failedLogins) failed SSH login event\(failedLogins == 1 ? "" : "s") in the last day.", severity: failedLogins >= 10 ? .critical : .warning))
        }
        return SecurityUpdateReport(
            pendingUpdates: pending,
            rebootRequired: reboot,
            openPorts: ports.sorted(),
            failedLoginCount: failedLogins,
            findings: findings
        )
    }
}

public enum DiscoveredWorkloadKind: String, Codable, Equatable, Sendable {
    case web
    case database
    case cache
    case container
    case service
    case queue
}

public struct DiscoveredWorkload: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(kind.rawValue)|\(name)" }
    public var kind: DiscoveredWorkloadKind
    public var name: String
    public var detail: String

    public init(kind: DiscoveredWorkloadKind, name: String, detail: String = "") {
        self.kind = kind
        self.name = name
        self.detail = detail
    }
}

public enum AutoDiscoveryPolicy {
    public static var command: String {
        """
        set +e
        printf '[SERVICES]\\n'; systemctl list-units --type=service --state=running --no-legend --no-pager 2>/dev/null || true
        printf '\\n[CONTAINERS]\\n'
        if command -v docker >/dev/null 2>&1; then docker ps --format '{{json .}}' 2>/dev/null
        elif command -v podman >/dev/null 2>&1; then podman ps --format '{{json .}}' 2>/dev/null
        fi
        printf '\\n[PORTS]\\n'; if command -v ss >/dev/null 2>&1; then ss -H -ltn 2>/dev/null | awk '{print $4}'; fi
        printf '\\n[PROCESSES]\\n'; ps -eo pid,comm,args --no-headers 2>/dev/null | head -n 300 || true
        """
    }

    public static func discover(from raw: String) -> [DiscoveredWorkload] {
        let sections = splitSections(raw)
        var result: [DiscoveredWorkload] = []
        func add(_ kind: DiscoveredWorkloadKind, _ name: String, _ detail: String = "") {
            let item = DiscoveredWorkload(kind: kind, name: name, detail: detail)
            if !result.contains(where: { $0.id == item.id }) { result.append(item) }
        }

        let joined = sections.values.joined(separator: "\n").lowercased()
        for (needle, kind, name) in [
            ("nginx", DiscoveredWorkloadKind.web, "nginx"),
            ("apache", .web, "apache"),
            ("postgres", .database, "postgresql"),
            ("mysql", .database, "mysql"),
            ("mariadb", .database, "mariadb"),
            ("redis", .cache, "redis"),
            ("rabbitmq", .queue, "rabbitmq")
        ] where joined.contains(needle) {
            add(kind, name)
        }

        for line in (sections["CONTAINERS"] ?? "").split(separator: "\n") {
            let text = String(line)
            if let project = label("com.docker.compose.project", in: text),
               let service = label("com.docker.compose.service", in: text) {
                add(.container, "\(project)/\(service)", "Compose")
            } else if let name = jsonString("Names", in: text) {
                add(.container, name.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            }
        }
        return result.sorted { $0.name < $1.name }
    }
}

public enum AnomalyBaselinePolicy {
    public static func evaluate(metric: String, samples: [Double], current: Double) -> LinuxMonitorFinding? {
        let clean = samples.filter(\.isFinite)
        guard clean.count >= 8, current.isFinite else { return nil }
        let mean = clean.reduce(0, +) / Double(clean.count)
        let variance = clean.map { pow($0 - mean, 2) }.reduce(0, +) / Double(clean.count)
        let stddev = max(sqrt(variance), 0.1)
        let delta = abs(current - mean)
        guard delta >= max(10, abs(mean) * 0.25) else { return nil }
        let z = delta / stddev
        guard z >= 4 else { return nil }
        let label = metric.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = "\(label.isEmpty ? "Metric" : label.uppercased()) anomaly"
        return LinuxMonitorFinding(
            title: title,
            message: "\(label.isEmpty ? "Metric" : label) is \(formatMonitorNumber(current)); normal is \(formatMonitorNumber(mean)).",
            severity: z >= 6 ? .critical : .warning
        )
    }
}

public enum UptimeCheck: Codable, Equatable, Identifiable, Sendable {
    case http(id: UUID, name: String, url: String, expectedStatus: Int, enabled: Bool)
    case tcp(id: UUID, name: String, host: String, port: Int, enabled: Bool)
    case dns(id: UUID, name: String, host: String, resolver: String?, enabled: Bool)
    case ping(id: UUID, name: String, host: String, enabled: Bool)

    public var id: UUID {
        switch self {
        case .http(let id, _, _, _, _),
             .tcp(let id, _, _, _, _),
             .dns(let id, _, _, _, _),
             .ping(let id, _, _, _):
            return id
        }
    }

    var enabled: Bool {
        switch self {
        case .http(_, _, _, _, let enabled),
             .tcp(_, _, _, _, let enabled),
             .dns(_, _, _, _, let enabled),
             .ping(_, _, _, let enabled):
            return enabled
        }
    }
}

public struct UptimeCheckResult: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(kind)|\(name)" }
    public var kind: String
    public var name: String
    public var isUp: Bool
    public var detail: String
}

public enum UptimeCheckPolicy {
    public static func command(for checks: [UptimeCheck]) -> String {
        var http = ""
        var tcp = ""
        var dns = ""
        var ping = ""

        for check in checks where check.enabled {
            switch check {
            case .http(_, let name, let url, let expected, _):
                http += """
                code=$(curl -k -L -s -o /dev/null -w '%{http_code}' --connect-timeout 3 --max-time 8 \(shellQuoteLossy(url)) 2>/dev/null || printf 000)
                [ "$code" = "\(max(100, min(expected, 599)))" ] && state=ok || state=fail
                printf '%s\\t%s\\t%s\\n' \(shellQuoteLossy(name)) "$code" "$state"

                """
            case .tcp(_, let name, let host, let port, _):
                let clamped = max(1, min(port, 65_535))
                tcp += """
                if command -v nc >/dev/null 2>&1; then
                  nc -z -w 3 \(shellQuoteLossy(host)) \(clamped) >/dev/null 2>&1 && state=ok || state=fail
                else
                  timeout 3 bash -c ': >/dev/tcp/$1/$2' -- \(shellQuoteLossy(host)) \(clamped) >/dev/null 2>&1 && state=ok || state=fail
                fi
                printf '%s\\t%s\\n' \(shellQuoteLossy(name)) "$state"

                """
            case .dns(_, let name, let host, let resolver, _):
                let resolverPart = resolver?.isEmpty == false ? " @\(resolver!)" : ""
                dns += """
                (dig +short +time=3 +tries=1 \(shellQuoteLossy(host))\(resolverPart) 2>/dev/null | grep -q . || getent hosts \(shellQuoteLossy(host)) >/dev/null 2>&1) && state=ok || state=fail
                printf '%s\\t%s\\n' \(shellQuoteLossy(name)) "$state"

                """
            case .ping(_, let name, let host, _):
                ping += """
                ping -c 1 -W 3 \(shellQuoteLossy(host)) >/dev/null 2>&1 && state=ok || state=fail
                printf '%s\\t%s\\n' \(shellQuoteLossy(name)) "$state"

                """
            }
        }

        return """
        set +e
        printf '[HTTP]\\n'
        \(http.isEmpty ? "true" : http)
        printf '[TCP]\\n'
        \(tcp.isEmpty ? "true" : tcp)
        printf '[DNS]\\n'
        \(dns.isEmpty ? "true" : dns)
        printf '[PING]\\n'
        \(ping.isEmpty ? "true" : ping)
        """
    }

    public static func parse(_ raw: String) -> [UptimeCheckResult] {
        let sections = splitSections(raw)
        var results: [UptimeCheckResult] = []
        for (section, kind) in [("HTTP", "http"), ("TCP", "tcp"), ("DNS", "dns"), ("PING", "ping")] {
            for line in (sections[section] ?? "").split(separator: "\n") {
                let parts = line.split(separator: "\t").map(String.init)
                guard parts.count >= 2 else { continue }
                if section == "HTTP", parts.count >= 3 {
                    results.append(.init(kind: kind, name: parts[0], isUp: parts[2] == "ok", detail: parts[1]))
                } else {
                    results.append(.init(kind: kind, name: parts[0], isUp: parts[1] == "ok", detail: parts[1]))
                }
            }
        }
        return results
    }
}

public enum PrometheusTextParser {
    public static func parse(_ raw: String) -> [String: Double] {
        var result: [String: Double] = [:]
        for line in raw.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let parts = trimmed.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2, let value = Double(parts[1]) else { continue }
            let key = parts[0].split(separator: "{", maxSplits: 1).first.map(String.init) ?? String(parts[0])
            result[key] = value
        }
        return result
    }
}

public enum GlancesJSONParser {
    public static func parse(_ raw: String) -> [String: Double] {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        var result: [String: Double] = [:]
        flatten(object, prefix: "", into: &result)
        return result
    }

    private static func flatten(_ object: [String: Any], prefix: String, into result: inout [String: Double]) {
        for (key, value) in object {
            let path = prefix.isEmpty ? key : "\(prefix).\(key)"
            if let number = value as? NSNumber {
                result[path] = number.doubleValue
            } else if let nested = value as? [String: Any] {
                flatten(nested, prefix: path, into: &result)
            }
        }
    }
}

public enum DockerLogExplorerPolicy {
    public static func command(
        runtime: ContainerRuntimeBinary,
        container: String,
        lines: Int,
        sinceMinutes: Int,
        search: String? = nil
    ) throws -> String {
        let ref = try DockerObjectReference(container)
        let lineCount = BoundedRemoteInt.clamped(lines, min: 1, max: 2_000).value
        let since = BoundedRemoteInt.clamped(sinceMinutes, min: 1, max: 1_440).value
        var command = "\(runtime.shellToken) logs --tail \(lineCount) --since \(since)m --timestamps \(try ShellArgument.quote(ref.rawValue)) 2>&1"
        if let search = search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            guard search.count <= 120 else { throw CommandSafetyError.tooLong("Docker log search", max: 120) }
            command += " | grep -i -- \(try ShellArgument.quote(search, field: "Docker log search")) || true"
        }
        return command
    }
}

public enum WidgetSnapshotPolicy {
    public static func snapshot(
        serverName: String,
        cpu: Double,
        memory: Double,
        disk: Double,
        alerts: Int,
        updatedAt: Date
    ) -> [String: Any] {
        [
            "serverName": serverName,
            "cpu": max(0, min(cpu, 100)),
            "memory": max(0, min(memory, 100)),
            "disk": max(0, min(disk, 100)),
            "alerts": max(0, alerts),
            "updatedAt": updatedAt.timeIntervalSince1970
        ]
    }
}

public struct ShortcutCatalogAction: Codable, Equatable, Identifiable, Sendable {
    public var id: String { identifier }
    public var identifier: String
    public var title: String

    public init(identifier: String, title: String) {
        self.identifier = identifier
        self.title = title
    }
}

public enum ShortcutCatalogPolicy {
    public static func defaultActions() -> [ShortcutCatalogAction] {
        [
            .init(identifier: "nodex.refresh", title: "Refresh Server"),
            .init(identifier: "nodex.runHealthChecks", title: "Run Health Checks"),
            .init(identifier: "nodex.openLogs", title: "Open Logs"),
            .init(identifier: "nodex.createSupportBundle", title: "Create Support Bundle")
        ]
    }
}

private extension BoundedRemoteInt {
    init(valueClamped value: Int, field: String, min: Int, max: Int) throws {
        try self.init(Swift.min(Swift.max(value, min), max), field: field, min: min, max: max)
    }
}

private func splitSections(_ raw: String) -> [String: String] {
    var result: [String: String] = [:]
    var key: String?
    var buffer: [String] = []
    func flush() {
        guard let key else { return }
        result[key] = buffer.joined(separator: "\n")
    }
    for line in raw.split(separator: "\n", omittingEmptySubsequences: false) {
        let value = String(line)
        if value.hasPrefix("[") && value.hasSuffix("]") {
            flush()
            key = String(value.dropFirst().dropLast())
            buffer = []
        } else {
            buffer.append(value)
        }
    }
    flush()
    return result
}

private func percentValue(_ raw: String) -> Int? {
    Int(raw.replacingOccurrences(of: "%", with: ""))
}

private func listeningPort(_ line: String) -> Int? {
    guard let portPart = line.split(whereSeparator: \.isWhitespace)
        .map(String.init)
        .last(where: { $0.contains(":") })?
        .split(separator: ":")
        .last
    else { return nil }
    return Int(portPart)
}

private func label(_ key: String, in text: String) -> String? {
    let prefix = "\(key)="
    guard let range = text.range(of: prefix) else { return nil }
    let rest = text[range.upperBound...]
    let end = rest.firstIndex(where: { $0 == "," || $0 == "\"" }) ?? rest.endIndex
    let value = rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
}

private func jsonString(_ key: String, in text: String) -> String? {
    guard let data = text.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let value = object[key] as? String,
          !value.isEmpty
    else { return nil }
    return value
}

private func formatMonitorNumber(_ value: Double) -> String {
    String(format: "%.1f", value)
}

private func shellQuoteLossy(_ raw: String) -> String {
    "'" + raw.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
}
