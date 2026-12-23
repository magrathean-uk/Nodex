import Foundation

public struct AlertLocalOverrideState: Codable, Equatable, Sendable {
    public var acknowledgedAt: Date?
    public var snoozedUntil: Date?

    public init(acknowledgedAt: Date? = nil, snoozedUntil: Date? = nil) {
        self.acknowledgedAt = acknowledgedAt
        self.snoozedUntil = snoozedUntil
    }
}

public enum AlertLocalOverridePolicy {
    public static func acknowledge(
        current: AlertLocalOverrideState?,
        now: Date = .now
    ) -> AlertLocalOverrideState {
        var state = current ?? AlertLocalOverrideState()
        state.acknowledgedAt = now
        return state
    }

    public static func snooze(
        current: AlertLocalOverrideState?,
        duration: TimeInterval,
        now: Date = .now
    ) -> AlertLocalOverrideState {
        var state = current ?? AlertLocalOverrideState()
        state.snoozedUntil = now.addingTimeInterval(max(60, duration))
        return state
    }

    public static func clear() -> AlertLocalOverrideState? {
        nil
    }

    public static func isSnoozed(_ state: AlertLocalOverrideState?, now: Date = .now) -> Bool {
        guard let until = state?.snoozedUntil else { return false }
        return until > now
    }

    public static func isAcknowledged(_ state: AlertLocalOverrideState?) -> Bool {
        state?.acknowledgedAt != nil
    }
}
