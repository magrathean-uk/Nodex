import Foundation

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

/// The health rules saved per server. Snoozes, acknowledgements and firing alerts are keyed by rule ID, so the
/// first load saves the default rules: every later load then returns the same IDs.
public enum HealthRuleStore {
    public static let key = "com.nodex.healthRulesByServer"
    private static let legacyKey = "com.nodex.healthRules"

    public static func load(for serverID: UUID, defaults: UserDefaults = .standard) -> [HealthRule] {
        let stored = loadAll(defaults)
        if let saved = stored?[serverID] {
            let scoped = HealthRulePackPolicy.withoutRetiredDefaults(saved)
            if !scoped.isEmpty { return scoped }
        }
        if let data = defaults.data(forKey: legacyKey),
            let decoded = try? JSONDecoder().decode([HealthRule].self, from: data)
        {
            let legacy = HealthRulePackPolicy.withoutRetiredDefaults(decoded)
            if !legacy.isEmpty { return legacy }
        }
        let rules = HealthRulePackPolicy.pack(id: .baseline).rules
        // Rules that could not be read stay as stored: a load never replaces them with defaults.
        if stored != nil { save(rules, for: [serverID], defaults: defaults) }
        return rules
    }

    public static func save(_ rules: [HealthRule], for serverIDs: [UUID], defaults: UserDefaults = .standard) {
        guard !serverIDs.isEmpty else { return }
        var all = loadAll(defaults) ?? [:]
        for serverID in serverIDs {
            all[serverID] = rules
        }
        write(all, to: defaults)
    }

    /// A deleted server's rules go with it.
    public static func remove(_ serverID: UUID, defaults: UserDefaults = .standard) {
        guard var all = loadAll(defaults), all.removeValue(forKey: serverID) != nil else { return }
        write(all, to: defaults)
    }

    /// Empty when nothing was saved yet; nil when the saved rules cannot be read.
    private static func loadAll(_ defaults: UserDefaults) -> [UUID: [HealthRule]]? {
        guard let data = defaults.data(forKey: key) else { return [:] }
        return try? JSONDecoder().decode([UUID: [HealthRule]].self, from: data)
    }

    private static func write(_ all: [UUID: [HealthRule]], to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(all) else { return }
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
