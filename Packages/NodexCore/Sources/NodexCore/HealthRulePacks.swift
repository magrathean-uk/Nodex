import Foundation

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
