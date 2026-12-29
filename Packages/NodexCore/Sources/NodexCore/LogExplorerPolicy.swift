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

/// Log text as it is shown: a service can colour its own lines, and an old systemd colours them on a terminal
/// whatever it is told.
public enum LogText {
    public static func withoutTerminalCodes(_ text: String) -> String {
        guard text.unicodeScalars.contains("\u{1B}") else { return text }
        return text.replacingOccurrences(
            of: "\u{1B}(\\[[0-?]*[ -/]*[@-~]|[@-Z\\\\-_])", with: "", options: .regularExpression)
    }
}

/// Searches everything `source` prints and keeps the newest matches. grep's status 1 only says that nothing matched.
private func newestMatches(in source: String, search: String, field: String, lines: Int) throws -> String {
    guard search.count <= 120 else { throw CommandSafetyError.tooLong(field, max: 120) }
    let grep = "grep -iF -- \(try ShellArgument.quote(search, field: field))"
    return newestLines(of: source, through: "{ \(grep); [ \"$?\" -le 1 ] || printf 'grep' >&3; } | ", lines: lines)
}

/// The last lines that `source` prints, after `filter`. A pipe hides the exit status of the log command, and a log
/// that could not be read must not look like an empty one, so both statuses take a descriptor of their own. The last
/// status is that of the read.
private func newestLines(of source: String, through filter: String = "", lines: Int) -> String {
    "{ nodex_read=$( { { \(source); printf '%s:' \"$?\" >&3; } "
        + "| \(filter)tail -n \(lines) >&4; } 3>&1 ); } 4>&1; "
        + "[ \"$nodex_read\" = '0:' ]"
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

    /// "nginx" is read as "nginx.service"; a name that already ends in a unit type stays as it is.
    static func unit(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let unit = try? SystemdUnitName(name) { return unit.rawValue }
        return try SystemdUnitName(name + ".service").rawValue
    }

    /// With a search text the whole window is searched and `lines` limits the matches, not the lines searched.
    public static func command(for request: LogExplorerRequest, now: Date = Date()) throws -> String {
        let lookback = try BoundedRemoteInt.journalLookbackMinutes(request.minutesBack).value
        let count = try BoundedRemoteInt(valueClamped: request.lines, field: "Journal lines", min: 1, max: 2_000)
        let effectiveEnd = request.windowEnd.map { min($0, now) }
        var command: String
        if let effectiveEnd {
            let start = effectiveEnd.addingTimeInterval(-Double(lookback * 60))
            command =
                "\(HardenedCommandBuilder.journalctl) --since=\(try ShellArgument.quote(journalDateString(start), field: "journal date")) --until=\(try ShellArgument.quote(journalDateString(effectiveEnd), field: "journal date")) --no-pager --output=short-iso"
        } else {
            command = "\(HardenedCommandBuilder.journalctl) --since='-\(lookback) minutes' --no-pager --output=short-iso"
        }
        if let severity = request.severity {
            command += " -p \(severity.journalPriority)"
        }
        if let service = request.service?.trimmingCharacters(in: .whitespacesAndNewlines), !service.isEmpty {
            command += " -u \(try ShellArgument.quote(unit(service)))"
        }
        if let search = request.search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            return try newestMatches(in: command, search: search, field: "log search", lines: count.value)
        }
        return command + " --lines=\(count.value)"
    }
}

public enum DockerLogExplorerPolicy {
    /// To the microsecond: `ContainerLogPager` ends a page in the middle of a busy second. A start is rounded down and
    /// an end up, so that two pages that meet leave nothing out.
    private static func dockerDateString(_ date: Date, isEnd: Bool, formatter: ISO8601DateFormatter) -> String {
        let exact = date.timeIntervalSince1970 * 1_000_000
        // A `Date` can miss a whole microsecond by a little, which must not add another one to an end.
        let micros = isEnd ? (exact - 0.3).rounded(.up) : (exact + 0.3).rounded(.down)
        let seconds = (micros / 1_000_000).rounded(.down)
        let text = formatter.string(from: Date(timeIntervalSince1970: seconds))
        let rest = Int(micros - seconds * 1_000_000)
        return rest == 0 ? text : text.dropLast() + String(format: ".%06dZ", rest)
    }

    /// With a search text the whole window is searched and `lines` limits the matches, not the lines searched.
    /// The end is a time of the server's clock, so it is never compared with this device's.
    /// Docker and Podman apply `--tail` to the whole log and `--until` to what is left of it, so a window that ended
    /// before the newest lines comes back empty. With `readsWholeWindow` the server reads all of the window, which can
    /// take long, and `tail` limits its lines.
    public static func command(
        runtime: ContainerRuntimeBinary,
        container: String,
        lines: Int,
        sinceMinutes: Int,
        search: String? = nil,
        windowEnd: Date? = nil,
        readsWholeWindow: Bool = false
    ) throws -> String {
        let ref = try DockerObjectReference(container)
        let lineCount = BoundedRemoteInt.clamped(lines, min: 1, max: 2_000).value
        let since = BoundedRemoteInt.clamped(sinceMinutes, min: 1, max: 1_440).value
        let target = try ShellArgument.quote(ref.rawValue)
        var window = "--timestamps"
        if let windowEnd {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            let start = windowEnd.addingTimeInterval(-Double(since * 60))
            let startText = dockerDateString(start, isEnd: false, formatter: formatter)
            let endText = dockerDateString(windowEnd, isEnd: true, formatter: formatter)
            window += " --since \(try ShellArgument.quote(startText, field: "Docker log date"))"
            window += " --until \(try ShellArgument.quote(endText, field: "Docker log date"))"
        } else {
            window += " --since \(since)m"
        }
        if let search = search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            let matches = try newestMatches(
                in: "\(runtime.shellToken) logs \(window) \(target) 2>&1",
                search: search, field: "Docker log search", lines: lineCount)
            // The runtime prints its error among the log lines, where the search drops it: one more read shows it.
            return "\(DockerCommandPolicy.runtimePath); " + matches + " || { printf 'The log was not read completely.\\n'; "
                + "\(runtime.shellToken) logs --tail 1 \(target) 2>&1; false; }"
        }
        let runtimePath = "\(DockerCommandPolicy.runtimePath); "
        if windowEnd != nil, readsWholeWindow {
            return runtimePath + newestLines(of: "\(runtime.shellToken) logs \(window) \(target) 2>&1", lines: lineCount)
        }
        return runtimePath + "\(runtime.shellToken) logs --tail \(lineCount) \(window) \(target) 2>&1"
    }
}
