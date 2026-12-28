import Foundation
import Testing

@testable import NodexCore

/// The Background Checks list while it stays open: no new check arrives and only the clock moves.
@MainActor
struct BackgroundCheckRefreshTests {
    private static let opened = Date(timeIntervalSince1970: 1_750_000_000)

    /// The list as the screen builds it, on a clock that only a sleep moves.
    @MainActor
    private final class OpenList {
        var now = BackgroundCheckRefreshTests.opened
        var state = BackgroundAlertState()
        var servers: [(id: UUID, name: String)] = []
        var enabled: Set<UUID> = []
        var rows: [UUID: HealthWidgetRow] = [:]
        private(set) var waits: [TimeInterval] = []
        private(set) var shown: [(date: Date, reports: [BackgroundCheckReport])] = []

        @discardableResult
        func add(
            _ name: String, enabled isEnabled: Bool = true, checkedAgo: TimeInterval? = nil, partial: Bool = false,
            snoozedFor: TimeInterval? = nil, firing: HealthRuleSeverity? = nil
        ) -> UUID {
            let id = UUID()
            servers.append((id, name))
            if isEnabled { enabled.insert(id) }
            if let checkedAgo {
                let checked = now.addingTimeInterval(-checkedAgo)
                state.lastCheckedAt[id] = checked
                state.rulesCheckedAt[id] = checked
                rows[id] = HealthWidgetRow(serverID: id, checkedAt: checked, status: .clear, partial: partial)
            }
            if let snoozedFor {
                state.overrides[id] = [
                    UUID(): AlertLocalOverridePolicy.snooze(current: nil, duration: snoozedFor, now: now)
                ]
            }
            if let firing {
                state.firing[id] = ["rule": FiringAlert(ruleID: UUID(), title: "Disk", severity: firing)]
            }
            return id
        }

        /// Keeps the list open for `duration`, then cancels it as hiding the screen does.
        func stayOpen(for duration: TimeInterval) async {
            let end = now.addingTimeInterval(duration)
            await BackgroundCheckRefresh.run(
                now: { self.now },
                sleep: { wait in
                    self.waits.append(wait)
                    self.now += wait
                    if self.now > end { throw CancellationError() }
                },
                evaluate: { self.evaluate(at: $0) })
        }

        private func evaluate(at date: Date) -> Date? {
            shown.append(
                (
                    date,
                    BackgroundCheckReport.ordered(
                        servers.map {
                            .make(
                                serverID: $0.id, serverName: $0.name, isEnabled: enabled.contains($0.id), state: state,
                                row: rows[$0.id], now: date)
                        })
                ))
            return servers.compactMap {
                BackgroundCheckReport.nextChange(
                    serverID: $0.id, isEnabled: enabled.contains($0.id), state: state, now: date)
            }.min()
        }

        func lines(after seconds: TimeInterval) -> [String]? {
            shown.last { $0.date <= BackgroundCheckRefreshTests.opened.addingTimeInterval(seconds) }?.reports
                .map { "\($0.serverName): \($0.title)" }
        }
    }

    @Test func aClearServerIsOutOfDateAtTheThresholdAndNotBefore() async {
        let list = OpenList()
        list.add("web", checkedAgo: 3_510)
        await list.stayOpen(for: 90)
        #expect(list.shown.map { $0.date.timeIntervalSince(Self.opened) } == [0, 60, 90])
        #expect(list.shown.map { $0.reports[0].status } == [.clear, .clear, .outOfDate])
    }

    @Test func everyKindOfReportKeepsItsPlaceAndWords() async {
        let list = OpenList()
        list.add("off", enabled: false, checkedAgo: 3_590)
        list.add("clear", checkedAgo: 3_590)
        list.add("fresh", checkedAgo: 60)
        list.add("partial", checkedAgo: 3_590, partial: true)
        list.add("snoozed", checkedAgo: 60, snoozedFor: 65)
        list.add("waiting")
        list.add("warning", checkedAgo: 3_590, firing: .warning)
        list.add("critical", checkedAgo: 3_590, firing: .critical)
        await list.stayOpen(for: 70)
        #expect(
            list.lines(after: 9) == [
                "critical: 1 active finding", "warning: 1 active finding",
                "partial: No findings among the checks that ran", "snoozed: Snoozed", "waiting: Not checked yet",
                "clear: All clear", "fresh: All clear", "off: Alerts are off",
            ])
        #expect(
            list.lines(after: 10) == [
                "critical: 1 active finding", "warning: 1 active finding", "clear: Out of date",
                "partial: Out of date", "snoozed: Snoozed", "waiting: Not checked yet", "fresh: All clear",
                "off: Alerts are off",
            ])
        #expect(list.lines(after: 64)?.contains("snoozed: Snoozed") == true)
        // The snooze has ended, and its last check is still fresh.
        #expect(list.lines(after: 65)?.suffix(3) == ["fresh: All clear", "snoozed: All clear", "off: Alerts are off"])
        let old = list.shown.last?.reports.first { $0.serverName == "clear" }
        #expect(old?.detail?.contains("over an hour old") == true)
    }

    /// The screen starts the refresh again when the clock is changed; from there on the new time counts.
    @Test func aChangedClockIsFollowedInBothDirections() async throws {
        let list = OpenList()
        let id = list.add("web", checkedAgo: 60)
        await list.stayOpen(for: 0)
        list.now = Self.opened.addingTimeInterval(7_200)
        await list.stayOpen(for: 0)
        // Now 90 seconds before the check, which is therefore ahead of the clock for another 30.
        list.now = Self.opened.addingTimeInterval(-150)
        let wrong = list.now
        await list.stayOpen(for: 30)
        let reports = try list.shown.map { try #require($0.reports.first) }
        #expect(reports.map(\.status) == [.clear, .outOfDate, .outOfDate, .clear])
        #expect(reports[1].lastChecked == list.state.lastCheckedAt[id])
        #expect(reports[2].lastChecked == nil)
        #expect(reports[2].detail?.contains("clock of this device was wrong") == true)
        #expect(list.shown.last?.date == wrong.addingTimeInterval(30))
    }

    @Test func aRenamedServerAndANewResultAppearWithinAMinute() async {
        let list = OpenList()
        let id = list.add("alpha", checkedAgo: 60)
        list.add("beta", checkedAgo: 60)
        await list.stayOpen(for: 0)
        #expect(list.lines(after: 0) == ["alpha: All clear", "beta: All clear"])
        list.servers[0].name = "gamma"
        await list.stayOpen(for: 0)
        #expect(list.shown.last?.reports.map(\.serverName) == ["beta", "gamma"])
        list.state.firing[id] = ["rule": FiringAlert(ruleID: UUID(), title: "Disk", severity: .warning)]
        await list.stayOpen(for: 60)
        #expect(list.shown.last?.reports.map(\.title) == ["1 active finding", "All clear"])
    }

    @Test func theWaitIsNeverABusyLoopAndNeverOverAMinute() async {
        let list = OpenList()
        list.add("web", checkedAgo: 3_599.9)
        await list.stayOpen(for: 300)
        #expect(list.waits.first == 1)
        #expect(list.waits.dropFirst().allSatisfy { $0 == BackgroundCheckRefresh.longestWait })
    }

    /// Hiding the list cancels its task.
    @Test func aHiddenListIsNotEvaluatedAgain() async {
        var evaluations = 0
        let task = Task { @MainActor in
            await BackgroundCheckRefresh.run { _ in
                evaluations += 1
                return nil
            }
        }
        while evaluations == 0 { await Task.yield() }
        task.cancel()
        await task.value
        #expect(evaluations == 1)
    }

    @Test func onlyAMomentStillToComeIsAChange() {
        let id = UUID()
        var state = BackgroundAlertState()
        func next(enabled: Bool = true) -> TimeInterval? {
            BackgroundCheckReport.nextChange(serverID: id, isEnabled: enabled, state: state, now: Self.opened)?
                .timeIntervalSince(Self.opened)
        }
        #expect(next() == nil)
        state.lastCheckedAt[id] = Self.opened.addingTimeInterval(-600)
        #expect(next() == 3_000)
        #expect(next(enabled: false) == nil)
        state.overrides[id] = [UUID(): AlertLocalOverridePolicy.snooze(current: nil, duration: 100, now: Self.opened)]
        #expect(next() == 100)
        state.overrides[id] = nil
        state.lastCheckedAt[id] = Self.opened.addingTimeInterval(-3_600)
        #expect(next() == nil)
        state.lastCheckedAt[id] = Self.opened.addingTimeInterval(500)
        #expect(next() == 440)
    }
}
