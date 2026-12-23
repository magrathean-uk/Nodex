import Foundation

/// Who is next in one background run. Dials only wait, so many run at once; a check on the host costs a
/// sign-in and memory, so few do. A server that stays silent holds one dial slot and nobody else's turn.
///
/// The server whose last turn is longest ago leads both queues. A turn is a dial that led to nothing more, or the
/// start of the check of the server's rules, so one that answered but got no such check leads the next run.
public struct BackgroundRunQueue: Sendable {
    public static let dialLimit = 8
    public static let measurementLimit = 3
    /// Seconds after which no dial and no check on a host starts. iOS ends the run at about 30, and a check on
    /// a host takes up to 10.
    public static let dialBudget: TimeInterval = 22
    public static let measurementBudget: TimeInterval = 18

    /// When each server last had its turn. Kept between runs, and saved after every step, because iOS can end a
    /// run at any moment.
    public private(set) var turns: [UUID: Date]
    private let turnsBefore: [UUID: Date]
    private let started: Date
    private let order: [UUID]
    private var toDial: [UUID]
    private var toMeasure: [UUID] = []
    private var dialling = 0
    private var measuring = 0

    public init(servers: [UUID], turns: [UUID: Date], started: Date) {
        // A turn dated ahead of the clock would keep its server at the back until that date.
        turnsBefore = turns.filter { servers.contains($0.key) && !ClockPolicy.isAhead($0.value, of: started) }
        self.turns = turnsBefore
        self.started = started
        order = BackgroundCheckOrder.order(servers, lastCheckedAt: turnsBefore)
        toDial = order
    }

    /// The next server to dial, or nil when every slot is taken, none is left or the time is up.
    public mutating func nextDial(elapsed: TimeInterval) -> UUID? {
        guard elapsed < Self.dialBudget, dialling < Self.dialLimit, !toDial.isEmpty else { return nil }
        dialling += 1
        let id = toDial.removeFirst()
        // Already now: a run that ends inside its first dials must not start with the same ones again.
        turns[id] = started.addingTimeInterval(elapsed)
        return id
    }

    /// A dial ended (or turned out not to be needed). A server with more to check joins the second queue and
    /// keeps its old place in the order until its rules get their turn.
    public mutating func finishedDial(_ id: UUID, needsMeasurement: Bool, elapsed: TimeInterval) {
        dialling = max(dialling - 1, 0)
        turns[id] = needsMeasurement ? turnsBefore[id] : started.addingTimeInterval(elapsed)
        if needsMeasurement { toMeasure.append(id) }
    }

    /// The next server that answered and still has rules to check, whichever answered first.
    public mutating func nextMeasurement(elapsed: TimeInterval) -> UUID? {
        guard elapsed < Self.measurementBudget, measuring < Self.measurementLimit,
            let id = order.first(where: toMeasure.contains)
        else { return nil }
        measuring += 1
        toMeasure.removeAll { $0 == id }
        turns[id] = started.addingTimeInterval(elapsed)
        return id
    }

    public mutating func finishedMeasurement() {
        measuring = max(measuring - 1, 0)
    }

    /// Servers that answered but for whose rules no time is left: they are reported with their rules unchecked.
    public mutating func takeUnmeasured(elapsed: TimeInterval) -> [UUID] {
        guard elapsed >= Self.measurementBudget else { return [] }
        defer { toMeasure = [] }
        return toMeasure
    }
}
