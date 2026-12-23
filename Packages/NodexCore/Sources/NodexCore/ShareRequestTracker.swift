import Foundation

/// Tracks the latest share-report attempt so an older or superseded result is never offered as the new one.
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
