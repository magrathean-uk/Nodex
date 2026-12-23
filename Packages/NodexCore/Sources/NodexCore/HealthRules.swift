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
    /// Any systemd service in the failed state, one finding for each, except the units listed here.
    case anyServiceFailed(id: UUID, excluding: [String], severity: HealthRuleSeverity, enabled: Bool)
    /// A container that is stopped, missing or fails its health check. Kept by name, so it survives a recreate.
    case containerDown(id: UUID, name: String, severity: HealthRuleSeverity, enabled: Bool)

    public var id: UUID {
        switch self {
        case .threshold(let id, _, _, _, _),
             .serviceFailed(let id, _, _, _),
             .portClosed(let id, _, _, _),
             .httpCheck(let id, _, _, _, _),
             .gpuThreshold(let id, _, _, _),
             .anyServiceFailed(let id, _, _, _),
             .containerDown(let id, _, _, _):
            return id
        }
    }

    public var enabled: Bool {
        switch self {
        case .threshold(_, _, _, _, let enabled),
             .serviceFailed(_, _, _, let enabled),
             .portClosed(_, _, _, let enabled),
             .httpCheck(_, _, _, _, let enabled),
             .gpuThreshold(_, _, _, let enabled),
             .anyServiceFailed(_, _, _, let enabled),
             .containerDown(_, _, _, let enabled):
            return enabled
        }
    }

    /// The same rule with the same ID, switched on or off.
    public func settingEnabled(_ enabled: Bool) -> HealthRule {
        switch self {
        case .threshold(let id, let metric, let warning, let critical, _):
            return .threshold(id: id, metric: metric, warning: warning, critical: critical, enabled: enabled)
        case .serviceFailed(let id, let serviceName, let severity, _):
            return .serviceFailed(id: id, serviceName: serviceName, severity: severity, enabled: enabled)
        case .portClosed(let id, let port, let severity, _):
            return .portClosed(id: id, port: port, severity: severity, enabled: enabled)
        case .httpCheck(let id, let name, let url, let severity, _):
            return .httpCheck(id: id, name: name, url: url, severity: severity, enabled: enabled)
        case .gpuThreshold(let id, let warning, let critical, _):
            return .gpuThreshold(id: id, warning: warning, critical: critical, enabled: enabled)
        case .anyServiceFailed(let id, let excluding, let severity, _):
            return .anyServiceFailed(id: id, excluding: excluding, severity: severity, enabled: enabled)
        case .containerDown(let id, let name, let severity, _):
            return .containerDown(id: id, name: name, severity: severity, enabled: enabled)
        }
    }

    /// What the rule watches, whatever its values: a server needs one rule for each. Two rules on the same
    /// thing would raise two alerts for one fault.
    public var subject: String {
        switch self {
        case .threshold(_, let metric, _, _, _): return "threshold|\(metric.rawValue)"
        case .serviceFailed(_, let serviceName, _, _): return "service|\(serviceName)"
        case .portClosed(_, let port, _, _): return "port|\(port)"
        case .httpCheck(_, _, let url, _, _): return "http|\(url)"
        case .gpuThreshold: return "gpu"
        case .anyServiceFailed: return "anyService"
        case .containerDown(_, let name, _, _): return "container|\(name)"
        }
    }
}

/// What the container list says about one container.
public enum HealthContainerState: Equatable, Sendable {
    case running
    case unhealthy
    /// Any other state, as the runtime names it ("exited", "restarting").
    case down(String)
    /// Listed, but without a state that can be read.
    case unknown

    init(_ container: ParsedContainer) {
        let status = container.statusString.lowercased()
        // Docker before 20.10 lists no state, only "Up 2 hours".
        let isUp = container.state == "running" || (container.state.isEmpty && status.hasPrefix("up"))
        if isUp {
            // "Up 2 hours (Paused)" is how the same old versions show a paused container.
            self = status.contains("(paused)") ? .down("paused") : (container.health == .unhealthy ? .unhealthy : .running)
        } else if ["exited", "paused", "restarting", "created", "dead", "removing", "stopped", "configured", "stopping"]
            .contains(container.state) {
            self = .down(container.state)
        } else if container.state.isEmpty, status.hasPrefix("exited") {
            self = .down("exited")
        } else {
            self = .unknown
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
    /// Listed containers by name. A name that is absent is a missing container only when the list was read
    /// (`BackgroundFactCoverage.containersEnumerated`).
    public var containers: [String: HealthContainerState]

    public init(
        cpuUsage: Double? = nil,
        memoryUsage: Double? = nil,
        diskUsage: Double? = nil,
        failedServices: Set<String> = [],
        openPorts: Set<Int> = [],
        httpResults: [String: Bool] = [:],
        gpuUsage: Double? = nil,
        containers: [String: HealthContainerState] = [:]
    ) {
        self.cpuUsage = cpuUsage
        self.memoryUsage = memoryUsage
        self.diskUsage = diskUsage
        self.failedServices = failedServices
        self.openPorts = openPorts
        self.httpResults = httpResults
        self.gpuUsage = gpuUsage
        self.containers = containers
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

/// The health rules saved per server. Snoozes, acknowledgements and firing alerts are keyed by rule ID; the default
/// rules have fixed IDs, so a server whose rules were never edited gets the same ones at every load.
public enum HealthRuleStore {
    public static let key = "com.nodex.healthRulesByServer"
    private static let legacyKey = "com.nodex.healthRules"
    /// Which defaults the saved rules were written with. Missing means before the rule for failed services.
    private static let versionKey = "com.nodex.healthRulesVersion"
    private static let version = 2

    /// Rules that cannot be read stay as stored.
    public static func load(for serverID: UUID, defaults: UserDefaults = .standard) -> [HealthRule] {
        if let saved = entries(defaults)[serverID].flatMap(rules) {
            let scoped = HealthRulePackPolicy.withoutRetiredDefaults(saved)
            // An empty list is the user's own choice, unless only retired defaults were in it.
            if !scoped.isEmpty || saved.isEmpty { return scoped }
        }
        if let data = defaults.data(forKey: legacyKey),
            let decoded = try? JSONDecoder().decode([HealthRule].self, from: data)
        {
            let legacy = HealthRulePackPolicy.withoutRetiredDefaults(decoded)
            if !legacy.isEmpty { return withServiceDefault(legacy) }
        }
        return HealthRulePackPolicy.pack(id: .baseline).rules
    }

    public static func save(_ rules: [HealthRule], for serverIDs: [UUID], defaults: UserDefaults = .standard) {
        guard !serverIDs.isEmpty, let json = json(rules) else { return }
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

    /// Drops the rules of every server that is not in `serverIDs`.
    public static func keepOnly(_ serverIDs: Set<UUID>, defaults: UserDefaults = .standard) {
        let all = entries(defaults)
        let kept = all.filter { serverIDs.contains($0.key) }
        guard kept.count < all.count else { return }
        write(kept, to: defaults)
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
        guard defaults.integer(forKey: versionKey) < version else { return all }
        // Once: earlier versions had no rule for failed services and no way to refuse one, so a server with
        // alerts on stayed silent about them. From then on the user's own list counts.
        let upgraded = all.mapValues { saved in rules(saved).map(withServiceDefault).flatMap(json) ?? saved }
        write(upgraded, to: defaults)
        return upgraded
    }

    private static func withServiceDefault(_ rules: [HealthRule]) -> [HealthRule] {
        HealthRulePackPolicy.adding([HealthRulePackPolicy.failedServiceDefault], to: rules)
    }

    private static func json(_ rules: [HealthRule]) -> [Any]? {
        guard let data = try? JSONEncoder().encode(rules) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [Any]
    }

    private static func rules(_ json: [Any]) -> [HealthRule]? {
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode([HealthRule].self, from: data)
    }

    private static func write(_ all: [UUID: [Any]], to defaults: UserDefaults) {
        let flat = all.flatMap { id, json in [id.uuidString as Any, json as Any] }
        guard let data = try? JSONSerialization.data(withJSONObject: flat) else { return }
        defaults.set(data, forKey: key)
        defaults.set(version, forKey: versionKey)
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
        // A unit with a rule of its own is left to that rule, so one failure raises one alert.
        let namedServices = Set(rules.compactMap { rule -> String? in
            guard case .serviceFailed(_, let serviceName, _, true) = rule else { return nil }
            return serviceName
        })
        return rules.flatMap { rule -> [HealthFinding] in
            guard rule.enabled else { return [] }
            if case .anyServiceFailed(let id, let excluding, let severity, _) = rule {
                return facts.failedServices
                    .filter { !namedServices.contains($0) && !excluding.contains($0) }
                    // The names come from the server and end up in a notification.
                    .filter { (try? SystemdUnitName($0, requireService: true)) != nil }
                    .sorted()
                    .map { serviceFinding(ruleID: id, serviceName: $0, severity: severity) }
            }
            return finding(for: rule, facts: facts, held: firing[rule.id]).map { [$0] } ?? []
        }
    }

    private static func finding(
        for rule: HealthRule, facts: HealthFacts, held: HealthRuleSeverity?
    ) -> HealthFinding? {
        switch rule {
        case .threshold(let id, let metric, let warning, let critical, _):
            guard let value = value(for: metric, facts: facts),
                let severity = thresholdSeverity(value: value, warning: warning, critical: critical, held: held)
            else { return nil }
            return HealthFinding(
                ruleID: id,
                title: "\(metric.rawValue.uppercased()) threshold",
                message: "\(metric.rawValue.uppercased()) is \(format(value))%",
                severity: severity
            )
        case .serviceFailed(let id, let serviceName, let severity, _):
            guard facts.failedServices.contains(serviceName) else { return nil }
            return serviceFinding(ruleID: id, serviceName: serviceName, severity: severity)
        case .anyServiceFailed:
            return nil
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
                let severity = thresholdSeverity(value: value, warning: warning, critical: critical, held: held)
            else { return nil }
            return HealthFinding(
                ruleID: id,
                title: "GPU threshold",
                message: "GPU usage is \(format(value))%",
                severity: severity
            )
        case .containerDown(let id, let name, let severity, _):
            guard let message = containerProblem(name: name, state: facts.containers[name]) else { return nil }
            return HealthFinding(ruleID: id, title: "Container problem: \(name)", message: message, severity: severity)
        }
    }

    /// The title of a failed-service finding, which also identifies the firing alert.
    static func failedServiceTitle(_ serviceName: String) -> String { "Service failed: \(serviceName)" }

    private static func serviceFinding(ruleID: UUID, serviceName: String, severity: HealthRuleSeverity) -> HealthFinding {
        HealthFinding(
            ruleID: ruleID,
            title: failedServiceTitle(serviceName),
            message: "\(serviceName) is in failed state.",
            severity: severity
        )
    }

    /// Callers drop the rule when the list was not read, so nil here is a container that is really gone.
    private static func containerProblem(name: String, state: HealthContainerState?) -> String? {
        switch state {
        case .running, .unknown: return nil
        case .unhealthy: return "\(name) runs but fails its health check."
        case .down(let word): return "\(name) is not running (\(word))."
        case nil: return "\(name) is not in the container list."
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
