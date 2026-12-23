import Foundation

public enum CommandSafetyError: Error, Equatable, LocalizedError, Sendable {
    case emptyValue(String)
    case tooLong(String, max: Int)
    case containsNUL(String)
    case invalidValue(String)
    case outOfRange(String, min: Int, max: Int)

    public var errorDescription: String? {
        switch self {
        case .emptyValue(let field):
            return "Missing required \(field)."
        case .tooLong(let field, let max):
            return "\(field) is too long. Maximum length is \(max)."
        case .containsNUL(let field):
            return "\(field) contains unsupported control characters."
        case .invalidValue(let field):
            return "\(field) contains unsupported characters."
        case .outOfRange(let field, let min, let max):
            return "\(field) must be between \(min) and \(max)."
        }
    }
}

public enum ShellArgument: Sendable {
    public static func quote(_ raw: String, field: String = "value") throws -> String {
        guard !raw.unicodeScalars.contains(where: { $0.value == 0 }) else {
            throw CommandSafetyError.containsNUL(field)
        }
        return quoteScalars(raw)
    }

    /// Scalar by scalar: a quote followed by a combining mark or joiner is one Character with it, so a
    /// character-wise replace leaves that quote open. Does not reject NUL; `quote` does.
    static func quoteScalars(_ raw: String) -> String {
        var quoted = "'"
        for scalar in raw.unicodeScalars {
            if scalar == "'" {
                quoted += "'\"'\"'"
            } else {
                quoted.unicodeScalars.append(scalar)
            }
        }
        return quoted + "'"
    }
}

public struct BoundedRemoteInt: Equatable, Sendable {
    public let value: Int

    public init(_ value: Int, field: String, min: Int, max: Int) throws {
        guard value >= min, value <= max else {
            throw CommandSafetyError.outOfRange(field, min: min, max: max)
        }
        self.value = value
    }

    /// Escape hatch for callers that have proven the value is in range by
    /// construction (see `clamped` below). Private so external callers can't
    /// bypass the public throwing init.
    private init(unchecked value: Int) {
        self.value = value
    }

    public static func clamped(_ value: Int, min: Int, max: Int) -> BoundedRemoteInt {
        // Safe-by-construction: `bounded` is guaranteed in [min, max] before
        // the call. Replaces the prior `try! BoundedRemoteInt(...)` so this
        // path can never trigger a runtime crash on an unreachable throw.
        let bounded = Swift.min(Swift.max(value, min), max)
        return BoundedRemoteInt(unchecked: bounded)
    }

    public static func journalLookbackMinutes(_ value: Int) throws -> BoundedRemoteInt {
        try BoundedRemoteInt(value, field: "Journal lookback", min: 1, max: 1_440)
    }

    public static func recentJournalLines(_ value: Int) throws -> BoundedRemoteInt {
        try BoundedRemoteInt(value, field: "Journal lines", min: 1, max: 1_000)
    }

    public static func serviceLogLines(_ value: Int) throws -> BoundedRemoteInt {
        try BoundedRemoteInt(value, field: "Service log lines", min: 1, max: 500)
    }

    public static func dockerLogLines(_ value: Int) throws -> BoundedRemoteInt {
        try BoundedRemoteInt(value, field: "Container log lines", min: 1, max: 2_000)
    }

    public static func tmuxCaptureLines(_ value: Int) throws -> BoundedRemoteInt {
        try BoundedRemoteInt(value, field: "tmux capture lines", min: 1, max: 5_000)
    }
}

/// systemd unit and container names are ASCII on the server; CharacterSet.alphanumerics also holds combining marks.
private let asciiAlphanumerics = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")

public struct SystemdUnitName: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public var description: String { rawValue }

    private static let allowed = asciiAlphanumerics.union(CharacterSet(charactersIn: "-_.@:\\"))
    private static let allowedSuffixes: Set<String> = [
        ".service", ".socket", ".timer", ".target", ".path", ".mount", ".automount", ".slice",
        ".scope", ".device", ".swap",
    ]

    public init(_ raw: String, requireService: Bool = false) throws {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw CommandSafetyError.emptyValue("systemd unit") }
        guard value.count <= 256 else { throw CommandSafetyError.tooLong("systemd unit", max: 256) }
        guard !value.hasPrefix("-") else { throw CommandSafetyError.invalidValue("systemd unit") }
        guard !value.unicodeScalars.contains(where: { $0.value == 0 }) else {
            throw CommandSafetyError.containsNUL("systemd unit")
        }
        guard value.unicodeScalars.allSatisfy({ Self.allowed.contains($0) }) else {
            throw CommandSafetyError.invalidValue("systemd unit")
        }
        if requireService {
            guard value.hasSuffix(".service") else {
                throw CommandSafetyError.invalidValue("systemd service")
            }
        } else {
            guard Self.allowedSuffixes.contains(where: { value.hasSuffix($0) }) else {
                throw CommandSafetyError.invalidValue("systemd unit")
            }
        }
        self.rawValue = value
    }
}

public struct DockerObjectReference: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public var description: String { rawValue }

    private static let allowed = asciiAlphanumerics.union(CharacterSet(charactersIn: "-_."))

    public init(_ raw: String) throws {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw CommandSafetyError.emptyValue("container reference") }
        guard value.count <= 128 else {
            throw CommandSafetyError.tooLong("container reference", max: 128)
        }
        guard !value.hasPrefix("-") else { throw CommandSafetyError.invalidValue("container reference") }
        guard !value.unicodeScalars.contains(where: { $0.value == 0 }) else {
            throw CommandSafetyError.containsNUL("container reference")
        }
        guard value.unicodeScalars.allSatisfy({ Self.allowed.contains($0) }) else {
            throw CommandSafetyError.invalidValue("container reference")
        }
        self.rawValue = value
    }
}

public enum ContainerRuntimeBinary: String, CaseIterable, Sendable {
    case docker = "docker"
    case podman = "podman"
    case snapDocker = "/snap/bin/docker"
    case usrBinDocker = "/usr/bin/docker"
    case usrLocalBinDocker = "/usr/local/bin/docker"

    public init(discovered raw: String) throws {
        guard let value = ContainerRuntimeBinary(rawValue: raw) else {
            throw CommandSafetyError.invalidValue("container runtime")
        }
        self = value
    }

    public var shellToken: String { rawValue }
}

public struct TmuxSessionName: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public var description: String { rawValue }

    private static let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))

    public init(_ raw: String) throws {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw CommandSafetyError.emptyValue("tmux session") }
        guard value.count <= 64 else { throw CommandSafetyError.tooLong("tmux session", max: 64) }
        guard !value.hasPrefix("-") else { throw CommandSafetyError.invalidValue("tmux session") }
        guard value.unicodeScalars.allSatisfy({ Self.allowed.contains($0) }) else {
            throw CommandSafetyError.invalidValue("tmux session")
        }
        self.rawValue = value
    }

    /// Escape hatch for callers that have proven the value would pass the
    /// public throwing init's validation (see `defaultName` below). Private
    /// so external callers can't bypass.
    private init(unchecked rawValue: String) {
        self.rawValue = rawValue
    }

    public static func defaultName(serverIDPrefix: String) -> TmuxSessionName {
        // Safe-by-construction:
        // - prefix `"nodex_"` is alphanumeric + underscore (both in `allowed`)
        // - `cleaned` chars are letters/numbers per the filter contract
        // - composed name never starts with "-"
        // - max length: 6 ("nodex_") + 8 (cleaned cap) = 14, well under 64
        // Replaces the prior `try! TmuxSessionName(...)` to eliminate the
        // unreachable-throw runtime-crash class entirely.
        let cleaned = serverIDPrefix.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(8)
        return TmuxSessionName(unchecked: "nodex_\(cleaned.isEmpty ? "server" : String(cleaned))")
    }
}

public enum HardenedCommandBuilder {
    /// The shell is a colour terminal, where journalctl colours even its JSON. Set on the command itself, because
    /// sudo resets the environment; a pipe to `cat` would hide journalctl's exit status.
    public static let journalctl = "SYSTEMD_COLORS=0 journalctl"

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

    private static func dockerDateString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    public static func recentJournal(minutesBack: Int, lines: Int, useRoot: Bool) throws -> String {
        let lookback = try BoundedRemoteInt.journalLookbackMinutes(minutesBack).value
        let count = try BoundedRemoteInt.recentJournalLines(lines).value
        let base = "\(journalctl) --since='-\(lookback) minutes' --output=json --no-pager --lines=\(count)"
        return useRoot ? "sudo -n sh -c \(try ShellArgument.quote(base))" : base
    }

    /// The journal as the alerts check reads it: errors and worse from every source, and everything the failed
    /// units logged. Unfiltered, routine messages would use up the line limit and push errors out unseen.
    public static func recentJournalWindow(
        minutesBack: Int,
        lines: Int,
        useRoot: Bool,
        windowEnd: Date?,
        failedUnits: [String] = []
    ) throws -> String {
        let lookback = try BoundedRemoteInt.journalLookbackMinutes(minutesBack).value
        let count = try BoundedRemoteInt.recentJournalLines(lines).value
        // Few enough units to fit the shell's input line; an invalid name never reaches the command.
        let units = try failedUnits
            .compactMap { try? SystemdUnitName($0, requireService: true) }
            .prefix(10)
            .map { try ShellArgument.quote("_SYSTEMD_UNIT=\($0.rawValue)", field: "systemd unit") }
        let matches = (["PRIORITY=0 PRIORITY=1 PRIORITY=2 PRIORITY=3"] + units).joined(separator: " + ")

        let base: String
        if let windowEnd {
            let start = windowEnd.addingTimeInterval(-Double(lookback * 60))
            base =
                "\(journalctl) --since=\(try ShellArgument.quote(journalDateString(start), field: "journal date")) --until=\(try ShellArgument.quote(journalDateString(windowEnd), field: "journal date")) --output=json --no-pager --lines=\(count) \(matches)"
        } else {
            base = "\(journalctl) --since='-\(lookback) minutes' --output=json --no-pager --lines=\(count) \(matches)"
        }

        return useRoot ? "sudo -n sh -c \(try ShellArgument.quote(base))" : base
    }

    public static func serviceJournal(unit: String, lines: Int, useRoot: Bool) throws -> String {
        let validated = try SystemdUnitName(unit, requireService: true)
        let count = try BoundedRemoteInt.serviceLogLines(lines).value
        let base = "\(journalctl) -xeu \(try ShellArgument.quote(validated.rawValue)) --no-pager --lines=\(count)"
        return useRoot ? "sudo -n sh -c \(try ShellArgument.quote(base))" : base
    }

    /// ISO times, so that `ServiceJournalPage` can tell where a page that reached the line limit begins.
    public static func serviceJournalWindow(
        unit: String,
        minutesBack: Int,
        lines: Int,
        useRoot: Bool,
        windowEnd: Date?
    ) throws -> String {
        let validated = try SystemdUnitName(unit, requireService: true)
        let lookback = try BoundedRemoteInt.journalLookbackMinutes(minutesBack).value
        let count = try BoundedRemoteInt.serviceLogLines(lines).value

        let base: String
        if let windowEnd {
            let start = windowEnd.addingTimeInterval(-Double(lookback * 60))
            base =
                "\(journalctl) -u \(try ShellArgument.quote(validated.rawValue)) --since=\(try ShellArgument.quote(journalDateString(start), field: "journal date")) --until=\(try ShellArgument.quote(journalDateString(windowEnd), field: "journal date")) --output=short-iso --no-pager --lines=\(count)"
        } else {
            base =
                "\(journalctl) -u \(try ShellArgument.quote(validated.rawValue)) --since='-\(lookback) minutes' --output=short-iso --no-pager --lines=\(count)"
        }

        return useRoot ? "sudo -n sh -c \(try ShellArgument.quote(base))" : base
    }

    public static func serviceDetails(unit: String, useRoot: Bool) throws -> String {
        let validated = try SystemdUnitName(unit, requireService: true)
        let properties = [
            "Id", "Description", "LoadState", "ActiveState", "SubState", "UnitFileState",
            "Result", "MainPID", "ExecMainStatus", "ExecMainCode", "FragmentPath", "User",
            "ActiveEnterTimestamp", "ExecMainStartTimestamp", "ExecMainExitTimestamp"
        ].joined(separator: ",")
        let base =
            "systemctl show \(try ShellArgument.quote(validated.rawValue)) --no-pager --property=\(properties)"
        return useRoot ? "sudo -n sh -c \(try ShellArgument.quote(base))" : base
    }

    // The list and the statistics keep the runtime's error text: it says whether the daemon is stopped or the
    // account is refused. The parsers read JSON lines only, so a warning between them does no harm.
    public static func dockerList(binary: ContainerRuntimeBinary) -> String {
        "export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin:/snap/bin:/usr/bin:/bin; \(binary.shellToken) ps -a --format '{{json .}}'"
    }

    public static func dockerStats(binary: ContainerRuntimeBinary) -> String {
        "export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin:/snap/bin:/usr/bin:/bin; \(binary.shellToken) stats --no-stream --format '{{json .}}'"
    }

    public static func dockerImages(binary: ContainerRuntimeBinary) -> String {
        "export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin:/snap/bin:/usr/bin:/bin; \(binary.shellToken) images --format '{{json .}}' 2>/dev/null"
    }

    public static func dockerAction(
        binary: ContainerRuntimeBinary,
        action: DockerCommandAction,
        container: String
    ) throws -> String {
        let ref = try DockerObjectReference(container)
        return "export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin:/snap/bin:/usr/bin:/bin; \(binary.shellToken) \(action.rawValue) \(try ShellArgument.quote(ref.rawValue)) 2>&1"
    }

    public static func dockerLogs(
        binary: ContainerRuntimeBinary,
        container: String,
        lines: Int
    ) throws -> String {
        let ref = try DockerObjectReference(container)
        let count = try BoundedRemoteInt.dockerLogLines(lines).value
        return "export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin:/snap/bin:/usr/bin:/bin; \(binary.shellToken) logs --tail \(count) --timestamps \(try ShellArgument.quote(ref.rawValue)) 2>&1"
    }

    public static func dockerEvents(
        binary: ContainerRuntimeBinary,
        container: String,
        sinceMinutes: Int,
        windowEnd: Date?
    ) throws -> String {
        let ref = try DockerObjectReference(container)
        let lookback = BoundedRemoteInt.clamped(sinceMinutes, min: 1, max: 1_440).value
        let base =
            "export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin:/snap/bin:/usr/bin:/bin; \(binary.shellToken) events --filter type=container --filter container=\(try ShellArgument.quote(ref.rawValue)) --format '{{json .}}'"
        if let windowEnd {
            let start = windowEnd.addingTimeInterval(-Double(lookback * 60))
            return "\(base) --since \(try ShellArgument.quote(dockerDateString(start), field: "Docker event date")) --until \(try ShellArgument.quote(dockerDateString(windowEnd), field: "Docker event date")) 2>/dev/null"
        }
        return "\(base) --since \(lookback)m 2>/dev/null"
    }

    public static func tmuxCapture(session: String, lines: Int) throws -> String {
        let name = try TmuxSessionName(session)
        let count = try BoundedRemoteInt.tmuxCaptureLines(lines).value
        return "tmux capture-pane -pt \(try ShellArgument.quote(name.rawValue)) -S -\(count) 2>/dev/null"
    }

    public static func tmuxSendLiteral(session: String, text: String) throws -> String {
        let name = try TmuxSessionName(session)
        guard !text.unicodeScalars.contains(where: { $0.value == 0 }) else {
            throw CommandSafetyError.containsNUL("tmux command text")
        }
        guard text.utf8.count <= 4_096 else {
            throw CommandSafetyError.tooLong("tmux command text", max: 4_096)
        }
        return "tmux send-keys -t \(try ShellArgument.quote(name.rawValue)) -l -- \(try ShellArgument.quote(text))"
    }
}
