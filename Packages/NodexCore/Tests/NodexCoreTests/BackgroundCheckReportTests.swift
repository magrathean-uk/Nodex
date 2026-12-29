import Foundation
import Testing

@testable import NodexCore

/// The list behind the widget: a server is only "all clear" when a fresh, complete check says so.
struct BackgroundCheckReportTests {
    private let server = UUID()
    private let now = Date(timeIntervalSince1970: 1_750_000_000)

    private func report(
        enabled: Bool = true, checkedAgo: TimeInterval? = 60, rowAgo: TimeInterval = 65,
        rowStatus: HealthWidgetStatus? = .clear, partial: Bool = false, firing: [HealthRuleSeverity] = [],
        unannounced: [HealthRuleSeverity] = [], snoozed: Bool = false, allRulesChecked: Bool = true
    ) -> BackgroundCheckReport {
        var state = BackgroundAlertState()
        state.lastCheckedAt[server] = checkedAgo.map { now.addingTimeInterval(-$0) }
        state.rulesCheckedAt[server] = allRulesChecked ? state.lastCheckedAt[server] : nil
        for severity in firing {
            state.firing[server, default: [:]][severity.rawValue] = FiringAlert(
                ruleID: UUID(), title: severity.rawValue, severity: severity)
        }
        for severity in unannounced {
            state.unannounced[server, default: [:]][severity.rawValue] = FiringAlert(
                ruleID: UUID(), title: severity.rawValue, severity: severity)
        }
        if snoozed {
            state.overrides[server] = [UUID(): AlertLocalOverridePolicy.snooze(current: nil, duration: 3600, now: now)]
        }
        let row = rowStatus.map {
            HealthWidgetRow(serverID: server, checkedAt: now.addingTimeInterval(-rowAgo), status: $0, partial: partial)
        }
        return .make(
            serverID: server, serverName: "web-a", isEnabled: enabled, state: state, row: row, now: now)
    }

    @Test func onlyAFreshCompleteCheckIsClear() {
        #expect(report().status == .clear)
        #expect(report(partial: true).status == .incomplete)
        #expect(report(rowStatus: nil).status == .incomplete)
        #expect(report(rowAgo: 1800).status == .incomplete)
        #expect(report(checkedAgo: 3600).status == .outOfDate)
        #expect(report(checkedAgo: nil).status == .waiting)
        #expect(report(snoozed: true).status == .snoozed)
        #expect(report(rowStatus: .critical).status == .changedSince)
        #expect(report(enabled: false).status == .off)
    }

    /// Notifications are off, so the outage of the last check was not announced. It has not recovered either.
    @Test func aFaultThatWasNotAnnouncedIsListed() {
        let down = report(rowStatus: .unreachable, unannounced: [.critical])
        #expect(down.status == .findings(.critical))
        #expect(down.findings.count == 1)
    }

    /// A fault keeps its finding ID when it gets worse, so the later severity takes the place of the announced one.
    @Test func anAnnouncedWarningThatBecameCriticalIsOneCriticalFinding() {
        let ruleID = UUID()
        func report(unannouncedID: String) -> BackgroundCheckReport {
            var state = BackgroundAlertState()
            state.lastCheckedAt[server] = now
            state.firing[server] = ["disk:/": FiringAlert(ruleID: ruleID, title: "Disk", severity: .warning)]
            state.unannounced[server] = [
                unannouncedID: FiringAlert(ruleID: ruleID, title: "Disk", severity: .critical)
            ]
            return .make(serverID: server, serverName: "web-a", isEnabled: true, state: state, row: nil, now: now)
        }
        let escalated = report(unannouncedID: "disk:/")
        #expect(escalated.status == .findings(.critical))
        #expect(escalated.findings.map(\.severity) == [.critical])
        // The same rule can find a second fault, which is a finding of its own.
        #expect(report(unannouncedID: "disk:/srv").findings.map(\.severity) == [.critical, .warning])
    }

    /// A rule that was added since, or that came with an app update, was in no check yet.
    @Test func aRuleThatNoCheckHasReadIsNotClear() {
        #expect(report(allRulesChecked: false).status == .incomplete)
    }

    /// The clock was two days ahead during the check and has been corrected since.
    @Test func aCheckFromTheFutureIsOutOfDateWithoutAnAge() {
        let ahead: TimeInterval = -2 * 86_400
        let future = report(checkedAgo: ahead, rowAgo: ahead)
        #expect(future.status == .outOfDate)
        #expect(future.lastChecked == nil)
        #expect(report(checkedAgo: -30, rowAgo: -30).status == .clear)
        #expect(report(checkedAgo: ahead, rowAgo: ahead, firing: [.warning]).status == .findings(.warning))
    }

    @Test func aKnownFindingIsNamedHoweverOldTheCheckIs() {
        let old = report(checkedAgo: 86_400, firing: [.warning, .critical])
        #expect(old.status == .findings(.critical))
        #expect(old.findings.map(\.severity) == [.critical, .warning])
    }

    @Test func serversWithFindingsComeFirst() {
        let ordered = BackgroundCheckReport.ordered([
            report(enabled: false), report(), report(checkedAgo: nil), report(firing: [.warning]),
            report(firing: [.critical]),
        ])
        #expect(ordered.map(\.status) == [.findings(.critical), .findings(.warning), .waiting, .clear, .off])
    }

    @Test func onlyTheWidgetLinkOpensTheList() throws {
        #expect(HealthWidgetLink.opensBackgroundChecks(try #require(HealthWidgetLink.backgroundChecks)))
        #expect(!HealthWidgetLink.opensBackgroundChecks(try #require(URL(string: "nodex://restart"))))
        #expect(!HealthWidgetLink.opensBackgroundChecks(try #require(URL(string: "https://background-checks"))))
    }
}
