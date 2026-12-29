import XCTest
@testable import NodexCore

final class FleetSummaryPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private let interval: TimeInterval = 10

    private func readings(age: TimeInterval, cpu: Double? = 10, memory: Double? = 20, disk: Double? = 30) -> FleetLatestReadings {
        var r = FleetLatestReadings()
        r.record(timestamp: now.addingTimeInterval(-age), cpu: cpu, memory: memory, disk: disk)
        return r
    }

    private func member(_ name: String, group: String? = nil, tags: [String] = [], favourite: Bool = false) -> FleetMember {
        FleetMember(id: UUID(), name: name, groupName: group, tags: tags, isFavorite: favourite)
    }

    func testOldAndNeverSeenServersCannotReportFullCoverage() {
        let a = member("alpha"), b = member("bravo"), c = member("charlie")
        let summary = FleetSummaryPolicy.summarise(
            [a, b, c], readings: [a.id: readings(age: 2), b.id: readings(age: 86_400)],
            now: now, pollInterval: interval)
        XCTAssertEqual(summary.coverage.fresh, 1)
        XCTAssertEqual(summary.coverage.stale, 1)
        XCTAssertEqual(summary.coverage.neverObserved, 1)
        XCTAssertFalse(summary.coverage.hasFullCurrentCoverage)
        XCTAssertEqual(summary.coverage.oldestSampleAt, now.addingTimeInterval(-86_400))
        // The day-old reading is not in the average; only the fresh server is, and the denominator says so.
        XCTAssertEqual(summary.cpu.contributing, 1)
        XCTAssertEqual(summary.serverCount, 3)
    }

    func testDelayedAndUnavailableAreSeparated() {
        let a = member("alpha"), b = member("bravo")
        let summary = FleetSummaryPolicy.summarise(
            [a, b],
            readings: [a.id: readings(age: 25), b.id: readings(age: 1, cpu: nil, memory: nil, disk: nil)],
            now: now, pollInterval: interval)
        XCTAssertEqual(summary.coverage.delayed, 1)
        XCTAssertEqual(summary.coverage.unavailable, 1)
    }

    func testCriticalDiskSurvivesOrdinaryAverages() {
        let a = member("alpha"), b = member("bravo"), c = member("charlie")
        let summary = FleetSummaryPolicy.summarise(
            [a, b, c],
            readings: [a.id: readings(age: 1, disk: 97), b.id: readings(age: 1, disk: 20), c.id: readings(age: 1, disk: 10)],
            now: now, pollInterval: interval)
        XCTAssertLessThan(summary.disk.value ?? 100, 50)
        XCTAssertEqual(summary.exceptions.first?.serverID, a.id)
        XCTAssertEqual(summary.exceptions.first?.kind, .disk)
        XCTAssertEqual(summary.exceptions.first?.severity, .critical)
    }

    func testRankingPutsCriticalBeforeWarningAndNotReportingAfterCritical() {
        let a = member("alpha"), b = member("bravo"), c = member("charlie")
        let summary = FleetSummaryPolicy.summarise(
            [a, b, c],
            readings: [a.id: readings(age: 1, cpu: 85), b.id: readings(age: 1, memory: 95), c.id: readings(age: 9_000)],
            now: now, pollInterval: interval)
        XCTAssertEqual(summary.exceptions.map(\.serverID), [b.id, a.id, c.id])
        XCTAssertEqual(summary.exceptions.last?.kind, .notReporting)
    }

    func testRealGroupCalledUngroupedIsNotTheMissingBucket() {
        let a = member("alpha", group: "Ungrouped"), b = member("bravo")
        let index = FleetSummaryIndex(members: [a, b])
        let board = index.board(filter: .all, now: now, pollInterval: interval)
        XCTAssertEqual(board.groups.map(\.id), [.named("Ungrouped"), .none])
        XCTAssertEqual(board.groups.map(\.title), ["Ungrouped", "No group"])
        XCTAssertEqual(index.board(filter: .noGroup, now: now, pollInterval: interval).total.serverCount, 1)
        XCTAssertEqual(index.board(filter: .group("Ungrouped"), now: now, pollInterval: interval).total.serverCount, 1)
    }

    func testEveryStoredGroupNameHasItsOwnIdentityAndHeading() {
        let stored: [String?] = [nil, "  \n", "", "Ungrouped", " No group ", "no group", "Web", "web", "Alpha"]
        let ids = Set(stored.map { FleetGroupID(groupName: ServerMetadataPolicy.normalizeGroup($0)) })
        // Only nil and the blank names share a bucket, and it comes last whatever the others are called.
        let ordered: [FleetGroupID] = [
            .named("Alpha"), .named("No group"), .named("no group"), .named("Ungrouped"), .named("Web"), .named("web"), .none,
        ]
        XCTAssertEqual(ids.sorted(by: FleetGroupID.precedes), ordered)
        XCTAssertEqual(ordered.map(\.title), [
            "Alpha", "Group “No group”", "Group “no group”", "Ungrouped", "Web", "web", "No group",
        ])
    }

    func testOneReadingChangeRecomputesOnlyItsGroupAndNeverRebuildsMembership() {
        let a = member("alpha", group: "Web"), b = member("bravo", group: "Db"), c = member("charlie", group: "Db")
        let index = FleetSummaryIndex(members: [a, b, c])
        _ = index.board(filter: .all, now: now, pollInterval: interval)
        XCTAssertEqual(index.groupComputeCount, 2)
        index.setReadings(readings(age: 1), for: b.id)
        let board = index.board(filter: .all, now: now, pollInterval: interval)
        XCTAssertEqual(index.groupComputeCount, 3)
        XCTAssertEqual(index.membershipBuildCount, 1)
        XCTAssertEqual(board.total.coverage.fresh, 1)
        // The same reading again changes nothing.
        index.setReadings(readings(age: 1), for: b.id)
        _ = index.board(filter: .all, now: now, pollInterval: interval)
        XCTAssertEqual(index.groupComputeCount, 3)
    }

    func testMetadataChangesInvalidateAndUnchangedMetadataDoesNot() {
        let a = member("alpha", group: "Web"), b = member("bravo", group: "Web")
        let index = FleetSummaryIndex(members: [a, b])
        index.updateMembers([a, b])
        XCTAssertEqual(index.membershipBuildCount, 1)
        var moved = b
        moved.groupName = "Db"
        index.updateMembers([a, moved])
        XCTAssertEqual(index.membershipBuildCount, 2)
        XCTAssertEqual(index.board(filter: .all, now: now, pollInterval: interval).groups.map(\.title), ["Db", "Web"])
        var starred = a
        starred.isFavorite = true
        index.updateMembers([starred, moved])
        XCTAssertEqual(index.board(filter: .favorites, now: now, pollInterval: interval).total.serverCount, 1)
    }

    /// Asks two indexes that were fed the same: one for the board, one for each group alone.
    private func assertGroupsMatchBoard(
        _ whole: FleetSummaryIndex, _ single: FleetSummaryIndex, filter: FleetFilter, at date: Date,
        polled: Set<UUID>? = nil, line: UInt = #line
    ) {
        let board = whole.board(filter: filter, now: date, pollInterval: interval, polledServerIDs: polled)
        let ids = single.groupIDs(filter: filter)
        XCTAssertEqual(ids, board.groups.map(\.id), line: line)
        let groups = ids.compactMap {
            single.group($0, filter: filter, now: date, pollInterval: interval, polledServerIDs: polled)
        }
        XCTAssertEqual(groups, board.groups, line: line)
    }

    func testOneGroupAloneEqualsTheSameGroupOnTheBoard() {
        let a = member("alpha", group: "Web", tags: ["eu"]), b = member("bravo", group: "Db", favourite: true)
        let c = member("charlie", group: "Db", tags: ["eu"]), d = member("delta")
        let whole = FleetSummaryIndex(members: [a, b, c, d]), single = FleetSummaryIndex(members: [a, b, c, d])
        func set(_ value: FleetLatestReadings?, for id: UUID) {
            whole.setReadings(value, for: id)
            single.setReadings(value, for: id)
        }
        set(readings(age: 1, cpu: 85, memory: 95), for: a.id)
        set(readings(age: 1, disk: 97), for: b.id)
        set(readings(age: 70, cpu: 91), for: c.id)
        let filters: [FleetFilter] = [.all, .favorites, .noGroup, .group("Db"), .group("Gone"), .tag("eu"), .tag("gone")]
        // Forward past the delayed, stale and confirmed limits, a day in the background, and a clock set back.
        for offset in [0, 14, 15, 30, 60, 120, 300, 86_400, 0] as [TimeInterval] {
            for filter in filters {
                for polled in [nil, [], [a.id], [c.id]] as [Set<UUID>?] {
                    assertGroupsMatchBoard(
                        whole, single, filter: filter, at: now.addingTimeInterval(offset), polled: polled)
                }
            }
        }
        // New and cleared readings within one cache period.
        set(readings(age: 0, cpu: 99), for: d.id)
        assertGroupsMatchBoard(whole, single, filter: .all, at: now)
        set(nil, for: a.id)
        assertGroupsMatchBoard(whole, single, filter: .all, at: now)
        // Moved, starred, and removed servers.
        var moved = b
        moved.groupName = "Web"
        moved.isFavorite = false
        for members in [[a, moved, c, d], [a, c], []] {
            whole.updateMembers(members)
            single.updateMembers(members)
            for filter in filters { assertGroupsMatchBoard(whole, single, filter: filter, at: now) }
        }
        XCTAssertEqual(single.boardBuildCount, 0)
    }

    func testAGroupAgesAndFollowsTheSelectionWithoutABoard() {
        let a = member("alpha", group: "Web"), b = member("bravo", group: "Db")
        let index = FleetSummaryIndex(members: [a, b])
        index.setReadings(readings(age: 0), for: a.id)
        func web(after offset: TimeInterval, polled: UUID) -> FleetCoverage? {
            index.group(
                .named("Web"), filter: .all, now: now.addingTimeInterval(offset), pollInterval: interval,
                polledServerIDs: [polled])?.summary.coverage
        }
        XCTAssertEqual(web(after: 0, polled: a.id)?.fresh, 1)
        // No poll succeeded since: the clock alone ages the reading.
        XCTAssertEqual(web(after: 25, polled: a.id)?.delayed, 1)
        XCTAssertEqual(web(after: 3_600, polled: a.id)?.stale, 1)
        XCTAssertEqual(web(after: 3_600, polled: b.id)?.notConnected, 1)
        XCTAssertEqual(web(after: 3_600, polled: b.id)?.stale, 0)
        XCTAssertNil(index.group(.named("Gone"), filter: .all, now: now, pollInterval: interval))
    }

    func testATickBuildsOneBoardForAnyNumberOfGroupCards() {
        let members = (0..<20).map { member("server \($0)", group: "Group \($0 / 2)") }
        let index = FleetSummaryIndex(members: members)
        let groupIDs = index.groupIDs(filter: .all)
        XCTAssertEqual(groupIDs.count, 10)
        for tick in 1...3 {
            let date = now.addingTimeInterval(Double(tick) * 15)
            _ = index.board(filter: .all, now: date, pollInterval: interval)
            for id in groupIDs {
                XCTAssertNotNil(index.group(id, filter: .all, now: date, pollInterval: interval))
            }
            XCTAssertEqual(index.boardBuildCount, tick)
            // No reading can pass a freshness limit, so the original summaries still hold at every tick.
            XCTAssertEqual(index.groupComputeCount, groupIDs.count)
        }
        // One new reading: only its group is summarised again, without building a board.
        index.setReadings(readings(age: 1), for: members[0].id)
        for id in groupIDs {
            _ = index.group(id, filter: .all, now: now.addingTimeInterval(45), pollInterval: interval)
        }
        XCTAssertEqual(index.groupComputeCount, groupIDs.count + 1)
        XCTAssertEqual(index.boardBuildCount, 3)
    }

    func testRemovedServerLosesItsReadings() {
        let a = member("alpha"), b = member("bravo")
        let index = FleetSummaryIndex(members: [a, b])
        index.setReadings(readings(age: 1), for: b.id)
        index.updateMembers([a])
        index.updateMembers([a, b])
        XCTAssertEqual(index.board(filter: .all, now: now, pollInterval: interval).total.coverage.neverObserved, 2)
    }

    func testOlderSampleNeverReplacesNewerReading() {
        var r = FleetLatestReadings()
        r.record(timestamp: now, cpu: 50, memory: nil, disk: nil)
        r.record(timestamp: now.addingTimeInterval(-60), cpu: 5, memory: 40, disk: nil)
        XCTAssertEqual(r.cpu?.value, 50)
        XCTAssertEqual(r.memory?.value, 40)
        XCTAssertEqual(r.lastSampleAt, now)
    }

    // MARK: Freshness limits of the cache (issue #276)

    /// A cached board must say what a new one says, on both sides of every limit, also when it was made long before.
    func testACachedBoardEndsAtEachFreshnessLimit() {
        let web = member("alpha", group: "Web"), db = member("bravo", group: "Db"), ahead = member("charlie", group: "Lab")
        let members = [web, db, ahead]
        for pollInterval in [2.0, 10, 60, 120] {
            let limits = PollingLifecyclePolicy.freshnessLimits(expectedInterval: pollInterval)
            let window = FleetSummaryPolicy.confirmedWindow(pollInterval: pollInterval)
            var stored = [web.id: readings(age: 0, cpu: 97), db.id: readings(age: 7, disk: 85)]
            // The slow reading of `web` is older than its sample, and `charlie` was read under a wrong clock.
            stored[web.id]?.disk = FleetTimedValue(value: 95, observedAt: now.addingTimeInterval(-100))
            stored[ahead.id] = readings(age: -500)
            let warm = FleetSummaryIndex(members: members)
            for (id, value) in stored { warm.setReadings(value, for: id) }
            _ = warm.board(filter: .all, now: now, pollInterval: pollInterval)

            let ages = [limits.live, limits.delayed, window]
            var checks: [TimeInterval] = [440, 500]
            for limit in ages { checks += [limit, limit - 7, limit - 100, 500 + limit] }
            let times = checks.flatMap { [$0 - 0.5, $0, $0 + 0.5] }.filter { $0 >= 0 }.sorted()
            // Forwards as the clock runs, then backwards, as a card with an older date asks.
            for offset in times + times.reversed() {
                let date = now.addingTimeInterval(offset)
                let fresh = FleetSummaryIndex(members: members)
                for (id, value) in stored { fresh.setReadings(value, for: id) }
                XCTAssertEqual(
                    warm.board(filter: .all, now: date, pollInterval: pollInterval),
                    fresh.board(filter: .all, now: date, pollInterval: pollInterval),
                    "interval \(pollInterval), \(offset) seconds later")
            }
        }
    }

    func testOnlyTheGroupThatPassesALimitIsComputedAgain() {
        let a = member("alpha", group: "Web"), b = member("bravo", group: "Db")
        let index = FleetSummaryIndex(members: [a, b])
        index.setReadings(readings(age: 0), for: a.id)
        index.setReadings(readings(age: 10), for: b.id)
        let live = PollingLifecyclePolicy.freshnessLimits(expectedInterval: interval).live
        func board(at offset: TimeInterval) -> FleetSummary {
            index.board(filter: .all, now: now.addingTimeInterval(offset), pollInterval: interval).total
        }
        XCTAssertEqual(board(at: 0).coverage.fresh, 2)
        XCTAssertEqual(board(at: live - 10).coverage.fresh, 2)
        XCTAssertEqual(index.groupComputeCount, 2, "nothing passed a limit yet")
        XCTAssertEqual(board(at: live - 9).coverage.delayed, 1)
        XCTAssertEqual(index.groupComputeCount, 3)
        XCTAssertEqual(board(at: live + 1).coverage.delayed, 2)
        XCTAssertEqual(index.groupComputeCount, 4)
    }

    // MARK: Member order of the total (issue #276)

    func testTheTotalKeepsTheOrderOfTheMembers() {
        let favourite = member("zulu", group: "Z", tags: ["eu"], favourite: true)
        let others = (1...5).map { member("a\($0)", group: "A", tags: $0 % 2 == 0 ? ["eu"] : []) }
        let loose = member("loose", tags: ["eu"])
        for members in [[favourite] + others + [loose], [others[0], loose, favourite] + others.dropFirst()] {
            let index = FleetSummaryIndex(members: members)
            for filter in [FleetFilter.all, .favorites, .noGroup, .group("A"), .tag("eu")] {
                let kept = members.filter { FleetSummaryPolicy.contains(filter, $0) }
                let board = index.board(filter: filter, now: now, pollInterval: interval, polledServerIDs: [])
                let direct = FleetSummaryPolicy.summarise(
                    kept, readings: [:], now: now, pollInterval: interval, polledServerIDs: [])
                XCTAssertEqual(board.total.notConnected.map(\.id), direct.notConnected.map(\.id), "\(filter)")
                XCTAssertEqual(board.total.notConnected.map(\.id), kept.map(\.id), "\(filter)")
            }
            let all = index.board(filter: .all, now: now, pollInterval: interval, polledServerIDs: [])
            XCTAssertEqual(all.groups.map(\.title), ["A", "Z", "No group"], "the groups stay in their own order")
            XCTAssertTrue(all.total.notConnected.prefix(5).contains { $0.id == favourite.id })
        }
    }
}
