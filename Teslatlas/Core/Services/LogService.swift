import Foundation

@MainActor
@Observable
final class LogService {
    static let shared = LogService()

    enum Level: String, Codable {
        case info
        case warning
        case error
    }

    struct Entry: Codable, Identifiable {
        let id: UUID
        let timestamp: Date
        let level: Level
        let message: String
    }

    private(set) var entries: [Entry] = []
    var isEnabled: Bool = false

    private init() {}

    func log(_ message: String, level: Level = .info) {
        guard isEnabled else { return }
        entries.append(Entry(id: UUID(), timestamp: Date(), level: level, message: message))
        if entries.count > 5000 {
            entries.removeFirst(entries.count - 5000)
        }
    }

    func clearLogs() {
        entries.removeAll()
    }

    func exportLogs() -> URL? {
        guard !entries.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        let text = entries.map { entry in
            "\(formatter.string(from: entry.timestamp)) [\(entry.level.rawValue.uppercased())] \(entry.message)"
        }.joined(separator: "\n")

        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("teslatlas-logs.txt")
        do {
            try text.write(to: fileURL, atomically: true, encoding: .utf8)
            return fileURL
        } catch {
            return nil
        }
    }
}
