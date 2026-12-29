import Foundation

/// Why one short reading of a server the app is not connected to brought nothing.
public enum FleetCheckFailure: Equatable, Sendable {
    case noAnswer
    case signInRejected
    /// The credential went out and nobody answered it.
    case signInNotAnswered
    case hostKeyChanged
    /// No host key is stored, so nothing was sent: the user has to connect once and look at it.
    case hostKeyNotTrusted
    /// The stored host keys could not be read or written.
    case hostKeyNotChecked

    /// What a sign-in that brought no reading says about the server.
    public init(_ outcome: BackgroundSignInOutcome) {
        switch outcome {
        case .notKnown, .accepted, .signInCutOff: self = .noAnswer
        case .credentialRejected: self = .signInRejected
        case .signInNotAnswered: self = .signInNotAnswered
        case .hostKeyChanged: self = .hostKeyChanged
        case .hostKeyNotTrusted: self = .hostKeyNotTrusted
        }
    }

    public var message: String {
        switch self {
        case .noAnswer: return "No answer"
        case .signInRejected: return "Sign-in rejected"
        case .signInNotAnswered: return "Sign-in not answered"
        case .hostKeyChanged: return "Host key changed"
        case .hostKeyNotTrusted: return "Host key not trusted yet"
        case .hostKeyNotChecked: return "Host key could not be checked"
        }
    }
}

/// Which of the servers the app is not connected to are read once for the Fleet Board, when, and what came of it.
public struct FleetCheckTracker: Equatable, Sendable {
    /// Servers read at the same time; each costs a sign-in.
    public static let parallelLimit = 3
    /// Seconds one server may take, from the connection to the answer.
    public static let timeLimit: TimeInterval = 15
    /// Coming back to Overview reads a server again only this long after its last turn began, however that ended.
    /// A refresh by the user may ask sooner.
    public static let minimumInterval: TimeInterval = 120

    /// One server's turn. Its result counts only while `finish` accepts it.
    public struct Turn: Equatable, Sendable {
        public let serverID: UUID
        fileprivate let number: Int
    }

    private struct Request: Equatable, Sendable {
        var serverID: UUID
        var userAsked: Bool
    }

    private struct Failure: Equatable, Sendable {
        var reason: FleetCheckFailure
        var at: Date
        /// The date of the newest reading when the attempt failed. That reading is older, whatever the dates say.
        var sampleBefore: Date?
    }

    public private(set) var isRunning = false
    private var queue: [Request] = []
    /// The number of the turn that each server being read now is in.
    private var turns: [UUID: Int] = [:]
    private var lastTurnNumber = 0
    private var turnBeganAt: [UUID: Date] = [:]
    private var askedInThisRun: Set<UUID> = []
    private var failures: [UUID: Failure] = [:]

    public init() {}

    /// The rules whose readings the one command gathers. Their limits are never judged here.
    public static var readings: [HealthRule] {
        [HealthMetric.cpu, .memory, .disk].map {
            .threshold(id: UUID(), metric: $0, warning: 100, critical: 100, enabled: true)
        }
    }

    /// Queues the servers that are due. True when the caller has to start a run for them; false when none is due or
    /// the run that goes on takes them along. `isReadable` is asked only about a server that would join the queue,
    /// because its answer may need a look into the Keychain.
    public mutating func request(
        _ serverIDs: [UUID], at now: Date, userAsked: Bool, isReadable: (UUID) -> Bool = { _ in true }
    ) -> Bool {
        if !isRunning { askedInThisRun = [] }
        for id in serverIDs where turns[id] == nil {
            if let index = queue.firstIndex(where: { $0.serverID == id }) {
                queue[index].userAsked = queue[index].userAsked || userAsked
            } else if isDue(id, at: now, userAsked: userAsked), isReadable(id) {
                queue.append(Request(serverID: id, userAsked: userAsked))
            }
        }
        guard !isRunning, !queue.isEmpty else { return false }
        isRunning = true
        return true
    }

    private func isDue(_ serverID: UUID, at now: Date, userAsked: Bool) -> Bool {
        if userAsked { return !askedInThisRun.contains(serverID) }
        guard let beganAt = turnBeganAt[serverID] else { return true }
        // A clock that was set back must not hold the next check off for longer than the interval.
        let age = now.timeIntervalSince(beganAt)
        return age < 0 || age >= Self.minimumInterval
    }

    /// The next server to read now, or nil when none waits, enough are being read or the run was stopped.
    /// `mayRead` looks at a server right before its turn, because much can change while it waits. It gets whether
    /// the user asked for this server; one that it turns away was not contacted and does not count as checked.
    public mutating func nextTurn(at now: Date, mayRead: (UUID, _ userAsked: Bool) -> Bool) -> Turn? {
        guard isRunning, turns.count < Self.parallelLimit else { return nil }
        while !queue.isEmpty {
            let request = queue.removeFirst()
            guard mayRead(request.serverID, request.userAsked) else { continue }
            lastTurnNumber += 1
            turns[request.serverID] = lastTurnNumber
            turnBeganAt[request.serverID] = now
            askedInThisRun.insert(request.serverID)
            return Turn(serverID: request.serverID, number: lastTurnNumber)
        }
        return nil
    }

    /// Ends a turn. False when its result says nothing any more, because the server was forgotten meanwhile.
    public mutating func finish(_ turn: Turn) -> Bool {
        guard turns[turn.serverID] == turn.number else { return false }
        turns[turn.serverID] = nil
        return true
    }

    /// The run is over or was cut short: nobody else is contacted. Turns that began still finish.
    public mutating func stop() {
        isRunning = false
        queue = []
    }

    /// The server was deleted or signs in another way now: what is known, or still on its way, is about before.
    public mutating func forget(_ serverID: UUID) {
        turns[serverID] = nil
        turnBeganAt[serverID] = nil
        askedInThisRun.remove(serverID)
        failures[serverID] = nil
    }

    public mutating func recordAnswer(from serverID: UUID) {
        failures[serverID] = nil
    }

    /// `lastSampleAt` is the date of the newest reading that the app has of the server by then.
    public mutating func recordFailure(
        _ reason: FleetCheckFailure, from serverID: UUID, at date: Date, lastSampleAt: Date?
    ) {
        failures[serverID] = Failure(reason: reason, at: date, sampleBefore: lastSampleAt)
    }

    /// Why the newest attempt brought nothing; nil when a reading arrived since, from this check or another way.
    /// After the clock was set back, a date ahead of it proves nothing: neither that a reading is newer than the
    /// failure, nor that the failure is newer than a reading.
    public func failure(of serverID: UUID, lastSampleAt: Date?, now: Date) -> FleetCheckFailure? {
        guard let failure = failures[serverID] else { return nil }
        guard let lastSampleAt, lastSampleAt != failure.sampleBefore else { return failure.reason }
        let arrivedSince = lastSampleAt == failure.at || ClockPolicy.replaces(lastSampleAt, failure.at, now: now)
        return arrivedSince ? nil : failure.reason
    }

    /// The servers whose newest attempt brought nothing come first, so that a short list does not leave them out.
    public func failuresFirst(_ servers: [FleetUnpolledServer], now: Date) -> [FleetUnpolledServer] {
        let failed = servers.filter { failure(of: $0.id, lastSampleAt: $0.lastSampleAt, now: now) != nil }
        guard !failed.isEmpty else { return servers }
        let ids = Set(failed.map(\.id))
        return failed + servers.filter { !ids.contains($0.id) }
    }
}
