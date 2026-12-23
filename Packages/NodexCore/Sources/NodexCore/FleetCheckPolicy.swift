import Foundation

/// Why one short reading of a server the app is not connected to brought nothing.
public enum FleetCheckFailure: Equatable, Sendable {
    case noAnswer
    case signInRejected
    case hostKeyChanged
    /// No host key is stored, so nothing was sent: the user has to connect once and look at it.
    case hostKeyNotTrusted

    public var message: String {
        switch self {
        case .noAnswer: return "No answer"
        case .signInRejected: return "Sign-in rejected"
        case .hostKeyChanged: return "Host key changed"
        case .hostKeyNotTrusted: return "Host key not trusted yet"
        }
    }
}

/// When the servers the app is not connected to are read once for the Fleet Board, and what came of it.
public struct FleetCheckTracker: Equatable, Sendable {
    /// Servers read at the same time; each costs a sign-in.
    public static let parallelLimit = 3
    /// Seconds one server may take, from the connection to the answer.
    public static let timeLimit: TimeInterval = 15
    /// Coming back to Overview reads the servers again only after this long. A refresh by the user always does.
    public static let minimumInterval: TimeInterval = 120

    private struct Failure: Equatable, Sendable {
        var reason: FleetCheckFailure
        var at: Date
    }

    public private(set) var isRunning = false
    private var lastFinishedAt: Date?
    private var failures: [UUID: Failure] = [:]

    public init() {}

    /// The rules whose readings the one command gathers. Their limits are never judged here.
    public static var readings: [HealthRule] {
        [HealthMetric.cpu, .memory, .disk].map {
            .threshold(id: UUID(), metric: $0, warning: 100, critical: 100, enabled: true)
        }
    }

    /// False while a check runs, or when one that the user did not ask for would come too soon.
    public mutating func begin(at now: Date, userAsked: Bool) -> Bool {
        guard !isRunning else { return false }
        if !userAsked, let lastFinishedAt {
            // A clock that was set back must not hold the next check off for longer than the interval.
            let age = now.timeIntervalSince(lastFinishedAt)
            guard age < 0 || age >= Self.minimumInterval else { return false }
        }
        isRunning = true
        return true
    }

    /// A check that was cut short does not count, so the next one starts at once.
    public mutating func finish(at now: Date, completed: Bool) {
        isRunning = false
        if completed { lastFinishedAt = now }
    }

    public mutating func recordAnswer(from serverID: UUID) {
        failures[serverID] = nil
    }

    public mutating func recordFailure(_ reason: FleetCheckFailure, from serverID: UUID, at date: Date) {
        failures[serverID] = Failure(reason: reason, at: date)
    }

    /// Why the newest attempt brought nothing; nil when a reading arrived since, from this check or another way.
    public func failure(of serverID: UUID, lastSampleAt: Date?) -> FleetCheckFailure? {
        guard let failure = failures[serverID] else { return nil }
        if let lastSampleAt, lastSampleAt >= failure.at { return nil }
        return failure.reason
    }
}
