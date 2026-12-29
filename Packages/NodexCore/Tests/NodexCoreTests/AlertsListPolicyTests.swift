import Foundation
import Testing

@testable import NodexCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)

struct AlertsEmptyStateTests {
    private let current = AlertsCheckStatus(lastSuccess: now, windowMinutes: 60)

    private func state(
        _ filter: AlertsFilter = .all, _ check: AlertsCheckStatus, active: Int = 0, snoozed: Int = 0
    ) -> AlertsEmptyState {
        AlertsEmptyState(filter: filter, check: check, active: active, snoozed: snoozed)
    }

    @Test func aCompleteCheckWithNothingOpenIsTheOnlyAllClear() {
        #expect(state(.all, current).isAllClear)
        #expect(state(.all, current).title == "No Active Alerts")
        #expect(state(.critical, current).isAllClear)
        #expect(!state(.resolved, current).isAllClear)
    }

    /// A retry reads as a running check, not as the failure before it, and never as clear.
    @Test func anUncheckedOrFailedListIsNotClear() {
        let failed = AlertsCheckStatus(lastSuccess: now, windowMinutes: 60, failure: "Timed out")
        var retry = failed
        retry.isChecking = true
        let cases: [(AlertsCheckStatus, String)] = [
            (AlertsCheckStatus(), "Not Checked"), (AlertsCheckStatus(isChecking: true), "Checking…"),
            (failed, "Not Checked"), (retry, "Checking…"),
        ]
        for (check, title) in cases {
            #expect(state(.all, check).title == title)
            #expect(!state(.all, check).isAllClear)
        }
    }

    @Test func aFilterWithoutAMatchDoesNotDenyTheOtherAlerts() {
        #expect(state(.critical, current, active: 2).title == "No Critical Alerts")
        #expect(state(.critical, current, active: 2).subtitle == "2 other alerts are active.")
        #expect(state(.warning, current, active: 1).title == "No Warnings")
        #expect(!state(.critical, current, active: 2).isAllClear)
    }

    @Test func snoozedAlertsAndGapsAreNotClear() {
        #expect(!state(.all, current, snoozed: 1).isAllClear)
        #expect(state(.all, current, snoozed: 1).subtitle == "1 alert is snoozed.")
        let gaps = [
            AlertsCheckGaps(readBackTo: now), AlertsCheckGaps(hiddenFromAccount: true),
            AlertsCheckGaps(unreadableEntries: 3),
        ]
        for gap in gaps {
            let check = AlertsCheckStatus(lastSuccess: now, windowMinutes: 60, gaps: gap)
            #expect(!state(.all, check).isAllClear)
            #expect(gap.notes.count == 1)
        }
        #expect(AlertsCheckGaps().notes.isEmpty)
    }

    @Test func criticalAndWarningLeaveOutResolvedAlerts() {
        #expect(AlertsFilter.critical.includes(isCritical: true, isWarning: false, isResolved: false))
        #expect(!AlertsFilter.critical.includes(isCritical: true, isWarning: false, isResolved: true))
        #expect(!AlertsFilter.warning.includes(isCritical: false, isWarning: true, isResolved: true))
        #expect(AlertsFilter.resolved.includes(isCritical: true, isWarning: false, isResolved: true))
    }
}

struct AlertsCheckDueTests {
    @Test func aRecentReadStandsUntilItIsOldOrFailed() {
        var check = AlertsCheckStatus()
        #expect(check.isDue(after: 60, now: now))
        check.lastSuccess = now
        #expect(!check.isDue(after: 60, now: now.addingTimeInterval(59)))
        #expect(check.isDue(after: 60, now: now.addingTimeInterval(60)))
        #expect(check.isDue(after: 60, now: now.addingTimeInterval(-5)), "the clock was set back")
        check.failure = "Timed out"
        #expect(check.isDue(after: 60, now: now.addingTimeInterval(1)))
    }

    @Test func aRetryDoesNotMakeAnOldReadingCurrent() {
        let check = AlertsCheckStatus(lastSuccess: now, windowMinutes: 60, failure: "Offline", isChecking: true)
        #expect(check.summary(active: 0, resolved: 0) == .failed(message: "Offline", lastChecked: now))
    }
}

struct AlertOverrideKeyTests {
    private let service = AlertLocalOverridePolicy.key(service: "web.service", category: "service", message: "Web server")
    private let kernel = AlertLocalOverridePolicy.key(service: nil, category: "disk", message: "I/O error")

    /// The text of a failed service's alert can change; the snooze belongs to the service.
    @Test func aSnoozeSurvivesAChangedMessage() {
        let changed = AlertLocalOverridePolicy.key(service: "web.service", category: "service", message: "Service failed")
        #expect(changed == service)
        #expect(kernel != AlertLocalOverridePolicy.key(service: nil, category: "disk", message: "Out of memory"))
    }

    @Test func overridesOfEarlierVersionsMoveToTheService() {
        let migrated = AlertLocalOverridePolicy.migratingKeys([
            "web.service|service|Web server": .init(snoozedUntil: now),
            "web.service|system|failed | again": .init(acknowledgedAt: now, snoozedUntil: now.addingTimeInterval(60)),
            kernel: .init(acknowledgedAt: now),
        ])
        let expected: [String: AlertLocalOverrideState] = [
            service: AlertLocalOverrideState(acknowledgedAt: now, snoozedUntil: now.addingTimeInterval(60)),
            kernel: AlertLocalOverrideState(acknowledgedAt: now),
        ]
        #expect(migrated == expected)
        #expect(AlertLocalOverridePolicy.migratingKeys(migrated) == migrated)
    }

    private func settle(
        _ overrides: [String: AlertLocalOverrideState], open: Set<String> = [], resolved: Set<String> = [],
        whole: Bool = true, after: TimeInterval = 60
    ) -> [String: AlertLocalOverrideState] {
        AlertLocalOverridePolicy.afterCheck(
            overrides, openKeys: open, resolvedKeys: resolved, sawWholeJournal: whole, now: now.addingTimeInterval(after))
    }

    /// Fail, acknowledge, recover, fail: the second failure is not already acknowledged.
    @Test func anAcknowledgementEndsWhenTheAlertRecovers() {
        let acked = [service: AlertLocalOverridePolicy.acknowledge(current: nil, now: now)]
        #expect(settle(acked, open: [service]) == acked)
        #expect(settle(acked, resolved: [service]).isEmpty)
        #expect(settle(acked).isEmpty, "the first check after a restart no longer finds it")
        #expect(settle(acked, open: [service], after: AlertLocalOverridePolicy.acknowledgementLifetime).isEmpty)
    }

    /// A journal entry that an incomplete read did not find may still be there.
    @Test func anIncompleteReadProvesNoRecoveryOfAJournalEntry() {
        let acked = [kernel: AlertLocalOverridePolicy.acknowledge(current: nil, now: now)]
        #expect(settle(acked, whole: false) == acked)
        #expect(settle(acked, resolved: [kernel], whole: false).isEmpty)
        #expect(settle(acked).isEmpty)
    }

    @Test func aSnoozeRunsToItsEndAndNoLonger() {
        let snoozed = [service: AlertLocalOverridePolicy.snooze(current: nil, duration: 3600, now: now)]
        #expect(settle(snoozed, resolved: [service]) == snoozed)
        #expect(settle(snoozed, open: [service], after: 3601).isEmpty)
    }
}

struct AlertsJournalCommandTests {
    @Test func theLimitIsSpentOnErrorsAndFailedUnits() throws {
        let command = try HardenedCommandBuilder.recentJournalWindow(
            minutesBack: 60, lines: 400, useRoot: false, windowEnd: nil,
            failedUnits: ["web.service", "bad name; reboot.service", "db.service"])
        #expect(command.hasSuffix(
            "--lines=400 PRIORITY=0 PRIORITY=1 PRIORITY=2 PRIORITY=3 + '_SYSTEMD_UNIT=web.service' + '_SYSTEMD_UNIT=db.service'"))
        #expect(!command.contains("reboot"))
    }
}

struct ServiceJournalPageTests {
    private func raw(_ seconds: [Int]) -> String {
        seconds.map { "2026-05-31T12:00:\(String(format: "%02d", $0))+0000 host web[1]: line" }.joined(separator: "\n")
    }
    private let noon = Date(timeIntervalSince1970: 1_780_228_800)  // 2026-05-31 12:00:00 UTC

    /// 'Older' after a full page goes on where the page began, so no entry of the window is skipped.
    @Test func olderContinuesFromTheOldestEntryOfAFullPage() {
        let page = ServiceJournalPage(raw: raw([10, 20, 30]), limit: 3)
        #expect(page.reachedLimit)
        #expect(page.oldest == noon.addingTimeInterval(10))
        #expect(page.olderWindowEnd(windowEnd: nil, readAt: noon.addingTimeInterval(60), windowMinutes: 120)
            == noon.addingTimeInterval(11))
    }

    @Test func olderMovesByTheWindowWhenEverythingWasShown() {
        let page = ServiceJournalPage(raw: raw([10, 20]), limit: 3)
        #expect(!page.reachedLimit)
        #expect(page.olderWindowEnd(windowEnd: noon, readAt: .distantFuture, windowMinutes: 120)
            == noon.addingTimeInterval(-7200))
    }

    @Test func aPageWithinOneSecondStillMovesOn() {
        let page = ServiceJournalPage(raw: raw([10, 10, 10]), limit: 3)
        let end = noon.addingTimeInterval(11)
        #expect(page.olderWindowEnd(windowEnd: end, readAt: end, windowMinutes: 120) == noon.addingTimeInterval(10))
    }

    @Test func continuationLinesAndNoticesAreNoEntries() {
        let page = ServiceJournalPage(
            raw: "2026-05-31T12:00:10+00:00 host web[1]: first\r\n    2026-05-31T11:00:00+0000 quoted\r\n", limit: 2)
        #expect(page.lines.count == 2)
        #expect(!page.reachedLimit)
        #expect(page.oldest == noon.addingTimeInterval(10))
        #expect(ServiceJournalPage(raw: "-- No entries --\n", limit: 2).lines.isEmpty)
    }
}

/// Overlapping reads of the journal sheet: the first load, a pull to refresh and the paging buttons.
struct ServiceJournalPagerTests {
    private struct Failure: LocalizedError { var errorDescription: String? }
    private let noon = Date(timeIntervalSince1970: 1_780_228_800)  // 2026-05-31 12:00:00 UTC

    private func page(_ seconds: Int, limit: Int = 200) -> ServiceJournalPage {
        ServiceJournalPage(raw: "2026-05-31T12:00:\(String(format: "%02d", seconds))+0000 host web[1]: line", limit: limit)
    }

    /// `#expect` cannot call a mutating member itself.
    private func finish(
        _ pager: inout ServiceJournalPager, _ read: ServiceJournalPager.Read, _ result: Result<ServiceJournalPage, any Error>
    ) -> Bool { pager.finish(read, with: result) }

    private func older(_ pager: inout ServiceJournalPager) -> Bool { pager.showOlder() }

    @Test func onlyTheNewestReadChangesTheScreenInEitherOrder() {
        for olderFirst in [true, false] {
            for older: Result<ServiceJournalPage, any Error> in [.success(page(1)), .failure(Failure(errorDescription: "old"))] {
                var pager = ServiceJournalPager()
                let first = pager.begin(minutes: 120, at: noon)
                let second = pager.begin(minutes: 120, at: noon.addingTimeInterval(5))
                if olderFirst {
                    #expect(!finish(&pager, first, older))
                    #expect(pager.isLoading && pager.page == nil && pager.errorMessage == nil, "the newest is still on its way")
                }
                #expect(finish(&pager, second, .success(page(2))))
                if !olderFirst { #expect(!finish(&pager, first, older)) }
                #expect(!pager.isLoading && pager.page == page(2) && pager.errorMessage == nil)
                #expect(pager.period?.end == noon.addingTimeInterval(5))
            }
        }
    }

    @Test func anOldSuccessDoesNotHideANewError() {
        var pager = ServiceJournalPager()
        let first = pager.begin(minutes: 120, at: noon)
        let second = pager.begin(minutes: 120, at: noon)
        #expect(finish(&pager, second, .failure(Failure(errorDescription: "new"))))
        #expect(!finish(&pager, first, .success(page(1))))
        #expect(pager.errorMessage == "new" && pager.page == nil && !pager.isLoading)
        _ = pager.begin(minutes: 120, at: noon)
        #expect(pager.errorMessage == nil && pager.isLoading)
    }

    /// A read keeps the interval it began with, and paging starts at the page on screen.
    @Test func pagingGoesBackOverTheSamePages() {
        var pager = ServiceJournalPager()
        #expect(!older(&pager) && pager.isLatest, "nothing is on screen yet")
        let latest = pager.begin(minutes: 120, at: noon.addingTimeInterval(60))
        #expect(!older(&pager), "the page is still on its way")
        #expect(finish(&pager, latest, .success(page(10, limit: 1))))
        #expect(pager.period?.start == noon.addingTimeInterval(10), "a full page begins at its oldest entry")

        #expect(older(&pager))
        #expect(latest.windowEnd == nil)
        let second = pager.begin(minutes: 120, at: noon.addingTimeInterval(300))
        #expect(second.windowEnd == noon.addingTimeInterval(11))
        #expect(finish(&pager, second, .success(page(5))))
        #expect(older(&pager))
        let oldest = pager.begin(minutes: 120, at: noon.addingTimeInterval(400))
        #expect(oldest.windowEnd == noon.addingTimeInterval(11 - 7_200))
        #expect(finish(&pager, oldest, .success(page(1))))

        pager.showNewer()
        #expect(pager.begin(minutes: 120, at: noon).windowEnd == second.windowEnd)
        pager.showNewer()
        #expect(pager.isLatest)
        pager.showLatest()
        #expect(pager.begin(minutes: 120, at: noon).windowEnd == nil)
    }
}
