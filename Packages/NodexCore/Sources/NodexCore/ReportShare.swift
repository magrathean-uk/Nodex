import Foundation

/// Whether a report on screen can be shared, and if not, why: a missing Share button does not explain itself.
public enum ReportShare: Equatable, Sendable {
    case ready(URL)
    /// Exports are kept per server, so without a selected one nothing is written.
    case noServer
    case notWritten

    /// Calls `write` only for a selected server. Its error is not kept, because it can hold a file path.
    public init(serverID: UUID?, write: (UUID) throws -> URL) {
        guard let serverID else {
            self = .noServer
            return
        }
        do {
            self = .ready(try write(serverID))
        } catch {
            self = .notWritten
        }
    }

    public var url: URL? {
        if case .ready(let url) = self { return url }
        return nil
    }

    /// What to tell the user, with the way out; nil when the report can be shared.
    public var problem: String? {
        switch self {
        case .ready: return nil
        case .noServer: return "No server is selected, so this report cannot be shared. Select a server, then generate the report again."
        case .notWritten: return "The report could not be prepared for sharing. Generate it again to retry."
        }
    }
}
