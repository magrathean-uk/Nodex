import Foundation

/// The confirmed result of a capability check, reduced to what the guidance needs.
public struct CapabilityToolFacts: Equatable, Sendable {
    public var hasSystemctl: Bool
    public var hasJournalctl: Bool
    public var hasSudo: Bool
    public var hasSysstat: Bool
    public var hasSensors: Bool
    public var hasNvme: Bool
    public var hasEthtool: Bool
    public var tmuxWorks: Bool

    public init(
        hasSystemctl: Bool = false, hasJournalctl: Bool = false, hasSudo: Bool = false,
        hasSysstat: Bool = false, hasSensors: Bool = false, hasNvme: Bool = false,
        hasEthtool: Bool = false, tmuxWorks: Bool = false
    ) {
        self.hasSystemctl = hasSystemctl
        self.hasJournalctl = hasJournalctl
        self.hasSudo = hasSudo
        self.hasSysstat = hasSysstat
        self.hasSensors = hasSensors
        self.hasNvme = hasNvme
        self.hasEthtool = hasEthtool
        self.tmuxWorks = tmuxWorks
    }
}

public struct CapabilityChecklistRow: Equatable, Sendable {
    public enum State: Equatable, Sendable { case installed, missing, unverified }
    public let name: String
    public let state: State
    /// The reading this tool enables, shown beside a missing tool.
    public let measurement: String
    /// An optional package that can be installed; false for rows such as sudo.
    public let isInstallable: Bool
}

public struct CapabilityGuidance: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case pending
        case failed(String)
        case restricted
        case missingTools
        case complete
    }

    public let status: Status
    public let checklist: [CapabilityChecklistRow]
    /// Packages confirmed missing; the install suggestion is built from this list only.
    public let missingPackages: [String]
    /// Measurements limited by access, not by a missing package.
    public let restrictedMeasurements: [String]

    public var showsGuidance: Bool { status != .complete }
}

public enum CapabilityGuidancePolicy {
    public static func guidance(
        facts: CapabilityToolFacts?,
        isChecking: Bool,
        failure: String?,
        privilegedAccessConfigured: Bool,
        tmuxEnabled: Bool
    ) -> CapabilityGuidance {
        let names = rowDefinitions(tmuxEnabled: tmuxEnabled)
        let unverified = names.map {
            CapabilityChecklistRow(name: $0.name, state: .unverified, measurement: $0.measurement, isInstallable: $0.installable)
        }
        if isChecking {
            return .init(status: .pending, checklist: unverified, missingPackages: [], restrictedMeasurements: [])
        }
        if let failure {
            return .init(status: .failed(failure), checklist: unverified, missingPackages: [], restrictedMeasurements: [])
        }
        guard let facts else {
            return .init(status: .pending, checklist: unverified, missingPackages: [], restrictedMeasurements: [])
        }
        let rows = names.map { def in
            CapabilityChecklistRow(
                name: def.name, state: def.isPresent(facts) ? .installed : .missing,
                measurement: def.measurement, isInstallable: def.installable)
        }
        let missing = rows.filter { $0.isInstallable && $0.state == .missing }.map(\.name)
        var restricted: [String] = []
        if !privilegedAccessConfigured {
            if facts.hasSystemctl { restricted.append("Service actions") }
            if facts.hasJournalctl { restricted.append("Journal logs") }
            restricted.append("Full process stats")
        }
        let status: CapabilityGuidance.Status =
            !restricted.isEmpty ? .restricted : (missing.isEmpty ? .complete : .missingTools)
        return .init(status: status, checklist: rows, missingPackages: missing, restrictedMeasurements: restricted)
    }

    private struct Definition {
        let name: String
        let measurement: String
        let installable: Bool
        let isPresent: (CapabilityToolFacts) -> Bool
    }

    private static func rowDefinitions(tmuxEnabled: Bool) -> [Definition] {
        var rows = [
            Definition(name: "systemctl", measurement: "Service list", installable: false) { $0.hasSystemctl },
            Definition(name: "journalctl", measurement: "Journal logs", installable: false) { $0.hasJournalctl },
            Definition(name: "sudo", measurement: "Privileged readings", installable: false) { $0.hasSudo },
            Definition(name: "sysstat", measurement: "Advanced disk metrics", installable: true) { $0.hasSysstat },
            Definition(name: "lm-sensors", measurement: "Temperatures", installable: true) { $0.hasSensors },
            Definition(name: "nvme-cli", measurement: "NVMe health", installable: true) { $0.hasNvme },
            Definition(name: "ethtool", measurement: "Link speed", installable: true) { $0.hasEthtool },
        ]
        if tmuxEnabled {
            rows.append(Definition(name: "tmux", measurement: "tmux sessions", installable: true) { $0.tmuxWorks })
        }
        return rows
    }
}
