import Foundation

/// Why a rule cannot be saved as entered.
public enum HealthRuleDraftError: Error, Equatable, LocalizedError, Sendable {
    case thresholds
    case serviceName
    case containerName
    case port
    case url
    case urlCredentials
    case checkName
    case duplicate

    public var errorDescription: String? {
        switch self {
        case .thresholds: return "The critical value must not be below the warning value."
        case .serviceName: return "Enter the name of a systemd service, such as nginx.service."
        case .containerName: return "Enter the name of one container, as the container list shows it."
        case .port: return "Enter a port from 1 to 65535."
        case .url: return "Enter a web address, such as https://example.com/health."
        case .urlCredentials: return "Leave the user name and password out of the address. Rules are not stored in the Keychain."
        case .checkName: return "Enter a shorter name on one line, that no other web check of this server has."
        case .duplicate: return "This server already has a rule for that. Edit the rule in the list instead."
        }
    }
}

/// The values of the rule editor. Text stays as typed until `rule(among:)` checks it.
public struct HealthRuleDraft: Equatable, Identifiable, Sendable {
    public enum Kind: String, CaseIterable, Hashable, Sendable {
        case cpu, memory, disk, gpu, anyService, service, container, port, web

        public var title: String {
            switch self {
            case .cpu: return "CPU"
            case .memory: return "Memory"
            case .disk: return "Disk"
            case .gpu: return "GPU"
            case .anyService: return "Any failed service"
            case .service: return "One service"
            case .container: return "Container"
            case .port: return "Port"
            case .web: return "Web address"
            }
        }

        public var isThreshold: Bool {
            switch self {
            case .cpu, .memory, .disk, .gpu: return true
            case .anyService, .service, .container, .port, .web: return false
            }
        }
    }

    /// The edited rule keeps its ID, because snoozes and firing alerts are matched by it.
    public let id: UUID
    public var kind: Kind
    public var enabled = true
    public var warning: Double = 80
    public var critical: Double = 95
    public var severity: HealthRuleSeverity = .critical
    /// A service, a container or the name of a web check.
    public var name = ""
    public var port = ""
    public var url = ""
    /// Services that the rule for any failed service leaves out, separated by commas, spaces or lines.
    public var excluded = ""

    public init(kind: Kind = .service) {
        id = UUID()
        self.kind = kind
    }

    public init(_ rule: HealthRule) {
        id = rule.id
        enabled = rule.enabled
        switch rule {
        case .threshold(_, let metric, let warning, let critical, _):
            switch metric {
            case .cpu: kind = .cpu
            case .memory: kind = .memory
            case .disk: kind = .disk
            }
            self.warning = warning
            self.critical = critical
        case .gpuThreshold(_, let warning, let critical, _):
            kind = .gpu
            self.warning = warning
            self.critical = critical
        case .serviceFailed(_, let serviceName, let severity, _):
            kind = .service
            name = serviceName
            self.severity = severity
        case .anyServiceFailed(_, let excluding, let severity, _):
            kind = .anyService
            excluded = excluding.joined(separator: ", ")
            self.severity = severity
        case .containerDown(_, let container, let severity, _):
            kind = .container
            name = container
            self.severity = severity
        case .portClosed(_, let port, let severity, _):
            kind = .port
            self.port = String(port)
            self.severity = severity
        case .httpCheck(_, let name, let url, let severity, _):
            kind = .web
            self.name = name
            self.url = url
            self.severity = severity
        }
    }

    /// The rule as entered, or a `HealthRuleDraftError`. `existing` are the server's rules; the edited one may be
    /// among them.
    public func rule(among existing: [HealthRule]) throws -> HealthRule {
        let others = existing.filter { $0.id != id }
        let rule = try checkedRule(others: others)
        guard !others.contains(where: { $0.subject == rule.subject }) else { throw HealthRuleDraftError.duplicate }
        return rule
    }

    private func checkedRule(others: [HealthRule]) throws -> HealthRule {
        switch kind {
        case .cpu: return try threshold(.cpu)
        case .memory: return try threshold(.memory)
        case .disk: return try threshold(.disk)
        case .gpu:
            try checkThresholds()
            return .gpuThreshold(id: id, warning: warning, critical: critical, enabled: enabled)
        case .anyService:
            let units = try excluded.split { $0 == "," || $0.isWhitespace }.map { try Self.serviceName(String($0)) }
            return .anyServiceFailed(id: id, excluding: units, severity: severity, enabled: enabled)
        case .service:
            return .serviceFailed(
                id: id, serviceName: try Self.serviceName(name), severity: severity, enabled: enabled)
        case .container:
            guard let container = try? DockerObjectReference(name).rawValue else {
                throw HealthRuleDraftError.containerName
            }
            return .containerDown(id: id, name: container, severity: severity, enabled: enabled)
        case .port:
            return .portClosed(id: id, port: try checkedPort(), severity: severity, enabled: enabled)
        case .web:
            let address = try checkedURL()
            // Results are read back by name, so two checks must not share one.
            let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let checkName = label.isEmpty ? address.host : label
            let taken = others.contains { other in
                guard case .httpCheck(_, let otherName, _, _, _) = other else { return false }
                return otherName == checkName
            }
            guard !taken, checkName.count <= 80,
                !checkName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { throw HealthRuleDraftError.checkName }
            return .httpCheck(id: id, name: checkName, url: address.text, severity: severity, enabled: enabled)
        }
    }

    private func threshold(_ metric: HealthMetric) throws -> HealthRule {
        try checkThresholds()
        return .threshold(id: id, metric: metric, warning: warning, critical: critical, enabled: enabled)
    }

    private func checkThresholds() throws {
        guard warning > 0, warning <= critical, critical <= 100 else { throw HealthRuleDraftError.thresholds }
    }

    /// "nginx" means nginx.service; a name with another unit type is refused, because only services are listed.
    private static func serviceName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = (try? SystemdUnitName(trimmed)) == nil && !trimmed.isEmpty ? trimmed + ".service" : trimmed
        guard let unit = try? SystemdUnitName(full, requireService: true).rawValue else {
            throw HealthRuleDraftError.serviceName
        }
        return unit
    }

    private func checkedPort() throws -> Int {
        // The number pad of some languages types its own digits.
        let digits = port.trimmingCharacters(in: .whitespacesAndNewlines).map(\.wholeNumberValue)
        guard !digits.isEmpty, digits.count <= 5 else { throw HealthRuleDraftError.port }
        var value = 0
        for digit in digits {
            guard let digit, (0...9).contains(digit) else { throw HealthRuleDraftError.port }
            value = value * 10 + digit
        }
        guard (1...65_535).contains(value) else { throw HealthRuleDraftError.port }
        return value
    }

    private func checkedURL() throws -> (text: String, host: String) {
        var text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, !text.contains("://") { text = "https://" + text }
        guard text.count <= 2_048,
            text.unicodeScalars.allSatisfy({
                !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)
            }),
            let parts = URLComponents(string: text),
            let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = parts.host, !host.isEmpty
        else { throw HealthRuleDraftError.url }
        guard parts.user == nil, parts.password == nil else { throw HealthRuleDraftError.urlCredentials }
        return (text, host)
    }
}
