import Foundation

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

extension BoundedRemoteInt {
    init(valueClamped value: Int, field: String, min: Int, max: Int) throws {
        try self.init(Swift.min(Swift.max(value, min), max), field: field, min: min, max: max)
    }
}

func splitSections(_ raw: String) -> [String: String] {
    SectionedOutputParser.split(raw)
}

/// How a probe ended, printed by its command on a line of its own as "NODEX:<state>". A section without this
/// line was cut short or never ran, so it is no result either.
enum ProbeState: String {
    static let prefix = "NODEX:"

    case ok
    case absent
    case noTool = "no-tool"
    case denied
    case failed
    case stale
}

func probeState(_ section: String) -> ProbeState? {
    section.split(separator: "\n")
        .last { $0.hasPrefix(ProbeState.prefix) }
        .flatMap { ProbeState(rawValue: String($0.dropFirst(ProbeState.prefix.count))) }
}

func isBlank(_ text: String) -> Bool {
    text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

func notChecked(_ subject: String, _ reason: String) -> LinuxMonitorFinding {
    LinuxMonitorFinding(title: "\(subject) not checked", message: reason, severity: .info)
}

func percentValue(_ raw: String) -> Int? {
    Int(raw.replacingOccurrences(of: "%", with: ""))
}

/// The local address is the first column with a colon in ss and netstat lines; the last one is the peer.
func listeningPort(_ line: String) -> Int? {
    guard let portPart = line.split(whereSeparator: \.isWhitespace)
        .map(String.init)
        .first(where: { $0.contains(":") })?
        .split(separator: ":")
        .last
    else { return nil }
    return Int(portPart)
}

func label(_ key: String, in text: String) -> String? {
    let prefix = "\(key)="
    guard let range = text.range(of: prefix) else { return nil }
    let rest = text[range.upperBound...]
    let end = rest.firstIndex(where: { $0 == "," || $0 == "\"" }) ?? rest.endIndex
    let value = rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
}

func jsonString(_ key: String, in text: String) -> String? {
    guard let data = text.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let value = object[key] as? String,
          !value.isEmpty
    else { return nil }
    return value
}

func formatMonitorNumber(_ value: Double) -> String {
    String(format: "%.1f", value)
}

func shellQuoteLossy(_ raw: String) -> String {
    // A NUL cannot be passed in a shell argument; everything else is quoted as ShellArgument does.
    (try? ShellArgument.quote(raw.replacingOccurrences(of: "\0", with: ""))) ?? "''"
}
