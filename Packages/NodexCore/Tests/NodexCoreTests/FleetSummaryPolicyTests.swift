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
}
