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
        snoozed: Bool = false
    ) -> BackgroundCheckReport {
        var state = BackgroundAlertState()
        state.lastCheckedAt[server] = checkedAgo.map { now.addingTimeInterval(-$0) }
        for severity in firing {
            state.firing[server, default: [:]][severity.rawValue] = FiringAlert(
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
