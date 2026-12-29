import Foundation
import Testing
@testable import NodexCore

/// A fault that is known, or a server nobody asked, must not be shown as something else.
struct MonitoringTruthTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let server = UUID()

    // MARK: Widget row and summary

    private func summary(_ rows: [HealthWidgetRow], at now: Date) -> HealthWidgetSummary {
        HealthWidgetSummary(
            snapshot: HealthWidgetSnapshot(access: .unknown, rows: rows, expectedServerCount: rows.count), now: now)
    }

    /// One reachable check through the real evaluator and delivery policy, as the wake cycle runs it.
    private func check(
        _ rules: HealthRule..., facts: HealthFacts?, firing: inout [String: FiringAlert],
        previous: HealthWidgetRow?, at time: Date
    ) -> HealthWidgetRow {
        let outcome = BackgroundProbeOutcome(sshReachable: true)
        let result = BackgroundCheckEvaluator.evaluate(
            serverDisplayName: "s", rules: rules, plan: BackgroundProbePlanner.plan(for: rules),
            outcome: outcome, onHostFacts: facts)
        firing = AlertDeliveryPolicy.decide(
            findings: result.findings, previouslyFiring: firing, overrides: [:],
            skippedRuleIDs: result.skippedRuleIDs, now: time
        ).newFiring
        let row = HealthWidgetRow.make(
            serverID: server, checkedAt: time, outcome: outcome, findings: result.findings,
            skippedRuleIDs: result.skippedRuleIDs, firing: firing)
        return previous.map(row.keepingMeasuredTime) ?? row
    }

    @Test func criticalFaultStaysKnownWhileLaterRunsHaveNoHostFactsAndClearsOnceMeasured() {
        let rule = HealthRule.threshold(id: UUID(), metric: .disk, warning: 80, critical: 95, enabled: true)
        var firing: [String: FiringAlert] = [:]
        var row = check(rule, facts: HealthFacts(diskUsage: 97), firing: &firing, previous: nil, at: t0)
        #expect(row.status == .critical && row.notRechecked == nil)

        for minutes in [20.0, 40.0] {
            let time = t0.addingTimeInterval(minutes * 60)
            row = check(rule, facts: nil, firing: &firing, previous: row, at: time)
            #expect(row.partial && row.status == .clear)
            let shown = summary([row], at: time)
            #expect(shown.worstUnconfirmedStatus == .critical)
            #expect(shown.unconfirmedCount == 1)
            #expect(shown.unconfirmedSince == t0, "the time of the measurement, not of the blind check")
        }

        let later = t0.addingTimeInterval(3600)
        row = check(rule, facts: HealthFacts(diskUsage: 10), firing: &firing, previous: row, at: later)
        #expect(row.notRechecked == nil)
        #expect(summary([row], at: later).display == .allClear)
    }

    @Test func faultMeasuredBesideAnOlderMilderOneKeepsItsOwnTime() {
        let disk = HealthRule.threshold(id: UUID(), metric: .disk, warning: 80, critical: 95, enabled: true)
        let memory = HealthRule.threshold(id: UUID(), metric: .memory, warning: 80, critical: 95, enabled: true)
        let t1 = t0.addingTimeInterval(1200)
        var firing: [String: FiringAlert] = [:]
        var row = check(
            disk, memory, facts: HealthFacts(memoryUsage: 85, diskUsage: 10), firing: &firing, previous: nil, at: t0)
        // The disk is measured critical while the memory warning is only carried.
        row = check(disk, memory, facts: HealthFacts(diskUsage: 97), firing: &firing, previous: row, at: t1)
        #expect(row.status == .critical && row.notRechecked == .warning && row.notRecheckedSince == t0)

        for minutes in [20.0, 40.0] {
            let time = t1.addingTimeInterval(minutes * 60)
            row = check(disk, memory, facts: nil, firing: &firing, previous: row, at: time)
            #expect(row.notRechecked == .critical)
            #expect(summary([row], at: time).unconfirmedSince == t1, "the disk's time, not the memory warning's")
        }
    }

    @Test func milderFaultDoesNotTakeTheTimeOfAWorseOneThatCleared() {
        let disk = HealthRule.threshold(id: UUID(), metric: .disk, warning: 80, critical: 95, enabled: true)
        let memory = HealthRule.threshold(id: UUID(), metric: .memory, warning: 80, critical: 95, enabled: true)
        var firing: [String: FiringAlert] = [:]
        var row = check(
            disk, memory, facts: HealthFacts(memoryUsage: 10, diskUsage: 97), firing: &firing, previous: nil, at: t0)
        row = check(
            disk, memory, facts: HealthFacts(memoryUsage: 85), firing: &firing, previous: row,
            at: t0.addingTimeInterval(1200))
        #expect(row.notRechecked == .critical && row.notRecheckedSince == t0)
        // The disk is measured healthy; only the memory warning is left unconfirmed.
        row = check(
            disk, memory, facts: HealthFacts(diskUsage: 10), firing: &firing, previous: row,
            at: t0.addingTimeInterval(2400))
        #expect(row.notRechecked == .warning && row.notRecheckedSince == nil)
    }

    @Test func staleFaultBesideAFreshClearServerIsStillKnown() {
        let rows = [
            HealthWidgetRow(serverID: UUID(), checkedAt: t0.addingTimeInterval(-7200), status: .critical, partial: false),
            HealthWidgetRow(serverID: UUID(), checkedAt: t0, status: .clear, partial: false),
        ]
        let shown = summary(rows, at: t0)
        #expect(shown.worstUnconfirmedStatus == .critical)
        #expect(shown.unconfirmedSince == t0.addingTimeInterval(-7200))
        // An old clear row is not a fault.
        let clear = HealthWidgetRow(serverID: UUID(), checkedAt: t0.addingTimeInterval(-7200), status: .clear, partial: false)
        #expect(summary([clear, rows[1]], at: t0).worstUnconfirmedStatus == nil)
    }

    /// The widget reads the fault from here when no row is fresh, instead of only saying "out of date".
    @Test func faultIsStillKnownWithItsTimeWhenEveryRowIsStale() {
        let measured = t0.addingTimeInterval(-7200)
        let rows = [
            HealthWidgetRow(serverID: UUID(), checkedAt: measured, status: .critical, partial: false),
            HealthWidgetRow(serverID: UUID(), checkedAt: t0.addingTimeInterval(-5400), status: .clear, partial: false),
        ]
        let shown = summary(rows, at: t0)
        #expect(shown.display == .stale)
        #expect(shown.worstUnconfirmedStatus == .critical && shown.unconfirmedCount == 1)
        #expect(shown.unconfirmedSince == measured)
        // Without a fault there is nothing to keep: the widget stays "out of date".
        let clear = summary([rows[1]], at: t0)
        #expect(clear.display == .stale && clear.worstUnconfirmedStatus == nil)
    }

    @Test func rowsWrittenBeforeFaultsWereKeptStillDecodeAndNewOnesRoundTrip() throws {
        let old = #"{"schemaVersion":1,"access":{"kind":"unknown"},"rows":[{"serverID":"\#(server.uuidString)","checkedAt":1,"status":"critical","partial":true}]}"#
        let decoded = try #require(HealthWidgetSnapshot.decode(Data(old.utf8)))
        #expect(decoded.rows.first?.status == .critical)
        #expect(decoded.rows.first?.notRechecked == nil)

        let kept = HealthWidgetSnapshot(access: .unknown, rows: [
            HealthWidgetRow(
                serverID: server, checkedAt: t0, status: .clear, partial: true,
                notRechecked: .critical, notRecheckedSince: t0.addingTimeInterval(-60))
        ])
        #expect(HealthWidgetSnapshot.decode(try kept.encode()) == kept)
    }

    // MARK: On-host HTTP check

    private func runProbe(url: String, curlStub: String) throws -> [String: Bool] {
        try runProbe(url: url, tool: "curl", stub: curlStub)
    }

    /// Runs the real probe with a stub HTTP client, with stderr merged into stdout as a PTY does. PATH holds
    /// only the stub, so the test machine's own curl cannot answer in place of a stub `wget`.
    private func runProbe(url: String, tool: String, stub body: String) throws -> [String: Bool] {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-http-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = dir.appendingPathComponent(tool)
        try "#!/bin/sh\n\(body)\n".write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        let rule = HealthRule.httpCheck(id: UUID(), name: "site", url: url, severity: .critical, enabled: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", try #require(try BackgroundHostFactsPolicy.command(for: [rule]))]
        process.environment = ["PATH": dir.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return BackgroundHostFactsPolicy.parse(String(decoding: data, as: UTF8.self)).facts.httpResults
    }

    @Test func failingCurlThatPrintsAnErrorIsAFailedCheck() throws {
        let probe = try runProbe(
            url: "http://app.internal/", curlStub: "echo 'curl: (7) Failed to connect' >&2; exit 7")
        #expect(probe == ["site": false])
        #expect(try runProbe(url: "http://app.internal/", curlStub: "exit 0") == ["site": true])
    }

    @Test func certificateChecksAreSkippedForLoopbackOnly() throws {
        // The stub succeeds only when certificate checks are off.
        let stub = "case \"$1\" in *k*) exit 0 ;; *) exit 60 ;; esac"
        #expect(try runProbe(url: "https://127.0.0.1/", curlStub: stub) == ["site": true])
        #expect(try runProbe(url: "https://app.internal/", curlStub: stub) == ["site": false])
    }

    @Test func certificateChecksAreSkippedForLoopbackOnlyWhenTheHostHasJustWget() throws {
        let stub = "case \"$*\" in *--no-check-certificate*) exit 0 ;; *) exit 5 ;; esac"
        #expect(try runProbe(url: "https://127.0.0.1/", tool: "wget", stub: stub) == ["site": true])
        #expect(try runProbe(url: "https://app.internal/", tool: "wget", stub: stub) == ["site": false])
    }

    // MARK: Fleet Board

    private func readings(age: TimeInterval) -> FleetLatestReadings {
        var r = FleetLatestReadings()
        r.record(timestamp: t0.addingTimeInterval(-age), cpu: 10, memory: 20, disk: 30)
        return r
    }

    @Test func aServerTheAppDoesNotPollIsNotConnectedRatherThanNotReporting() {
        let open = FleetMember(id: UUID(), name: "alpha", groupName: nil)
        let other = FleetMember(id: UUID(), name: "bravo", groupName: nil)
        let index = FleetSummaryIndex(members: [open, other])
        index.setReadings(readings(age: 2), for: open.id)
        index.setReadings(readings(age: 7200), for: other.id)

        let board = index.board(filter: .all, now: t0, pollInterval: 10, polledServerIDs: [open.id]).total
        #expect(board.exceptions.isEmpty)
        #expect(board.coverage.fresh == 1 && board.coverage.notConnected == 1 && board.coverage.stale == 0)
        #expect(!board.coverage.isMissingPolledReading)
        #expect(board.notConnected.map(\.lastSampleAt) == [t0.addingTimeInterval(-7200)])
        #expect(board.notConnected.first?.worst == nil, "a reading two hours old says nothing about now")
        index.setReadings(readings(age: 60), for: other.id)
        let checked = index.board(filter: .all, now: t0, pollInterval: 10, polledServerIDs: [open.id]).total
        #expect(checked.notConnected.first?.worst == FleetWorstReading(kind: .disk, value: 30))
        index.setReadings(readings(age: 7200), for: other.id)

        // After a switch the cached summary must not keep the earlier answer. The restored reading emptied the
        // cache, so the board is read once more: the switch is then the only change.
        #expect(index.board(filter: .all, now: t0, pollInterval: 10, polledServerIDs: [open.id]).total == board)
        let computed = index.groupComputeCount
        _ = index.board(filter: .all, now: t0, pollInterval: 10, polledServerIDs: [open.id])
        #expect(index.groupComputeCount == computed, "the summary comes from the cache")
        let switched = index.board(filter: .all, now: t0, pollInterval: 10, polledServerIDs: [other.id])
        let rebuilt = FleetSummaryIndex(members: [open, other])
        rebuilt.setReadings(readings(age: 2), for: open.id)
        rebuilt.setReadings(readings(age: 7200), for: other.id)
        #expect(switched == rebuilt.board(filter: .all, now: t0, pollInterval: 10, polledServerIDs: [other.id]))
        #expect(switched.total.exceptions.map(\.serverID) == [other.id])
        #expect(switched.total.coverage.isMissingPolledReading)
    }
}
