import Foundation

/// Who is next in one background run. Dials only wait, so many run at once; a check on the host costs a
/// sign-in and memory, so few do. A server that stays silent holds one dial slot and nobody else's turn.
public struct BackgroundRunQueue: Sendable {
    public static let dialLimit = 8
    public static let measurementLimit = 3
    /// Seconds after which no dial and no check on a host starts. iOS ends the run at about 30, and a check on
    /// a host takes up to 10.
    public static let dialBudget: TimeInterval = 22
    public static let measurementBudget: TimeInterval = 18

    private var toDial: [UUID]
    private var toMeasure: [UUID] = []
    private var dialling = 0
    private var measuring = 0

    public init(order: [UUID]) {
        toDial = order
    }

    /// The next server to dial, or nil when every slot is taken, none is left or the time is up.
    public mutating func nextDial(elapsed: TimeInterval) -> UUID? {
        guard elapsed < Self.dialBudget, dialling < Self.dialLimit, !toDial.isEmpty else { return nil }
        dialling += 1
        return toDial.removeFirst()
    }

    /// A dial ended (or turned out not to be needed). A server with more to check joins the second queue.
    public mutating func finishedDial(_ id: UUID, needsMeasurement: Bool) {
        dialling = max(dialling - 1, 0)
        if needsMeasurement { toMeasure.append(id) }
    }

    /// The next server that answered and still has rules to check.
    public mutating func nextMeasurement(elapsed: TimeInterval) -> UUID? {
        guard elapsed < Self.measurementBudget, measuring < Self.measurementLimit, !toMeasure.isEmpty else { return nil }
        measuring += 1
        return toMeasure.removeFirst()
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
