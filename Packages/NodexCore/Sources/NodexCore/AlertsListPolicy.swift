import Foundation

/// What a successful alerts check still could not see. Without it an empty list would read as the all-clear.
public struct AlertsCheckGaps: Equatable, Sendable {
    /// The line limit was reached: entries of the window before this moment were not read.
    public var readBackTo: Date?
    /// The account does not see the system's messages.
    public var hiddenFromAccount: Bool
    /// Entries that could not be decoded.
    public var unreadableEntries: Int

    public init(readBackTo: Date? = nil, hiddenFromAccount: Bool = false, unreadableEntries: Int = 0) {
        self.readBackTo = readBackTo
        self.hiddenFromAccount = hiddenFromAccount
        self.unreadableEntries = unreadableEntries
    }

    public var isEmpty: Bool { self == AlertsCheckGaps() }

    /// One sentence for each gap.
    public var notes: [String] {
        var notes: [String] = []
        if let readBackTo {
            let time = readBackTo.formatted(date: .abbreviated, time: .shortened)
            notes.append("The journal is busy. Only its newest entries were read, back to \(time).")
        }
        if hiddenFromAccount {
            notes.append(
                "This account cannot read the whole journal, so kernel and system errors may be missing. Journal Access in Alerts reads it with sudo."
            )
        }
        if unreadableEntries > 0 {
            notes.append(
                unreadableEntries == 1
                    ? "1 journal entry could not be read." : "\(unreadableEntries) journal entries could not be read.")
        }
        return notes
    }
}

public enum AlertsFilter: String, CaseIterable, Sendable {
    case all = "All"
    case critical = "Critical"
    case warning = "Warning"
    case resolved = "Resolved"

    /// Critical and Warning list what needs attention now; a recovered alert is under Resolved only.
    public func includes(isCritical: Bool, isWarning: Bool, isResolved: Bool) -> Bool {
        switch self {
        case .all: return true
        case .critical: return isCritical && !isResolved
        case .warning: return isWarning && !isResolved
        case .resolved: return isResolved
        }
    }
}

/// What the alerts list says when it has no row to show. Only a current and complete check without any open alert,
/// snoozed ones included, is an all-clear; an empty filter is not.
public struct AlertsEmptyState: Equatable, Sendable {
    public let title: String
    public let subtitle: String
    public let isAllClear: Bool

    private init(_ title: String, _ subtitle: String, isAllClear: Bool = false) {
        self.title = title
        self.subtitle = subtitle
        self.isAllClear = isAllClear
    }

    public init(filter: AlertsFilter, check: AlertsCheckStatus, active: Int, snoozed: Int) {
        // An earlier reading does not vouch for a check that has failed since.
        guard check.lastSuccess != nil, check.failure == nil else {
            // The last failure stays stored until a check succeeds, so a running check comes first.
            if check.isChecking {
                self.init("Checking…", "Checking the server journal…")
            } else if check.failure != nil {
                // The list shows the reason above this state.
                self.init("Not Checked", "The latest check failed.")
            } else {
                self.init("Not Checked", "Alerts have not been checked yet.")
            }
            return
        }
        if filter == .resolved {
            self.init("No Resolved Alerts", "Nothing has recovered recently.")
        } else if active > 0 {
            self.init(
                filter == .warning ? "No Warnings" : "No Critical Alerts",
                active == 1 ? "1 other alert is active." : "\(active) other alerts are active.")
        } else if snoozed > 0 {
            self.init(
                "No Other Active Alerts",
                snoozed == 1 ? "1 alert is snoozed." : "\(snoozed) alerts are snoozed.")
        } else if !check.gaps.isEmpty {
            self.init("No Alerts Found", "The check could not see everything.")
        } else {
            self.init("No Active Alerts", "Nothing found in the checked window.", isAllClear: true)
        }
    }
}
