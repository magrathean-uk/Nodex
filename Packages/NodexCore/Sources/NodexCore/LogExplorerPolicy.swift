import Foundation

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
