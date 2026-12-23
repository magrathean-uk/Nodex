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

public enum HealthRulePackID: String, Codable, CaseIterable, Sendable {
    case baseline
    case webStack
    case dockerHost
    case gpuWorker
}

public struct HealthRulePack: Identifiable, Equatable, Sendable {
    public var id: HealthRulePackID
    public var title: String
    public var subtitle: String
    public var rules: [HealthRule]

    public init(id: HealthRulePackID, title: String, subtitle: String, rules: [HealthRule]) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.rules = rules
    }
}

public struct HealthRuleTargetServer: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var displayName: String
    public var groupName: String?
    public var tags: [String]

    public init(id: UUID, displayName: String, groupName: String?, tags: [String]) {
        self.id = id
        self.displayName = displayName
        self.groupName = groupName
        self.tags = tags
    }
}

public enum HealthRuleBulkTargetKind: Equatable, Sendable {
    case currentServer
    case group(String)
    case tag(String)
}

public struct HealthRuleBulkTarget: Identifiable, Equatable, Sendable {
    public var kind: HealthRuleBulkTargetKind
    public var title: String
    public var subtitle: String
    public var serverIDs: [UUID]

    public init(kind: HealthRuleBulkTargetKind, title: String, subtitle: String, serverIDs: [UUID]) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.serverIDs = serverIDs
    }

    public var id: String {
        switch kind {
        case .currentServer:
            return "current"
        case .group(let name):
            return "group:\(name)"
        case .tag(let tag):
            return "tag:\(tag)"
        }
    }
}

public enum HealthRuleBulkApplyPolicy {
    public static func availableTargets(
        selectedServerID: UUID?,
        servers: [HealthRuleTargetServer]
    ) -> [HealthRuleBulkTarget] {
        guard let selectedServerID,
              let selectedServer = servers.first(where: { $0.id == selectedServerID })
        else {
            return []
        }

        var targets: [HealthRuleBulkTarget] = [
            HealthRuleBulkTarget(
                kind: .currentServer,
                title: "This Server",
                subtitle: selectedServer.displayName,
                serverIDs: [selectedServerID]
            )
        ]

        if let groupName = normalizedValue(selectedServer.groupName) {
            let matching = servers
                .filter { normalizedValue($0.groupName) == groupName }
                .map(\.id)
            if matching.count > 1 {
                targets.append(
                    HealthRuleBulkTarget(
                        kind: .group(groupName),
                        title: "Group: \(groupName)",
                        subtitle: "\(matching.count) servers",
                        serverIDs: matching
                    )
                )
            }
        }

        for tag in orderedTags(selectedServer.tags) {
            let matching = servers
                .filter { orderedTags($0.tags).contains(tag) }
                .map(\.id)
            if matching.count > 1 {
                targets.append(
                    HealthRuleBulkTarget(
                        kind: .tag(tag),
                        title: "Tag: \(tag)",
                        subtitle: "\(matching.count) servers",
                        serverIDs: matching
                    )
                )
            }
        }

        return targets
    }

    public static func ruleSet(for packID: HealthRulePackID) -> [HealthRule] {
        if packID == .baseline {
            return HealthRulePackPolicy.pack(id: .baseline).rules
        }
        return HealthRulePackPolicy.mergedRules(for: [.baseline, packID])
    }

    private static func normalizedValue(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func orderedTags(_ tags: [String]) -> [String] {
        var seen: Set<String> = []
        var ordered: [String] = []
        for tag in tags {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            seen.insert(trimmed)
            ordered.append(trimmed)
        }
        return ordered
    }
}

public enum HealthRulePackPolicy {
    public static func packs() -> [HealthRulePack] {
        [
            baselinePack(),
            webStackPack(),
            dockerHostPack(),
            gpuWorkerPack()
        ]
    }

    public static func pack(id: HealthRulePackID) -> HealthRulePack {
        packs().first(where: { $0.id == id }) ?? baselinePack()
    }

    public static func suggestedPacks(
        groupName: String?,
        tags: [String],
        hasDockerRuntime: Bool
    ) -> [HealthRulePackID] {
        let normalized = ([groupName].compactMap { $0 } + tags)
            .map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }

        var ids: [HealthRulePackID] = [.baseline]

        if hasDockerRuntime || normalized.contains(where: { $0.contains("docker") || $0.contains("container") || $0.contains("podman") }) {
            ids.append(.dockerHost)
        }

        if normalized.contains(where: { $0.contains("web") || $0.contains("edge") || $0.contains("proxy") || $0.contains("prod") || $0.contains("vps") }) {
            ids.append(.webStack)
        }

        if normalized.contains(where: { $0.contains("gpu") || $0.contains("ml") || $0.contains("ai") || $0.contains("llm") }) {
            ids.append(.gpuWorker)
        }

        return ids
    }

    public static func mergedRules(for ids: [HealthRulePackID]) -> [HealthRule] {
        var merged: [HealthRule] = []
        var seen: Set<String> = []

        for id in ids {
            for rule in pack(id: id).rules {
                let signature = ruleSignature(rule)
                guard !seen.contains(signature) else { continue }
                seen.insert(signature)
                merged.append(rule)
            }
        }

        return merged
    }

    /// Fixed identities: the baseline is rebuilt on every load while nothing is saved, and stored alerts,
    /// snoozes and acknowledgements are matched by rule ID.
    private static func baselineRuleID(_ index: UInt8) -> UUID {
        UUID(uuid: (0xB6, 0xAC, 0x4E, 0x55, 0x00, 0x00, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, index))
    }

    /// Drops the "HTTPS health" default that earlier versions saved: a certificate is issued for a domain, so
    /// a request to the loopback address fails on a healthy web server.
    public static func withoutRetiredDefaults(_ rules: [HealthRule]) -> [HealthRule] {
        rules.filter { rule in
            guard case .httpCheck(_, let name, let url, _, _) = rule else { return true }
            return !(name == "HTTPS health" && url == "https://127.0.0.1/")
        }
    }

    private static func baselinePack() -> HealthRulePack {
        HealthRulePack(
            id: .baseline,
            title: "Baseline",
            subtitle: "CPU, memory, and disk thresholds for every box.",
            rules: [
                .threshold(id: baselineRuleID(1), metric: .cpu, warning: 80, critical: 95, enabled: true),
                .threshold(id: baselineRuleID(2), metric: .memory, warning: 85, critical: 95, enabled: true),
                .threshold(id: baselineRuleID(3), metric: .disk, warning: 80, critical: 95, enabled: true)
            ]
        )
    }

    private static func webStackPack() -> HealthRulePack {
        HealthRulePack(
            id: .webStack,
            title: "Web Stack",
            subtitle: "HTTPS port and common reverse-proxy service failures.",
            rules: [
                .serviceFailed(id: UUID(), serviceName: "nginx.service", severity: .critical, enabled: true),
                .serviceFailed(id: UUID(), serviceName: "caddy.service", severity: .critical, enabled: true),
                .portClosed(id: UUID(), port: 443, severity: .warning, enabled: true)
            ]
        )
    }

    private static func dockerHostPack() -> HealthRulePack {
        HealthRulePack(
            id: .dockerHost,
            title: "Docker Host",
            subtitle: "Container runtime service plus edge ports when this is an app host.",
            rules: [
                .serviceFailed(id: UUID(), serviceName: "docker.service", severity: .critical, enabled: true),
                .serviceFailed(id: UUID(), serviceName: "podman.service", severity: .warning, enabled: true),
                .portClosed(id: UUID(), port: 80, severity: .warning, enabled: true),
                .portClosed(id: UUID(), port: 443, severity: .warning, enabled: true)
            ]
        )
    }

    private static func gpuWorkerPack() -> HealthRulePack {
        HealthRulePack(
            id: .gpuWorker,
            title: "GPU Worker",
            subtitle: "GPU saturation warnings for AI or render hosts.",
            rules: [
                .gpuThreshold(id: UUID(), warning: 70, critical: 90, enabled: true)
            ]
        )
    }

    private static func ruleSignature(_ rule: HealthRule) -> String {
        switch rule {
        case .threshold(_, let metric, let warning, let critical, let enabled):
            return "threshold|\(metric.rawValue)|\(warning)|\(critical)|\(enabled)"
        case .serviceFailed(_, let serviceName, let severity, let enabled):
            return "service|\(serviceName)|\(severity.rawValue)|\(enabled)"
        case .portClosed(_, let port, let severity, let enabled):
            return "port|\(port)|\(severity.rawValue)|\(enabled)"
        case .httpCheck(_, let name, let url, let severity, let enabled):
            return "http|\(name)|\(url)|\(severity.rawValue)|\(enabled)"
        case .gpuThreshold(_, let warning, let critical, let enabled):
            return "gpu|\(warning)|\(critical)|\(enabled)"
        }
    }
}

/// The health rules saved per server. Snoozes, acknowledgements and firing alerts are keyed by rule ID; the default
/// rules have fixed IDs, so a server whose rules were never edited gets the same ones at every load.
public enum HealthRuleStore {
    public static let key = "com.nodex.healthRulesByServer"
    private static let legacyKey = "com.nodex.healthRules"

    /// Never writes: rules that cannot be read stay as stored.
    public static func load(for serverID: UUID, defaults: UserDefaults = .standard) -> [HealthRule] {
        if let saved = entries(defaults)[serverID].flatMap(rules) {
            let scoped = HealthRulePackPolicy.withoutRetiredDefaults(saved)
            if !scoped.isEmpty { return scoped }
        }
        if let data = defaults.data(forKey: legacyKey),
            let decoded = try? JSONDecoder().decode([HealthRule].self, from: data)
        {
            let legacy = HealthRulePackPolicy.withoutRetiredDefaults(decoded)
            if !legacy.isEmpty { return legacy }
        }
        return HealthRulePackPolicy.pack(id: .baseline).rules
    }

    public static func save(_ rules: [HealthRule], for serverIDs: [UUID], defaults: UserDefaults = .standard) {
        guard !serverIDs.isEmpty, let data = try? JSONEncoder().encode(rules),
            let json = try? JSONSerialization.jsonObject(with: data) as? [Any]
        else { return }
        var all = entries(defaults)
        for serverID in serverIDs {
            all[serverID] = json
        }
        write(all, to: defaults)
    }

    /// A deleted server's rules go with it.
    public static func remove(_ serverID: UUID, defaults: UserDefaults = .standard) {
        var all = entries(defaults)
        guard all.removeValue(forKey: serverID) != nil else { return }
        write(all, to: defaults)
    }

    /// The saved rules of each server, still as JSON: one rule this version cannot decode, such as a kind from a
    /// later version, must not cost the other servers theirs at the next save. The format is what `JSONEncoder`
    /// writes for a dictionary with UUID keys: one array of key, value, key, value.
    private static func entries(_ defaults: UserDefaults) -> [UUID: [Any]] {
        guard let data = defaults.data(forKey: key),
            let flat = try? JSONSerialization.jsonObject(with: data) as? [Any]
        else { return [:] }
        var all: [UUID: [Any]] = [:]
        for index in stride(from: 0, to: flat.count - 1, by: 2) {
            guard let text = flat[index] as? String, let id = UUID(uuidString: text),
                let json = flat[index + 1] as? [Any]
            else { continue }
            all[id] = json
        }
        return all
    }

    private static func rules(_ json: [Any]) -> [HealthRule]? {
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode([HealthRule].self, from: data)
    }

    private static func write(_ all: [UUID: [Any]], to defaults: UserDefaults) {
        let flat = all.flatMap { id, json in [id.uuidString as Any, json as Any] }
        guard let data = try? JSONSerialization.data(withJSONObject: flat) else { return }
        defaults.set(data, forKey: key)
    }
}

public enum HealthRuleEngine {
    /// `firing` maps a rule to the severity it was firing at last time. A
    /// threshold rule keeps that severity until its reading falls
    /// `AlertReNotificationPolicy.hysteresisFraction` of the threshold below
    /// it, so a value hovering at the threshold does not flap in and out.
    public static func evaluate(
        rules: [HealthRule], facts: HealthFacts, firing: [UUID: HealthRuleSeverity] = [:]
    ) -> [HealthFinding] {
        rules.compactMap { rule in
            guard rule.enabled else { return nil }
            switch rule {
            case .threshold(let id, let metric, let warning, let critical, _):
                guard let value = value(for: metric, facts: facts),
                    let severity = thresholdSeverity(value: value, warning: warning, critical: critical, held: firing[id])
                else { return nil }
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
                guard let value = facts.gpuUsage,
                    let severity = thresholdSeverity(value: value, warning: warning, critical: critical, held: firing[id])
                else { return nil }
                return HealthFinding(
                    ruleID: id,
                    title: "GPU threshold",
                    message: "GPU usage is \(format(value))%",
                    severity: severity
                )
            }
        }
    }

    static func thresholdSeverity(
        value: Double, warning: Double, critical: Double, held: HealthRuleSeverity?
    ) -> HealthRuleSeverity? {
        let keep = 1 - AlertReNotificationPolicy.hysteresisFraction
        if value >= critical { return .critical }
        if held == .critical, value >= critical * keep { return .critical }
        if value >= warning { return .warning }
        if held != nil, held != .info, value >= warning * keep { return .warning }
        return nil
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

        // A subshell keeps `set -eu` and the EXIT trap out of the long-lived shell this is typed into, and
        // removes the temporary folder as soon as the bundle is done.
        return """
        (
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
        )
        """
    }
}

public struct SupportBundleAttachment: Equatable, Sendable {
    public var relativePath: String
    public var contents: String

    public init(relativePath: String, contents: String) {
        self.relativePath = relativePath
        self.contents = contents
    }
}

public enum SupportBundleAttachmentPolicy {
    public static func attachments(
        diagnosticsReport: String,
        actionTranscripts: [ActionTranscriptEntry]
    ) -> [SupportBundleAttachment] {
        [
            SupportBundleAttachment(
                relativePath: "nodex-local-diagnostics.txt",
                contents: diagnosticsReport
            ),
            SupportBundleAttachment(
                relativePath: "nodex-action-transcripts.txt",
                contents: renderActionTranscriptReport(actionTranscripts)
            )
        ]
    }

    public static func renderActionTranscriptReport(_ entries: [ActionTranscriptEntry]) -> String {
        guard !entries.isEmpty else { return "No action transcripts recorded.\n" }
        return entries.map { entry in
            """
            \(ActionTranscriptFormatter.renderLine(entry))
            command: \(entry.command)
            summary: \(entry.summary)
            evidence: \(entry.evidence)
            """
        }.joined(separator: "\n\n") + "\n"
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

public enum ActionTranscriptOutcome: String, Codable, Equatable, Sendable {
    case success
    case failure
}

public struct ActionTranscriptEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    /// The server the action ran on. `nil` for older entries recorded before servers were tracked; those are never
    /// matched to any server.
    public var serverID: UUID?
    public var feature: String
    public var target: String
    public var command: String
    public var privilege: String
    public var summary: String
    public var evidence: String
    public var outcome: ActionTranscriptOutcome
    public var timestamp: Date
    public var duration: TimeInterval

    public init(
        id: UUID = UUID(),
        serverID: UUID? = nil,
        feature: String,
        target: String,
        command: String,
        privilege: String,
        summary: String,
        evidence: String,
        outcome: ActionTranscriptOutcome,
        timestamp: Date,
        duration: TimeInterval
    ) {
        self.id = id
        self.serverID = serverID
        self.feature = feature
        self.target = target
        self.command = command
        self.privilege = privilege
        self.summary = summary
        self.evidence = evidence
        self.outcome = outcome
        self.timestamp = timestamp
        self.duration = duration
    }
}

public enum ActionTranscriptScope {
    /// Newest-first entries recorded for `serverID`, optionally narrowed to one resource and feature.
    /// Entries without a server identity are never returned, so older history is not guessed onto a server.
    public static func entries(
        _ all: [ActionTranscriptEntry],
        serverID: UUID,
        target: String? = nil,
        feature: String? = nil,
        window: ActivityWindow? = nil,
        limit: Int = 12
    ) -> [ActionTranscriptEntry] {
        let filtered = all.filter { entry in
            guard entry.serverID == serverID else { return false }
            // The interval is applied before the limit, so a busy later period cannot push an earlier one out.
            if let window, !window.contains(entry.timestamp) { return false }
            if let target, entry.target != target { return false }
            if let feature, entry.feature != feature { return false }
            return true
        }
        return Array(filtered.suffix(max(0, limit)).reversed())
    }
}

/// Tracks the latest share-report attempt so an older or superseded result is never offered as the new one.
public struct ShareRequestTracker: Equatable, Sendable {
    public struct Token: Equatable, Sendable {
        public let serverID: UUID?
        fileprivate let sequence: Int
    }

    private var latest = 0
    public init() {}

    public mutating func begin(serverID: UUID?) -> Token {
        latest += 1
        return Token(serverID: serverID, sequence: latest)
    }

    public func isCurrent(_ token: Token) -> Bool { token.sequence == latest }
}

public struct ActionTranscriptRecorder: Sendable {
    public private(set) var recent: [ActionTranscriptEntry] = []
    private let maxEntries: Int

    public init(maxEntries: Int = 100) {
        self.maxEntries = max(1, maxEntries)
    }

    public mutating func record(_ entry: ActionTranscriptEntry) {
        recent.append(entry)
        if recent.count > maxEntries {
            recent.removeFirst(recent.count - maxEntries)
        }
    }
}

public enum ActionTranscriptFormatter {
    public static func sanitize(_ raw: String, maxLength: Int = 1_200) -> String {
        let redacted = RedactionPolicy.redact(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard redacted.count > maxLength else { return redacted }
        return String(redacted.prefix(maxLength)) + "..."
    }

    public static func renderLine(_ entry: ActionTranscriptEntry) -> String {
        let duration = String(format: "%.2fs", entry.duration)
        return "\(entry.timestamp.formatted(date: .abbreviated, time: .standard)) \(entry.feature) \(entry.target) \(entry.outcome.rawValue) \(duration) privilege=\(entry.privilege)"
    }
}

public struct ContainerIncidentEvent: Equatable, Sendable {
    public var timestamp: Date
    public var action: String
    public var actorName: String
    public var detail: String

    public init(timestamp: Date, action: String, actorName: String, detail: String) {
        self.timestamp = timestamp
        self.action = action
        self.actorName = actorName
        self.detail = detail
    }
}

public enum ContainerActivityTimelineKind: String, Codable, Equatable, Sendable {
    case event
    case log
    case action
}

public struct ContainerActivityTimelineEntry: Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: ContainerActivityTimelineKind
    public var title: String
    public var detail: String
    public var timestamp: Date

    public init(
        id: String,
        kind: ContainerActivityTimelineKind,
        title: String,
        detail: String,
        timestamp: Date
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.timestamp = timestamp
    }
}

/// Gives repeats a stable identity in source order, sorts newest first and then applies the limit.
private func limited(_ entries: [ContainerActivityTimelineEntry], maxEntries: Int) -> [ContainerActivityTimelineEntry] {
    let ids = ActivityIdentity.disambiguate(entries.map(\.id))
    var unique = entries
    for index in unique.indices { unique[index].id = ids[index] }
    // Stable sort: equal timestamps keep source order, so the same input always yields the same list.
    let ordered = unique.enumerated().sorted { lhs, rhs in
        lhs.element.timestamp != rhs.element.timestamp
            ? lhs.element.timestamp > rhs.element.timestamp
            : lhs.offset < rhs.offset
    }
    return Array(ordered.map(\.element).prefix(max(1, maxEntries)))
}

public enum ContainerIncidentTimelinePolicy {
    public static func merge(
        events: [ContainerIncidentEvent],
        logText: String,
        actionTranscripts: [ActionTranscriptEntry],
        window: ActivityWindow? = nil,
        maxEntries: Int = 40
    ) -> [ContainerActivityTimelineEntry] {
        let eventEntries = events.filter { window?.contains($0.timestamp) ?? true }.map { event in
            ContainerActivityTimelineEntry(
                id: "event|\(event.timestamp.timeIntervalSince1970)|\(event.action)|\(event.actorName)",
                kind: .event,
                title: titleCase(event.action),
                detail: detailLine(time: event.timestamp, primary: event.actorName, secondary: event.detail),
                timestamp: event.timestamp
            )
        }

        let logEntries = parseDockerLogs(logText).filter { window?.contains($0.timestamp) ?? true }
        let actionEntries = actionTranscripts
            .filter { $0.feature.hasPrefix("docker.") && (window?.contains($0.timestamp) ?? true) }
            .map { entry in
                ContainerActivityTimelineEntry(
                    id: "action|\(entry.id.uuidString)",
                    kind: .action,
                    title: entry.feature.replacingOccurrences(of: ".", with: " "),
                    detail: detailLine(time: entry.timestamp, primary: entry.summary, secondary: entry.privilege),
                    timestamp: entry.timestamp
                )
            }

        return limited(eventEntries + logEntries + actionEntries, maxEntries: maxEntries)
    }

    private static func parseDockerLogs(_ raw: String) -> [ContainerActivityTimelineEntry] {
        raw.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard let stamp = parts.first, let timestamp = parseDockerTimestamp(String(stamp)) else { return nil }
            let message = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : "log line"
            guard !message.isEmpty else { return nil }
            return ContainerActivityTimelineEntry(
                id: "log|\(timestamp.timeIntervalSince1970)|\(message)",
                kind: .log,
                title: "Log",
                detail: detailLine(time: timestamp, primary: message, secondary: nil),
                timestamp: timestamp
            )
        }
    }

    private static func parseDockerTimestamp(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        fractional.timeZone = TimeZone(secondsFromGMT: 0)
        if let value = fractional.date(from: raw) { return value }

        let base = ISO8601DateFormatter()
        base.formatOptions = [.withInternetDateTime]
        base.timeZone = TimeZone(secondsFromGMT: 0)
        return base.date(from: raw)
    }

    private static func titleCase(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "Event" }
        return first.uppercased() + trimmed.dropFirst()
    }

    private static func detailLine(time: Date, primary: String, secondary: String?) -> String {
        let stamp = time.formatted(date: .omitted, time: .shortened)
        let tail = secondary?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let tail, !tail.isEmpty {
            return "\(stamp) • \(primary) • \(tail)"
        }
        return "\(stamp) • \(primary)"
    }
}

public enum ServiceIncidentTimelinePolicy {
    public static func merge(
        journalLines: String,
        actionTranscripts: [ActionTranscriptEntry],
        window: ActivityWindow? = nil,
        maxEntries: Int = 40
    ) -> [ContainerActivityTimelineEntry] {
        let logs = parseJournalLines(journalLines).filter { window?.contains($0.timestamp) ?? true }
        let actions = actionTranscripts
            .filter { $0.feature.hasPrefix("service.") && (window?.contains($0.timestamp) ?? true) }
            .map { entry in
                ContainerActivityTimelineEntry(
                    id: "service-action|\(entry.id.uuidString)",
                    kind: .action,
                    title: entry.feature.replacingOccurrences(of: ".", with: " "),
                    detail: serviceDetailLine(time: entry.timestamp, primary: entry.summary, secondary: entry.privilege),
                    timestamp: entry.timestamp
                )
            }

        return limited(actions + logs, maxEntries: maxEntries)
    }

    private static func parseJournalLines(_ raw: String) -> [ContainerActivityTimelineEntry] {
        raw.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard let stamp = parts.first, let timestamp = parseJournalTimestamp(String(stamp)) else { return nil }
            let message = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : "journal line"
            guard !message.isEmpty else { return nil }
            return ContainerActivityTimelineEntry(
                id: "service-log|\(timestamp.timeIntervalSince1970)|\(message)",
                kind: .log,
                title: "Journal",
                detail: serviceDetailLine(time: timestamp, primary: message, secondary: nil),
                timestamp: timestamp
            )
        }
    }

    private static func parseJournalTimestamp(_ raw: String) -> Date? {
        let colonTZ = DateFormatter()
        colonTZ.locale = Locale(identifier: "en_US_POSIX")
        colonTZ.timeZone = TimeZone(secondsFromGMT: 0)
        colonTZ.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZZZZZ"
        if let value = colonTZ.date(from: raw) { return value }

        let plainTZ = DateFormatter()
        plainTZ.locale = Locale(identifier: "en_US_POSIX")
        plainTZ.timeZone = TimeZone(secondsFromGMT: 0)
        plainTZ.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        return plainTZ.date(from: raw)
    }

    private static func serviceDetailLine(time: Date, primary: String, secondary: String?) -> String {
        let stamp = time.formatted(date: .omitted, time: .shortened)
        let tail = secondary?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let tail, !tail.isEmpty {
            return "\(stamp) • \(primary) • \(tail)"
        }
        return "\(stamp) • \(primary)"
    }
}

public struct AlertLocalOverrideState: Codable, Equatable, Sendable {
    public var acknowledgedAt: Date?
    public var snoozedUntil: Date?

    public init(acknowledgedAt: Date? = nil, snoozedUntil: Date? = nil) {
        self.acknowledgedAt = acknowledgedAt
        self.snoozedUntil = snoozedUntil
    }
}

public enum AlertLocalOverridePolicy {
    public static func acknowledge(
        current: AlertLocalOverrideState?,
        now: Date = .now
    ) -> AlertLocalOverrideState {
        var state = current ?? AlertLocalOverrideState()
        state.acknowledgedAt = now
        return state
    }

    public static func snooze(
        current: AlertLocalOverrideState?,
        duration: TimeInterval,
        now: Date = .now
    ) -> AlertLocalOverrideState {
        var state = current ?? AlertLocalOverrideState()
        state.snoozedUntil = now.addingTimeInterval(max(60, duration))
        return state
    }

    public static func clear() -> AlertLocalOverrideState? {
        nil
    }

    public static func isSnoozed(_ state: AlertLocalOverrideState?, now: Date = .now) -> Bool {
        guard let until = state?.snoozedUntil else { return false }
        return until > now
    }

    public static func isAcknowledged(_ state: AlertLocalOverrideState?) -> Bool {
        state?.acknowledgedAt != nil
    }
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

public enum SavedLogSearchKind: String, Codable, CaseIterable, Sendable {
    case journal
    case dockerLogs
}

public struct SavedLogSearch: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kind: SavedLogSearchKind
    public var name: String
    public var minutesBack: Int
    public var severity: LogExplorerSeverity?
    public var service: String?
    public var search: String?
    public var containerID: String?

    public init(
        id: UUID = UUID(),
        kind: SavedLogSearchKind,
        name: String,
        minutesBack: Int,
        severity: LogExplorerSeverity? = nil,
        service: String? = nil,
        search: String? = nil,
        containerID: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.minutesBack = minutesBack
        self.severity = severity
        self.service = service
        self.search = search
        self.containerID = containerID
    }
}

public enum SavedLogSearchPolicyError: Error, Equatable, Sendable {
    case missingContainer
}

public enum SavedLogSearchPolicy {
    public static func makeJournal(
        name: String?,
        minutesBack: Int,
        severity: LogExplorerSeverity?,
        service: String?,
        search: String?
    ) throws -> SavedLogSearch {
        let normalizedService = try normalizedService(service)
        let normalizedSearch = try normalizedSearch(search, field: "log search")
        let finalName = normalizedName(
            name,
            fallback: journalFallbackName(
                severity: severity,
                service: normalizedService,
                search: normalizedSearch
            )
        )
        return SavedLogSearch(
            kind: .journal,
            name: finalName,
            minutesBack: BoundedRemoteInt.clamped(minutesBack, min: 1, max: 1_440).value,
            severity: severity,
            service: normalizedService,
            search: normalizedSearch
        )
    }

    public static func makeDocker(
        name: String?,
        minutesBack: Int,
        containerID: String,
        search: String?
    ) throws -> SavedLogSearch {
        let trimmedContainer = containerID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContainer.isEmpty else { throw SavedLogSearchPolicyError.missingContainer }
        let container = try DockerObjectReference(trimmedContainer).rawValue
        let normalizedSearch = try normalizedSearch(search, field: "Docker log search")
        let finalName = normalizedName(
            name,
            fallback: dockerFallbackName(containerID: container, search: normalizedSearch)
        )
        return SavedLogSearch(
            kind: .dockerLogs,
            name: finalName,
            minutesBack: BoundedRemoteInt.clamped(minutesBack, min: 1, max: 1_440).value,
            search: normalizedSearch,
            containerID: container
        )
    }

    public static func upsert(
        _ savedSearch: SavedLogSearch,
        into existing: [SavedLogSearch],
        maxCount: Int
    ) -> [SavedLogSearch] {
        let savedFingerprint = fingerprint(for: savedSearch)
        let limit = max(1, maxCount)
        var merged: [SavedLogSearch] = []
        if let match = existing.first(where: { fingerprint(for: $0) == savedFingerprint }) {
            var updated = savedSearch
            updated.id = match.id
            merged.append(updated)
        } else {
            merged.append(savedSearch)
        }

        for item in existing where fingerprint(for: item) != savedFingerprint {
            merged.append(item)
            if merged.count >= limit { break }
        }
        return Array(merged.prefix(limit))
    }

    public static func fingerprint(for savedSearch: SavedLogSearch) -> String {
        [
            savedSearch.kind.rawValue,
            savedSearch.service?.lowercased() ?? "",
            savedSearch.containerID?.lowercased() ?? "",
            savedSearch.severity?.rawValue ?? "",
            savedSearch.search?.lowercased() ?? ""
        ]
        .joined(separator: "|")
    }

    private static func normalizedName(_ raw: String?, fallback: String) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = trimmed.isEmpty ? fallback : trimmed
        return String(base.prefix(40))
    }

    private static func normalizedService(_ raw: String?) throws -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return nil }
        return try SystemdUnitName(trimmed, requireService: true).rawValue
    }

    private static func normalizedSearch(_ raw: String?, field: String) throws -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count <= 120 else { throw CommandSafetyError.tooLong(field, max: 120) }
        return trimmed
    }

    private static func journalFallbackName(
        severity: LogExplorerSeverity?,
        service: String?,
        search: String?
    ) -> String {
        if let service, let search { return "\(service.replacingOccurrences(of: ".service", with: "")) \(search)" }
        if let search { return search }
        if let service { return "\(service.replacingOccurrences(of: ".service", with: "")) logs" }
        if let severity { return "\(severity.rawValue.capitalized) logs" }
        return "Recent logs"
    }

    private static func dockerFallbackName(containerID: String, search: String?) -> String {
        if let search { return "\(containerID) \(search)" }
        return "\(containerID) logs"
    }
}

public struct LogExplorerRequest: Codable, Equatable, Sendable {
    public var minutesBack: Int
    public var lines: Int
    public var severity: LogExplorerSeverity?
    public var service: String?
    public var search: String?
    public var windowEnd: Date?

    public init(
        minutesBack: Int,
        lines: Int,
        severity: LogExplorerSeverity? = nil,
        service: String? = nil,
        search: String? = nil,
        windowEnd: Date? = nil
    ) {
        self.minutesBack = minutesBack
        self.lines = lines
        self.severity = severity
        self.service = service
        self.search = search
        self.windowEnd = windowEnd
    }
}

public enum LogExplorerPolicy {
    private static let journalDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss 'UTC'"
        return formatter
    }()

    private static func journalDateString(_ date: Date) -> String {
        journalDateFormatter.string(from: date)
    }

    public static func command(for request: LogExplorerRequest, now: Date = Date()) throws -> String {
        let lookback = try BoundedRemoteInt.journalLookbackMinutes(request.minutesBack).value
        let count = try BoundedRemoteInt(valueClamped: request.lines, field: "Journal lines", min: 1, max: 2_000)
        let effectiveEnd = request.windowEnd.map { min($0, now) }
        var command: String
        if let effectiveEnd {
            let start = effectiveEnd.addingTimeInterval(-Double(lookback * 60))
            command =
                "journalctl --since=\(try ShellArgument.quote(journalDateString(start), field: "journal date")) --until=\(try ShellArgument.quote(journalDateString(effectiveEnd), field: "journal date")) --no-pager --output=short-iso --lines=\(count.value)"
        } else {
            command = "journalctl --since='-\(lookback) minutes' --no-pager --output=short-iso --lines=\(count.value)"
        }
        if let severity = request.severity {
            command += " -p \(severity.journalPriority)"
        }
        if let service = request.service?.trimmingCharacters(in: .whitespacesAndNewlines), !service.isEmpty {
            let unit = try SystemdUnitName(service, requireService: true)
            command += " -u \(try ShellArgument.quote(unit.rawValue))"
        }
        if let search = request.search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            guard search.count <= 120 else { throw CommandSafetyError.tooLong("log search", max: 120) }
            command += " | grep -iF -- \(try ShellArgument.quote(search, field: "log search")) || true"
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
        // Every source says when it could not be read (see ProbeState). The disks come from a listing, not a
        // glob, because zsh drops the whole loop when one pattern matches nothing.
        """
        set +e
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin
        printf '[DF]\\n'; df -B1 -PT 2>/dev/null || true
        printf '\\n[INODES]\\n'; df -PTi 2>/dev/null || true
        printf '\\n[SMART]\\n'
        command -v smartctl >/dev/null 2>&1 || command -v nvme >/dev/null 2>&1 || printf 'NODEX:no-tool\\n'
        for d in $(command ls /dev 2>/dev/null | grep -E '^(sd[a-z]+|nvme[0-9]+n[0-9]+)$'); do
          d="/dev/$d"
          printf 'DISK %s\\n' "$d"
          if command -v smartctl >/dev/null 2>&1; then LC_ALL=C smartctl -H "$d" 2>&1 | sed "s#^#$d: #"; fi
          if command -v nvme >/dev/null 2>&1 && printf '%s' "$d" | grep -q nvme; then LC_ALL=C nvme smart-log "$d" 2>&1 | sed "s#^#$d: #"; fi
        done
        printf '\\n[RAID]\\n'; if [ -e /proc/mdstat ]; then cat /proc/mdstat 2>/dev/null; else printf 'NODEX:absent\\n'; fi
        printf '\\n[ZFS]\\n'
        if command -v zpool >/dev/null 2>&1; then LC_ALL=C timeout 10 zpool status -x 2>&1
        elif grep -qw zfs /proc/filesystems 2>/dev/null; then printf 'NODEX:no-tool\\n'
        else printf 'NODEX:absent\\n'; fi
        printf '\\n[BTRFS]\\n'
        _nx_out=$(awk '$3 == "btrfs" && seen[$1]++ == 0 {print $2}' /proc/mounts 2>/dev/null)
        if [ -z "$_nx_out" ]; then printf 'NODEX:absent\\n'
        elif command -v btrfs >/dev/null 2>&1; then
          printf '%s\\n' "$_nx_out" | while IFS= read -r m; do
            printf 'FS %s\\n' "$m"; LC_ALL=C timeout 10 btrfs device stats "$m" 2>&1 </dev/null
          done
        else printf 'NODEX:no-tool\\n'; fi
        printf '\\n[FILESYSTEM]\\n'
        if dmesg >/dev/null 2>&1; then
          dmesg 2>/dev/null | grep -Ei 'ext4|xfs|btrfs|zfs|i/o error|filesystem error' | tail -n 60; printf 'NODEX:ok\\n'
        elif [ -n "$(journalctl -k -q -n 1 --no-pager 2>/dev/null)" ]; then
          journalctl -k -q --no-pager 2>/dev/null | grep -Ei 'ext4|xfs|btrfs|zfs|i/o error|filesystem error' | tail -n 60; printf 'NODEX:ok\\n'
        else printf 'NODEX:denied\\n'; fi
        """
    }

    /// The overview's list (Parsers.isPseudoFilesystem) plus read-only images, which are always 100% full.
    private static let ignoredFilesystems: Set<String> = [
        "tmpfs", "devtmpfs", "overlay", "squashfs", "proc", "sysfs",
        "cgroup", "cgroup2", "pstore", "debugfs", "tracefs", "securityfs",
        "configfs", "ramfs", "hugetlbfs", "autofs", "binfmt_misc", "mqueue",
        "devpts", "fusectl", "iso9660", "udf", "fuse.snapfuse", "efivarfs",
    ]

    public static func parse(_ raw: String) -> StorageHealthReport {
        let sections = splitSections(raw)
        var findings: [LinuxMonitorFinding] = []

        let space = usageRows(sections["DF"])
        for row in space.rows where row.percent >= 90 {
            findings.append(.init(title: "Low disk space", message: "\(row.mount) is \(row.percent)% full.", severity: row.percent >= 97 ? .critical : .warning))
        }
        if !space.wasRead { findings.append(notChecked("Disk space", "df gave no result.")) }

        let inodes = usageRows(sections["INODES"])
        for row in inodes.rows where row.percent >= 90 {
            findings.append(.init(title: "Low inode headroom", message: "\(row.mount) uses \(row.percent)% of inodes.", severity: row.percent >= 97 ? .critical : .warning))
        }
        if !inodes.wasRead { findings.append(notChecked("Inodes", "df gave no result.")) }

        findings += smartFindings(sections["SMART"] ?? "")

        let raid = sections["RAID"] ?? ""
        if raid.range(of: #"\[[U_]*_[U_]*\]"#, options: .regularExpression) != nil || raid.lowercased().contains("recovery") {
            findings.append(.init(title: "RAID degraded", message: "RAID state needs attention.", severity: .critical))
        } else if isBlank(raid) {
            findings.append(notChecked("RAID", "/proc/mdstat could not be read."))
        }

        findings += zfsFindings(sections["ZFS"] ?? "")
        findings += btrfsFindings(sections["BTRFS"] ?? "")

        let kernelLog = sections["FILESYSTEM"] ?? ""
        // A normal ext4 mount line carries the option "errors=remount-ro".
        if kernelLog.lowercased().replacingOccurrences(of: "errors=", with: "").contains("error") {
            findings.append(.init(title: "Filesystem errors", message: "Kernel log contains filesystem errors.", severity: .warning))
        } else if probeState(kernelLog) != .ok {
            findings.append(notChecked("Kernel log", "this login may not read it."))
        }

        return StorageHealthReport(findings: findings)
    }

    private static func usageRows(_ section: String?) -> (rows: [(mount: String, percent: Int)], wasRead: Bool) {
        var rows: [(mount: String, percent: Int)] = []
        var wasRead = false
        for line in (section ?? "").split(separator: "\n").dropFirst() {
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 7 else { continue }
            wasRead = true
            guard !ignoredFilesystems.contains(parts[1].lowercased()), let percent = percentValue(parts[5]) else { continue }
            rows.append((mount: parts[6], percent: percent))
        }
        return (rows, wasRead)
    }

    /// Only a verdict line counts: smartctl also writes "failed" when it could not open the disk.
    private static func smartFindings(_ section: String) -> [LinuxMonitorFinding] {
        if probeState(section) == .noTool {
            return [notChecked("SMART", "smartctl and nvme are not installed.")]
        }
        var findings: [LinuxMonitorFinding] = []
        var disks: [String] = []
        var checked: Set<String> = []
        var denied: Set<String> = []
        for line in section.split(separator: "\n") {
            if line.hasPrefix("DISK ") {
                disks.append(String(line.dropFirst(5)))
                continue
            }
            guard let separator = line.range(of: ": ") else { continue }
            let disk = String(line[..<separator.lowerBound])
            let text = line[separator.upperBound...].lowercased()
            let failed: Bool
            if let verdict = value(in: text, after: "self-assessment test result") ?? value(in: text, after: "smart health status") {
                guard !verdict.isEmpty, !verdict.hasPrefix("unknown") else { continue }
                failed = !verdict.hasPrefix("passed") && !verdict.hasPrefix("ok")
            } else if let warning = value(in: text, after: "critical_warning") ?? value(in: text, after: "critical warning") {
                guard let bits = warning.hasPrefix("0x") ? Int(warning.dropFirst(2), radix: 16) : Int(warning) else { continue }
                failed = bits != 0
            } else {
                if text.contains("permission denied") { denied.insert(disk) }
                continue
            }
            checked.insert(disk)
            if failed {
                findings.append(.init(title: "SMART failure", message: String(line), severity: .critical))
            }
        }
        for disk in disks where !checked.contains(disk) {
            findings.append(notChecked("SMART", "\(disk): " + (denied.contains(disk) ? "this login may not open the disk." : "the disk gave no SMART verdict.")))
        }
        if disks.isEmpty, findings.isEmpty {
            findings.append(notChecked("SMART", "no SATA, SAS or NVMe disk was found."))
        }
        return findings
    }

    /// The text after "label :" on a line, trimmed; nil when the label is not there.
    private static func value(in text: String, after label: String) -> String? {
        guard let labelRange = text.range(of: label),
              let colon = text[labelRange.upperBound...].firstIndex(of: ":")
        else { return nil }
        return text[text.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func zfsFindings(_ section: String) -> [LinuxMonitorFinding] {
        switch probeState(section) {
        case .absent: return []
        case .noTool: return [notChecked("ZFS pools", "zpool is not installed.")]
        default: break
        }
        let lower = section.lowercased()
        if lower.contains("all pools are healthy") || lower.contains("no pools available") { return [] }

        var findings: [LinuxMonitorFinding] = []
        var pool: String?
        for line in section.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("pool:") {
                pool = text.dropFirst(5).trimmingCharacters(in: .whitespaces)
            } else if text.hasPrefix("state:"), let name = pool {
                let state = text.dropFirst(6).trimmingCharacters(in: .whitespaces)
                findings.append(.init(title: "ZFS pool needs attention", message: "\(name) is \(state).", severity: state == "ONLINE" ? .warning : .critical))
                pool = nil
            }
        }
        if findings.isEmpty {
            findings.append(notChecked("ZFS pools", lower.contains("permission denied") ? "this login may not read them." : "zpool gave no usable result."))
        }
        return findings
    }

    private static func btrfsFindings(_ section: String) -> [LinuxMonitorFinding] {
        switch probeState(section) {
        case .absent: return []
        case .noTool: return [notChecked("Btrfs devices", "the btrfs tool is not installed.")]
        default: break
        }
        var findings: [LinuxMonitorFinding] = []
        var filesystems: [String] = []
        var checked: Set<String> = []
        for line in section.split(separator: "\n") {
            if line.hasPrefix("FS ") {
                filesystems.append(String(line.dropFirst(3)))
                continue
            }
            // "[/dev/sda1].write_io_errs    0"
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard let mount = filesystems.last, line.hasPrefix("["), line.contains("]."),
                  let last = parts.last, let count = Int(last)
            else { continue }
            checked.insert(mount)
            if count > 0 {
                findings.append(.init(title: "Btrfs device errors", message: "\(mount): \(parts.dropLast().joined(separator: " ")) is \(count).", severity: .warning))
            }
        }
        for mount in filesystems where !checked.contains(mount) {
            findings.append(notChecked("Btrfs devices", "\(mount): the error counters could not be read."))
        }
        if filesystems.isEmpty { findings.append(notChecked("Btrfs devices", "the server gave no result.")) }
        return findings
    }
}

public enum SecurityUpdateProbe: String, CaseIterable, Sendable {
    case updates
    case openPorts
    case failedLogins
    case reboot
}

public struct SecurityUpdateReport: Equatable, Sendable {
    public var pendingUpdates: Int
    public var rebootRequired: Bool
    public var openPorts: [Int]
    public var failedLoginCount: Int
    public var findings: [LinuxMonitorFinding]
    /// Why a value could not be measured. The field of a probe listed here is a placeholder, not a reading.
    public var notChecked: [SecurityUpdateProbe: String] = [:]

    /// The four readings as text, with "not checked" and the reason in place of a placeholder.
    public var summaryLines: [String] {
        func line(_ label: String, _ probe: SecurityUpdateProbe, _ value: String) -> String {
            "\(label): " + (notChecked[probe].map { "not checked (\($0))" } ?? value)
        }
        return [
            line("Updates", .updates, "\(pendingUpdates)"),
            line("Open ports", .openPorts, openPorts.isEmpty ? "none" : openPorts.map(String.init).joined(separator: ", ")),
            line("Failed SSH logins", .failedLogins, "\(failedLoginCount)"),
            line("Reboot required", .reboot, rebootRequired ? "yes" : "no")
        ]
    }
}

public enum SecurityUpdatePolicy {
    public static var command: String {
        // Each section ends in its ProbeState. check-update exits 100 when updates exist and 1 on an error;
        // checkupdates exits 2 when there are none. `</dev/null` keeps a prompt from reading the next lines.
        """
        set +e
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin
        printf '[UPDATES]\\n'; _nx_st=no-tool; _nx_out=
        if command -v apt >/dev/null 2>&1; then
          _nx_out=$(LC_ALL=C apt list --upgradable 2>/dev/null </dev/null) && _nx_st=ok || _nx_st=failed
          _nx_out=$(printf '%s\\n' "$_nx_out" | grep 'upgradable from')
        elif command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
          _nx_pm=yum; command -v dnf >/dev/null 2>&1 && _nx_pm=dnf
          _nx_out=$(LC_ALL=C timeout 25 "$_nx_pm" -q check-update 2>/dev/null </dev/null); _nx_rc=$?
          _nx_out=$(printf '%s\\n' "$_nx_out" | awk '/^Obsoleting/ {exit} /^[^ ]+\\.[A-Za-z0-9_]+( |$)/ {print $1}')
          case "$_nx_rc:$_nx_out" in 0:*|100:?*) _nx_st=ok ;; *) _nx_st=failed ;; esac
        elif command -v zypper >/dev/null 2>&1; then
          _nx_out=$(LC_ALL=C timeout 25 zypper --non-interactive list-updates 2>/dev/null </dev/null) && _nx_st=ok || _nx_st=failed
          _nx_out=$(printf '%s\\n' "$_nx_out" | grep '^v ')
        elif command -v checkupdates >/dev/null 2>&1; then
          _nx_out=$(timeout 25 checkupdates 2>/dev/null </dev/null)
          case $? in 0|2) _nx_st=ok ;; *) _nx_st=failed ;; esac
        elif command -v pacman >/dev/null 2>&1; then
          _nx_out=$(pacman -Qu 2>/dev/null </dev/null)
          [ -n "$_nx_out" ] && _nx_st=ok || _nx_st=stale
        fi
        [ -n "$_nx_out" ] && printf '%s\\n' "$_nx_out"
        printf 'NODEX:%s\\n' "$_nx_st"
        printf '\\n[PORTS]\\n'; _nx_st=no-tool
        if command -v ss >/dev/null 2>&1; then ss -H -ltn 2>/dev/null && _nx_st=ok || _nx_st=failed
        elif command -v netstat >/dev/null 2>&1; then netstat -ltn 2>/dev/null && _nx_st=ok || _nx_st=failed; fi
        printf 'NODEX:%s\\n' "$_nx_st"
        printf '\\n[SSH_FAILURES]\\n'
        if ! command -v journalctl >/dev/null 2>&1; then printf 'NODEX:no-tool\\n'
        elif [ -z "$(journalctl -u ssh -u sshd --since='-24 hours' -q -n 1 --no-pager 2>/dev/null)" ]; then printf 'NODEX:denied\\n'
        else
          journalctl -u ssh -u sshd --since='-24 hours' -q --no-pager 2>/dev/null | grep -Ei 'failed password|invalid user' | tail -n 100
          printf 'NODEX:ok\\n'
        fi
        printf '\\n[REBOOT]\\n'; _nx_st=no-tool
        if [ -f /var/run/reboot-required ] || [ -f /run/reboot-needed ]; then printf 'required\\n'; _nx_st=ok
        elif command -v apt >/dev/null 2>&1; then
          if [ -e /etc/kernel/postinst.d/unattended-upgrades ] || [ -e /usr/share/update-notifier/notify-reboot-required ]; then _nx_st=ok; fi
        elif command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
          if command -v needs-restarting >/dev/null 2>&1; then _nx_out=$(LC_ALL=C timeout 10 needs-restarting -r 2>/dev/null </dev/null); _nx_rc=$?
          else _nx_out=$(LC_ALL=C timeout 10 dnf needs-restarting -r 2>/dev/null </dev/null); _nx_rc=$?; fi
          case "$_nx_rc:$_nx_out" in 0:*) _nx_st=ok ;; 1:*'Reboot is required'*) printf 'required\\n'; _nx_st=ok ;; esac
        elif command -v zypper >/dev/null 2>&1; then
          timeout 10 zypper --non-interactive needs-rebooting >/dev/null 2>&1 </dev/null
          case $? in 0) _nx_st=ok ;; 102) printf 'required\\n'; _nx_st=ok ;; esac
        elif command -v pacman >/dev/null 2>&1 && [ -n "$(command ls /usr/lib/modules 2>/dev/null)" ]; then
          [ -d "/usr/lib/modules/$(uname -r)" ] || printf 'required\\n'
          _nx_st=ok
        fi
        printf 'NODEX:%s\\n' "$_nx_st"
        """
    }

    public static func parse(_ raw: String) -> SecurityUpdateReport {
        let sections = splitSections(raw)
        var unread: [SecurityUpdateProbe: String] = [:]

        /// The section's lines when its probe succeeded; otherwise none, with the reason recorded.
        func lines(_ name: String, _ probe: SecurityUpdateProbe, noTool: String, denied: String = "") -> [String] {
            let section = sections[name] ?? ""
            switch probeState(section) {
            case .ok:
                return section.split(separator: "\n").map(String.init)
                    .filter { !$0.hasPrefix(ProbeState.prefix) && !isBlank($0) }
            case .noTool: unread[probe] = noTool
            case .denied: unread[probe] = denied
            case .stale: unread[probe] = "the package list may be old; checkupdates from pacman-contrib is not installed"
            default: unread[probe] = "the check failed on the server"
            }
            return []
        }

        let pending = lines("UPDATES", .updates, noTool: "no supported package manager").count
        let ports = Set(lines("PORTS", .openPorts, noTool: "ss and netstat are not installed").compactMap(listeningPort))
        let failedLogins = lines(
            "SSH_FAILURES", .failedLogins, noTool: "the server has no systemd journal",
            denied: "this login cannot read the SSH server's journal, or it has no entries for the last day"
        ).count
        let reboot = lines("REBOOT", .reboot, noTool: "the server has no tool that reports it").contains("required")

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
        for (probe, title) in [
            (SecurityUpdateProbe.updates, "Updates"), (.openPorts, "Open ports"),
            (.failedLogins, "Failed SSH logins"), (.reboot, "Reboot status")
        ] {
            if let reason = unread[probe] { findings.append(notChecked(title, "\(reason).")) }
        }
        return SecurityUpdateReport(
            pendingUpdates: pending,
            rebootRequired: reboot,
            openPorts: ports.sorted(),
            failedLoginCount: failedLogins,
            findings: findings,
            notChecked: unread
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
                let resolverPart = resolver.map { $0.isEmpty ? "" : " \(shellQuoteLossy("@\($0)"))" } ?? ""
                // dig prints its failures (";; connection timed out") on standard output, so its exit status
                // decides, and only a line that is not a comment is an answer.
                dns += """
                if command -v dig >/dev/null 2>&1; then
                  answer=$(dig +short +time=3 +tries=1 \(shellQuoteLossy(host))\(resolverPart) 2>/dev/null) && printf '%s\\n' "$answer" | grep -q '^[^;]' && state=ok || state=fail
                else
                  timeout 5 getent hosts \(shellQuoteLossy(host)) >/dev/null 2>&1 && state=ok || state=fail
                fi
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
    private static func dockerDateString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    public static func command(
        runtime: ContainerRuntimeBinary,
        container: String,
        lines: Int,
        sinceMinutes: Int,
        search: String? = nil,
        windowEnd: Date? = nil,
        now: Date = Date()
    ) throws -> String {
        let ref = try DockerObjectReference(container)
        let lineCount = BoundedRemoteInt.clamped(lines, min: 1, max: 2_000).value
        let since = BoundedRemoteInt.clamped(sinceMinutes, min: 1, max: 1_440).value
        let effectiveEnd = windowEnd.map { min($0, now) }
        var command = "\(runtime.shellToken) logs --tail \(lineCount) --timestamps"
        if let effectiveEnd {
            let start = effectiveEnd.addingTimeInterval(-Double(since * 60))
            command += " --since \(try ShellArgument.quote(dockerDateString(start), field: "Docker log date"))"
            command += " --until \(try ShellArgument.quote(dockerDateString(effectiveEnd), field: "Docker log date"))"
        } else {
            command += " --since \(since)m"
        }
        command += " \(try ShellArgument.quote(ref.rawValue)) 2>&1"
        if let search = search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            guard search.count <= 120 else { throw CommandSafetyError.tooLong("Docker log search", max: 120) }
            command += " | grep -iF -- \(try ShellArgument.quote(search, field: "Docker log search")) || true"
        }
        return command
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
    SectionedOutputParser.split(raw)
}

/// How a probe ended, printed by its command on a line of its own as "NODEX:<state>". A section without this
/// line was cut short or never ran, so it is no result either.
private enum ProbeState: String {
    static let prefix = "NODEX:"

    case ok
    case absent
    case noTool = "no-tool"
    case denied
    case failed
    case stale
}

private func probeState(_ section: String) -> ProbeState? {
    section.split(separator: "\n")
        .last { $0.hasPrefix(ProbeState.prefix) }
        .flatMap { ProbeState(rawValue: String($0.dropFirst(ProbeState.prefix.count))) }
}

private func isBlank(_ text: String) -> Bool {
    text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

private func notChecked(_ subject: String, _ reason: String) -> LinuxMonitorFinding {
    LinuxMonitorFinding(title: "\(subject) not checked", message: reason, severity: .info)
}

private func percentValue(_ raw: String) -> Int? {
    Int(raw.replacingOccurrences(of: "%", with: ""))
}

/// The local address is the first column with a colon in ss and netstat lines; the last one is the peer.
private func listeningPort(_ line: String) -> Int? {
    guard let portPart = line.split(whereSeparator: \.isWhitespace)
        .map(String.init)
        .first(where: { $0.contains(":") })?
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
    // A NUL cannot be passed in a shell argument; everything else is quoted as ShellArgument does.
    (try? ShellArgument.quote(raw.replacingOccurrences(of: "\0", with: ""))) ?? "''"
}
