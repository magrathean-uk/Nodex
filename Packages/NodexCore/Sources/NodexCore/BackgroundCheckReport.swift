import Foundation

/// The link a tap on the widget opens. It names no server, because the widget knows none.
public enum HealthWidgetLink {
    public static let backgroundChecks = URL(string: "nodex://background-checks")

    public static func opensBackgroundChecks(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "nodex" && url.host?.lowercased() == "background-checks"
    }
}

/// What the background checks last found on one server, for the list inside the app.
public struct BackgroundCheckReport: Equatable, Identifiable, Sendable {
    public enum Status: Equatable, Sendable {
        /// Background alerts are off for this server.
        case off
        /// Alerts are on and no check has finished yet.
        case waiting
        case findings(HealthRuleSeverity)
        /// Nothing is known to be wrong, but the last check is too old to say so.
        case outOfDate
        /// A snoozed rule keeps no findings, so its fault may still be there.
        case snoozed
        /// The check found something that is no longer kept as firing: seen recovered in the app, or its rule changed.
        case changedSince
        /// Some rules could not be read, or nothing says whether all were.
        case incomplete
        case clear
    }

    public var id: UUID
    public var serverName: String
    public var status: Status
    /// Worst first.
    public var findings: [FiringAlert]
    public var lastChecked: Date?

    public static func make(
        serverID: UUID, serverName: String, isEnabled: Bool, state: BackgroundAlertState, row: HealthWidgetRow?,
        now: Date, staleAfter: TimeInterval = HealthWidgetSummary.defaultStaleAfter
    ) -> BackgroundCheckReport {
        var report = BackgroundCheckReport(id: serverID, serverName: serverName, status: .off, findings: [])
        guard isEnabled else { return report }
        report.lastChecked = state.lastCheckedAt[serverID]
        report.findings = (state.firing[serverID] ?? [:]).values.sorted {
            let left = AlertDeliveryPolicy.severityRank($0.severity)
            let right = AlertDeliveryPolicy.severityRank($1.severity)
            return left != right ? left > right : $0.title < $1.title
        }
        let isSnoozed = (state.overrides[serverID] ?? [:]).values.contains {
            AlertLocalOverridePolicy.isSnoozed($0, now: now)
        }
        report.status = status(
            worst: report.findings.first?.severity, lastChecked: report.lastChecked, isSnoozed: isSnoozed, row: row,
            now: now, staleAfter: staleAfter)
        return report
    }

    private static func status(
        worst: HealthRuleSeverity?, lastChecked: Date?, isSnoozed: Bool, row: HealthWidgetRow?, now: Date,
        staleAfter: TimeInterval
    ) -> Status {
        if let worst { return .findings(worst) }
        guard let lastChecked else { return .waiting }
        if now.timeIntervalSince(lastChecked) >= staleAfter { return .outOfDate }
        if isSnoozed { return .snoozed }
        // The row is written just before the check time. A much older one belongs to an earlier check.
        guard let row, lastChecked.timeIntervalSince(row.checkedAt) < 120 else { return .incomplete }
        if row.status != .clear { return .changedSince }
        return row.partial || row.notRechecked != nil ? .incomplete : .clear
    }

    /// Servers with findings first, the worst on top; then the other checked ones; servers without alerts last.
    public static func ordered(_ reports: [BackgroundCheckReport]) -> [BackgroundCheckReport] {
        func rank(_ report: BackgroundCheckReport) -> Int {
            switch report.status {
            case .findings(let severity): return 2 - AlertDeliveryPolicy.severityRank(severity)
            case .clear: return 4
            case .off: return 5
            default: return 3
            }
        }
        return reports.sorted {
            rank($0) != rank($1)
                ? rank($0) < rank($1)
                : $0.serverName.localizedStandardCompare($1.serverName) == .orderedAscending
        }
    }
}
