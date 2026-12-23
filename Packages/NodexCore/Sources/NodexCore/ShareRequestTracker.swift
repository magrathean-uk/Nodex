import Foundation

/// Tracks the latest run of a tool so an older or superseded result is never offered as the new one. A tool also
/// begins a run when another server is selected, which retires whatever is still on its way.
public struct ShareRequestTracker: Equatable, Sendable {
    public struct Token: Equatable, Sendable {
        public let serverID: UUID?
        fileprivate let sequence: Int
    }

    private var latest = 0
    public init() {}

    public mutating func begin(serverID: UUID?) -> Token {
        latest += 1
        return Token(serverID: serverID, sequence: latest)
    }

    public func isCurrent(_ token: Token) -> Bool { token.sequence == latest }
}
