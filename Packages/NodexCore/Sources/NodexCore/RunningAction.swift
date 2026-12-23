import Foundation

/// A service, container or power action that was sent, or is about to be, and has not reported its outcome.
public struct RunningAction: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let serverID: UUID
    /// The action's raw value.
    public let action: String
    /// The unit name or the container ID; the server's name for a power action.
    public let target: String
    /// The action and its target, as in "Restart nginx.service".
    public let title: String
    public let startedAt: Date

    public init(
        id: UUID = UUID(), serverID: UUID, action: String, target: String, title: String,
        startedAt: Date = Date()
    ) {
        self.id = id
        self.serverID = serverID
        self.action = action
        self.target = target
        self.title = title
        self.startedAt = startedAt
    }

    public var statusTitle: String { "\(title) is running" }

    /// `startTime` is the start as the screen writes a time.
    public func statusText(startTime: String) -> String {
        "Started at \(startTime). Nodex sends no other action to this server until it has ended."
    }

    /// What a further action on the server gets.
    public var refusal: String {
        "Nothing was sent: \(title) is still running on this server. Try again when it has ended."
    }
}

/// The running action of each server, at most one. The actions of a server share one shell, so a second one would
/// wait behind the first and run minutes after it was confirmed, when it may no longer be wanted.
public struct RunningActions: Equatable, Sendable {
    private var byServer: [UUID: RunningAction] = [:]

    public init() {}

    public func action(on serverID: UUID) -> RunningAction? { byServer[serverID] }

    /// Nil when `action` may be sent, and is noted as running. Otherwise the one that is in its way.
    public mutating func begin(_ action: RunningAction) -> RunningAction? {
        if let running = byServer[action.serverID] { return running }
        byServer[action.serverID] = action
        return nil
    }

    /// The outcome of `action` is known. One that began after it, on a later connection, stays.
    public mutating func end(_ action: RunningAction) {
        if byServer[action.serverID]?.id == action.id { byServer[action.serverID] = nil }
    }

    /// The connection ended, and with it the wait for an answer.
    public mutating func connectionEnded(on serverID: UUID) {
        byServer[serverID] = nil
    }
}
