import Foundation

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

    /// What makes two saved searches the same one. A unit keeps its case, because systemd tells "app@Blue" from
    /// "app@blue"; the searched text does not, because the log search ignores case.
    public static func fingerprint(for savedSearch: SavedLogSearch) -> String {
        [
            savedSearch.kind.rawValue,
            savedSearch.service ?? "",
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
        return try LogExplorerPolicy.unit(trimmed)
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
