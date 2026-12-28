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
        /// Nothing is known to be wrong, but the last check is too old to say so, or the clock was wrong then.
        case outOfDate
        /// A snoozed rule keeps no findings, so its fault may still be there.
        case snoozed
        /// The check found something that is no longer kept as firing: seen recovered in the app, or its rule changed.
        case changedSince
        /// Some rules could not be read, were added or changed since, or nothing says whether all were read.
        case incomplete
        case clear
    }

    public var id: UUID
    public var serverName: String
    public var status: Status
    /// Worst first, with those that iOS did not announce.
    public var findings: [FiringAlert]
    /// Nil also for a date ahead of the clock, which says nothing about the age of the check.
    public var lastChecked: Date?

    public static func make(
        serverID: UUID, serverName: String, isEnabled: Bool, state: BackgroundAlertState, row: HealthWidgetRow?,
        now: Date, staleAfter: TimeInterval = HealthWidgetSummary.defaultStaleAfter
    ) -> BackgroundCheckReport {
        var report = BackgroundCheckReport(id: serverID, serverName: serverName, status: .off, findings: [])
        guard isEnabled else { return report }
        let lastChecked = state.lastCheckedAt[serverID]
        let isAhead = lastChecked.map { ClockPolicy.isAhead($0, of: now) } ?? false
        report.lastChecked = isAhead ? nil : lastChecked
        report.findings = state.knownFaults(of: serverID).values.sorted {
            let left = AlertDeliveryPolicy.severityRank($0.severity)
            let right = AlertDeliveryPolicy.severityRank($1.severity)
            return left != right ? left > right : $0.title < $1.title
        }
        let isSnoozed = (state.overrides[serverID] ?? [:]).values.contains {
            AlertLocalOverridePolicy.isSnoozed($0, now: now)
        }
        report.status = status(
            worst: report.findings.first?.severity, lastChecked: lastChecked, isAhead: isAhead, isSnoozed: isSnoozed,
            allRulesChecked: state.rulesCheckedAt[serverID] == lastChecked, row: row, now: now, staleAfter: staleAfter)
        return report
    }

    private static func status(
        worst: HealthRuleSeverity?, lastChecked: Date?, isAhead: Bool, isSnoozed: Bool, allRulesChecked: Bool,
        row: HealthWidgetRow?, now: Date, staleAfter: TimeInterval
    ) -> Status {
        if let worst { return .findings(worst) }
        guard let lastChecked else { return .waiting }
        if isAhead || now.timeIntervalSince(lastChecked) >= staleAfter { return .outOfDate }
        if isSnoozed { return .snoozed }
        // The row is written just before the check time. A much older one belongs to an earlier check.
        guard let row, lastChecked.timeIntervalSince(row.checkedAt) < 120 else { return .incomplete }
        if row.status != .clear { return .changedSince }
        return !allRulesChecked || row.partial || row.notRechecked != nil ? .incomplete : .clear
    }

    /// When the report of this server next changes by time alone: its check becomes too old, a snooze ends, or a
    /// check dated ahead of the clock is no longer ahead. Nil when no such moment is left.
    public static func nextChange(
        serverID: UUID, isEnabled: Bool, state: BackgroundAlertState, now: Date,
        staleAfter: TimeInterval = HealthWidgetSummary.defaultStaleAfter
    ) -> Date? {
        guard isEnabled else { return nil }
        var moments = (state.overrides[serverID] ?? [:]).values.compactMap(\.snoozedUntil)
        if let lastChecked = state.lastCheckedAt[serverID] {
            moments.append(lastChecked.addingTimeInterval(staleAfter))
            moments.append(lastChecked.addingTimeInterval(-ClockPolicy.tolerance))
        }
        return moments.filter { $0 > now }.min()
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

extension BackgroundCheckReport {
    /// The status in words, for the row of the server.
    public var title: String {
        switch status {
        case .off: return "Alerts are off"
        case .waiting: return "Not checked yet"
        case .findings: return findings.count == 1 ? "1 active finding" : "\(findings.count) active findings"
        case .outOfDate: return "Out of date"
        case .snoozed: return "Snoozed"
        case .changedSince: return "Changed since the last check"
        case .incomplete: return "No findings among the checks that ran"
        case .clear: return "All clear"
        }
    }

    public var detail: String? {
        switch status {
        case .off, .findings, .clear: return nil
        case .waiting: return "iOS decides when checks run."
        case .outOfDate:
            return lastChecked == nil
                ? "No finding is stored, but the clock of this device was wrong during the last check."
                : "No finding is stored, but the last check is over an hour old."
        case .snoozed: return "Findings of a snoozed rule are not listed."
        case .changedSince: return "That check found a problem. It recovered since, or its rule was changed."
        case .incomplete:
            return "Some rules are not checked yet, for example because they are new or the device was locked."
        }
    }
}

/// Keeps an open list of reports true while time passes.
public enum BackgroundCheckRefresh {
    /// The list also shows how long ago each check was, in minutes.
    public static let longestWait: TimeInterval = 60

    /// Calls `evaluate` now, at the next change it returns, and at least every `longestWait`, until the task is
    /// cancelled. The caller cancels it when the list is hidden and starts it again when the clock is changed.
    @MainActor
    public static func run(
        now: @MainActor () -> Date = { Date() },
        sleep: @MainActor (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        evaluate: @MainActor (Date) -> Date?
    ) async {
        while !Task.isCancelled {
            let date = now()
            let wait = evaluate(date)?.timeIntervalSince(date) ?? longestWait
            // Never shorter than a second: a sleep that ends a moment early must not turn into a busy loop.
            do { try await sleep(min(max(wait, 1), longestWait)) } catch { return }
        }
    }
}
