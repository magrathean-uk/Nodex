import Foundation

public struct AlertLocalOverrideState: Codable, Equatable, Sendable {
    public var acknowledgedAt: Date?
    public var snoozedUntil: Date?
    /// Background alerts: the findings that the acknowledgement was given for. Nil when that is not known, as in state
    /// stored by 2027.1.0 and earlier.
    public var acknowledgedFindingIDs: [String]?

    public init(acknowledgedAt: Date? = nil, snoozedUntil: Date? = nil) {
        self.acknowledgedAt = acknowledgedAt
        self.snoozedUntil = snoozedUntil
    }
}

public enum AlertLocalOverridePolicy {
    /// Nodex sees a recovery only when it checks. After this time an acknowledgement no longer vouches that the
    /// failure is still the same one.
    public static let acknowledgementLifetime: TimeInterval = 7 * 24 * 60 * 60

    public static func acknowledge(
        current: AlertLocalOverrideState?,
        findingIDs: [String] = [],
        now: Date = .now
    ) -> AlertLocalOverrideState {
        var state = current ?? AlertLocalOverrideState()
        state.acknowledgedAt = now
        state.acknowledgedFindingIDs = findingIDs.isEmpty ? nil : findingIDs.sorted()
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

    public static func isSnoozed(_ state: AlertLocalOverrideState?, now: Date = .now) -> Bool {
        guard let until = state?.snoozedUntil else { return false }
        return until > now
    }

    public static func isAcknowledged(_ state: AlertLocalOverrideState?) -> Bool {
        state?.acknowledgedAt != nil
    }

    // MARK: - Keys of the alerts list

    private static let systemPrefix = "system|"

    /// What an override belongs to. A failed service is one alert whatever it logs, so its unit is the key; any other
    /// alert is known only by its text.
    public static func key(service: String?, category: String, message: String) -> String {
        service ?? "\(systemPrefix)\(category)|\(message)"
    }

    /// Earlier versions keyed a service alert as `service|category|message`. Its overrides move to the service.
    public static func migratingKeys(
        _ overrides: [String: AlertLocalOverrideState]
    ) -> [String: AlertLocalOverrideState] {
        var migrated: [String: AlertLocalOverrideState] = [:]
        for (key, state) in overrides {
            let newKey = key.hasPrefix(systemPrefix) ? key : String(key.prefix { $0 != "|" })
            let other = migrated[newKey]
            migrated[newKey] = AlertLocalOverrideState(
                acknowledgedAt: [other?.acknowledgedAt, state.acknowledgedAt].compactMap { $0 }.max(),
                snoozedUntil: [other?.snoozedUntil, state.snoozedUntil].compactMap { $0 }.max())
        }
        return migrated
    }

    /// The overrides still in force after a successful check. An acknowledgement ends when its alert recovers, so
    /// the next failure is not shown as one already handled. A snooze runs to its end, as the user chose.
    /// An alert missing from the check has recovered; for a journal entry that needs a complete read of the journal.
    public static func afterCheck(
        _ overrides: [String: AlertLocalOverrideState],
        openKeys: Set<String>,
        resolvedKeys: Set<String>,
        sawWholeJournal: Bool,
        now: Date = .now
    ) -> [String: AlertLocalOverrideState] {
        var kept: [String: AlertLocalOverrideState] = [:]
        for (key, state) in overrides {
            var next = state
            if !isSnoozed(state, now: now) { next.snoozedUntil = nil }
            if let acknowledgedAt = state.acknowledgedAt {
                let isMissing = !openKeys.contains(key) && (sawWholeJournal || !key.hasPrefix(systemPrefix))
                let isOld = now.timeIntervalSince(acknowledgedAt) >= acknowledgementLifetime
                if resolvedKeys.contains(key) || isMissing || isOld { next.acknowledgedAt = nil }
            }
            if next != AlertLocalOverrideState() { kept[key] = next }
        }
        return kept
    }
}
