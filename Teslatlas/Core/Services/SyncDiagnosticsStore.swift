import Foundation

struct SyncDiagnosticsSnapshot: Equatable {
    let recentSyncDate: Date?
    let recentSyncDuration: TimeInterval?
    let recentDriveCount: Int?
    let recentChargeCount: Int?
    let traceFetchDate: Date?
    let traceFetchDuration: TimeInterval?
    let traceFetchPointCount: Int?
    let traceFetchSpanDays: Int?
    let routePrefetchDate: Date?
    let routePrefetchDuration: TimeInterval?
    let routePrefetchDriveCount: Int?
}

enum SyncDiagnosticsStore {
    nonisolated private static let recentSyncDateKey = "syncDiagnostics.recent.date"
    nonisolated private static let recentSyncDurationKey = "syncDiagnostics.recent.duration"
    nonisolated private static let recentSyncDriveCountKey = "syncDiagnostics.recent.driveCount"
    nonisolated private static let recentSyncChargeCountKey = "syncDiagnostics.recent.chargeCount"

    nonisolated private static let traceFetchDateKey = "syncDiagnostics.trace.date"
    nonisolated private static let traceFetchDurationKey = "syncDiagnostics.trace.duration"
    nonisolated private static let traceFetchPointCountKey = "syncDiagnostics.trace.pointCount"
    nonisolated private static let traceFetchSpanDaysKey = "syncDiagnostics.trace.spanDays"

    nonisolated private static let routePrefetchDateKey = "syncDiagnostics.prefetch.date"
    nonisolated private static let routePrefetchDurationKey = "syncDiagnostics.prefetch.duration"
    nonisolated private static let routePrefetchDriveCountKey = "syncDiagnostics.prefetch.driveCount"

    nonisolated static func recordRecentSync(date: Date, duration: TimeInterval, driveCount: Int, chargeCount: Int) {
        let defaults = UserDefaults.standard
        defaults.set(date, forKey: recentSyncDateKey)
        defaults.set(duration, forKey: recentSyncDurationKey)
        defaults.set(driveCount, forKey: recentSyncDriveCountKey)
        defaults.set(chargeCount, forKey: recentSyncChargeCountKey)
    }

    nonisolated static func recordTraceFetch(date: Date, duration: TimeInterval, pointCount: Int, spanDays: Int) {
        let defaults = UserDefaults.standard
        defaults.set(date, forKey: traceFetchDateKey)
        defaults.set(duration, forKey: traceFetchDurationKey)
        defaults.set(pointCount, forKey: traceFetchPointCountKey)
        defaults.set(spanDays, forKey: traceFetchSpanDaysKey)
    }

    nonisolated static func recordRoutePrefetch(date: Date, duration: TimeInterval, driveCount: Int) {
        let defaults = UserDefaults.standard
        defaults.set(date, forKey: routePrefetchDateKey)
        defaults.set(duration, forKey: routePrefetchDurationKey)
        defaults.set(driveCount, forKey: routePrefetchDriveCountKey)
    }

    nonisolated static func lastRoutePrefetchDate() -> Date? {
        UserDefaults.standard.object(forKey: routePrefetchDateKey) as? Date
    }

    nonisolated static func load() -> SyncDiagnosticsSnapshot {
        let defaults = UserDefaults.standard

        let recentDate = defaults.object(forKey: recentSyncDateKey) as? Date
        let traceDate = defaults.object(forKey: traceFetchDateKey) as? Date
        let prefetchDate = defaults.object(forKey: routePrefetchDateKey) as? Date

        return SyncDiagnosticsSnapshot(
            recentSyncDate: recentDate,
            recentSyncDuration: recentDate == nil ? nil : defaults.double(forKey: recentSyncDurationKey),
            recentDriveCount: recentDate == nil ? nil : defaults.integer(forKey: recentSyncDriveCountKey),
            recentChargeCount: recentDate == nil ? nil : defaults.integer(forKey: recentSyncChargeCountKey),
            traceFetchDate: traceDate,
            traceFetchDuration: traceDate == nil ? nil : defaults.double(forKey: traceFetchDurationKey),
            traceFetchPointCount: traceDate == nil ? nil : defaults.integer(forKey: traceFetchPointCountKey),
            traceFetchSpanDays: traceDate == nil ? nil : defaults.integer(forKey: traceFetchSpanDaysKey),
            routePrefetchDate: prefetchDate,
            routePrefetchDuration: prefetchDate == nil ? nil : defaults.double(forKey: routePrefetchDurationKey),
            routePrefetchDriveCount: prefetchDate == nil ? nil : defaults.integer(forKey: routePrefetchDriveCountKey)
        )
    }
}
