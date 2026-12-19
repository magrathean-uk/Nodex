import Foundation
import Testing
@testable import NodexCore

struct HealthWidgetSnapshotTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let hour: TimeInterval = 3600

    private func row(_ status: HealthWidgetStatus, age: TimeInterval = 0, partial: Bool = false) -> HealthWidgetRow {
        HealthWidgetRow(serverID: UUID(), checkedAt: t0.addingTimeInterval(-age), status: status, partial: partial)
    }

    /// Coverage defaults to "every expected server has a row"; pass `expected` to vary it.
    private func snapshot(
        _ rows: [HealthWidgetRow], access: HealthWidgetAccess = .lifetime, expected: Int? = -1
    ) -> HealthWidgetSnapshot {
        HealthWidgetSnapshot(access: access, rows: rows, expectedServerCount: expected == -1 ? rows.count : expected)
    }

    private func summary(_ s: HealthWidgetSnapshot?, staleAfter: TimeInterval = 3600) -> HealthWidgetSummary {
        HealthWidgetSummary(snapshot: s, now: t0, staleAfter: staleAfter)
    }

    // MARK: Codec

    @Test func versionOneRoundTrips() throws {
        let original = snapshot(
            [row(.warning, age: 30, partial: true), row(.clear), row(.unreachable, age: 5000)],
            access: .until(t0.addingTimeInterval(86_400.5))
        )
        #expect(HealthWidgetSnapshot.currentSchemaVersion == 1)
        #expect(original.schemaVersion == 1)
        let decoded = HealthWidgetSnapshot.decode(try original.encode())
        #expect(decoded == original)
    }

    @Test(arguments: [HealthWidgetAccess.unknown, .inactive, .lifetime, .until(Date(timeIntervalSinceReferenceDate: 12.25))])
    func everyAccessStateRoundTrips(access: HealthWidgetAccess) throws {
        let original = snapshot([row(.clear)], access: access)
        #expect(HealthWidgetSnapshot.decode(try original.encode())?.access == access)
    }

    @Test func unknownSchemaVersionDecodesAsUnavailable() {
        for version in [0, 2, 99, -1] {
            let json = #"{"schemaVersion":\#(version),"access":{"kind":"lifetime"},"rows":[]}"#
            #expect(HealthWidgetSnapshot.decode(Data(json.utf8)) == nil)
        }
        // A future version may reshape rows; the reader must not guess at them.
        let future = #"{"schemaVersion":2,"rows":"something new"}"#
        #expect(HealthWidgetSnapshot.decode(Data(future.utf8)) == nil)
    }

    @Test func corruptOrIncompleteDataDecodesAsUnavailable() throws {
        let valid = try snapshot([row(.clear)]).encode()
        let cases: [Data] = [
            Data(),
            Data("not json".utf8),
            Data("[]".utf8),
            Data("{}".utf8),
            valid.prefix(valid.count / 2),
            Data(#"{"schemaVersion":1,"access":{"kind":"lifetime"}}"#.utf8),
            Data(#"{"schemaVersion":1,"access":{"kind":"forever"},"rows":[]}"#.utf8),
            Data(#"{"schemaVersion":1,"access":{"kind":"until"},"rows":[]}"#.utf8),
            Data(#"{"schemaVersion":1,"access":{"kind":"lifetime"},"rows":[{"serverID":"nope","checkedAt":1,"status":"clear","partial":false}]}"#.utf8),
            Data(#"{"schemaVersion":1,"access":{"kind":"lifetime"},"rows":[{"serverID":"\#(UUID().uuidString)","checkedAt":1,"status":"fine","partial":false}]}"#.utf8),
        ]
        for data in cases {
            #expect(HealthWidgetSnapshot.decode(data) == nil)
        }
    }

    @Test func oneBadRowRejectsTheWholeSnapshotNeverAPartialOne() throws {
        let id = UUID().uuidString
        let json = #"{"schemaVersion":1,"access":{"kind":"lifetime"},"rows":[{"serverID":"\#(id)","checkedAt":1,"status":"clear","partial":false},{"serverID":"\#(UUID().uuidString)","checkedAt":1,"status":"bogus","partial":false}]}"#
        #expect(HealthWidgetSnapshot.decode(Data(json.utf8)) == nil)
    }

    @Test func duplicateServerRowsDecodeAsUnavailable() throws {
        let id = UUID()
        let dup = [
            HealthWidgetRow(serverID: id, checkedAt: t0, status: .clear, partial: false),
            HealthWidgetRow(serverID: id, checkedAt: t0, status: .critical, partial: false),
        ]
        #expect(HealthWidgetSnapshot.decode(try snapshot(dup).encode()) == nil)
    }

    @Test func encodedFileCarriesOnlyTheAllowedKeys() throws {
        let data = try snapshot([row(.critical, partial: true)], access: .until(t0)).encode()
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["schemaVersion", "access", "rows", "expectedServerCount"])
        let rows = try #require(object["rows"] as? [[String: Any]])
        #expect(Set(rows[0].keys) == ["serverID", "checkedAt", "status", "partial"])
        let access = try #require(object["access"] as? [String: Any])
        #expect(Set(access.keys) == ["kind", "until"])
    }

    // MARK: Precedence and display

    @Test func statusPrecedence() {
        let order: [HealthWidgetStatus] = [.unreachable, .critical, .warning, .info, .clear]
        for (i, higher) in order.enumerated() {
            for lower in order[(i + 1)...] {
                #expect(higher > lower)
                let s = summary(snapshot([row(lower), row(higher), row(lower)]))
                #expect(s.worstFreshStatus == higher)
                #expect(s.display == .attention(higher))
            }
        }
    }

    @Test func countsSeparateFreshStaleAndPartial() {
        let s = summary(snapshot([
            row(.clear), row(.clear, partial: true), row(.warning, age: 10),
            row(.critical, age: 7200), row(.unreachable, age: 9000, partial: true),
        ]))
        #expect(s.freshCount(.clear) == 2)
        #expect(s.freshCount(.warning) == 1)
        #expect(s.freshCount(.critical) == 0)
        #expect(s.freshCount(.unreachable) == 0)
        #expect(s.staleCount == 2)
        #expect(s.partialCount == 2)
        #expect(s.worstFreshStatus == .warning)
    }

    @Test func staleRowsNeverRaiseTheWorstFreshStatus() {
        let s = summary(snapshot([row(.clear), row(.critical, age: 7200)]))
        #expect(s.worstFreshStatus == .clear)
        #expect(s.display == .attention(.clear))
    }

    @Test func rowExactlyAtTheStaleThresholdIsStale() {
        let justInside = summary(snapshot([row(.clear, age: hour - 0.001)]))
        #expect(justInside.staleCount == 0)
        #expect(justInside.display == .allClear)
        let exactly = summary(snapshot([row(.clear, age: hour)]))
        #expect(exactly.staleCount == 1)
        #expect(exactly.worstFreshStatus == nil)
        #expect(exactly.display != .allClear)
    }

    @Test func defaultStaleThresholdIsSixtyMinutes() {
        let snap = snapshot([row(.clear, age: 3599), row(.clear, age: 3600)])
        let s = HealthWidgetSummary(snapshot: snap, now: t0)
        #expect(HealthWidgetSummary.defaultStaleAfter == 3600)
        #expect(s.staleCount == 1)
    }

    @Test func allStaleRowsShowStaleNotAllClear() {
        let s = summary(snapshot([row(.clear, age: 7200), row(.clear, age: 9000)]))
        #expect(s.display == .stale)
    }

    @Test func partialRowsNeverGiveAllClear() {
        #expect(summary(snapshot([row(.clear, partial: true)])).display == .attention(.clear))
        #expect(summary(snapshot([row(.clear), row(.clear, partial: true)])).display == .attention(.clear))
        #expect(summary(snapshot([row(.clear), row(.clear)])).display == .allClear)
    }

    @Test func staleRowBesideFreshClearRowsIsNotAllClear() {
        #expect(summary(snapshot([row(.clear), row(.clear, age: 7200)])).display == .attention(.clear))
    }

    @Test func infoIsAttentionNotAllClear() {
        #expect(summary(snapshot([row(.clear), row(.info)])).display == .attention(.info))
    }

    @Test func unavailableAndEmptyDisplaysIgnoreLegacyAccessStatus() {
        #expect(summary(nil).display == .unavailable)
        #expect(summary(snapshot([row(.critical)], access: .unknown)).display == .attention(.critical))
        #expect(summary(snapshot([row(.critical)], access: .inactive)).display == .attention(.critical))
        #expect(summary(snapshot([])).display == .empty)
        #expect(summary(snapshot([], access: .inactive)).display == .empty)
    }

    // MARK: Timeline boundary

    @Test func nextBoundaryUsesRowFreshnessRegardlessOfLegacyAccessStatus() {
        let rows = [row(.clear, age: 600), row(.clear, age: 1800)]  // stale at +3000 and +1800
        for access in [HealthWidgetAccess.unknown, .inactive, .until(t0.addingTimeInterval(100))] {
            #expect(summary(snapshot(rows, access: access)).nextBoundary(after: t0) == t0.addingTimeInterval(1800))
        }
    }

    @Test func nextBoundaryIsStrictlyInTheFuture() {
        let snap = snapshot([row(.clear, age: hour)], access: .until(t0))  // both boundaries are exactly now
        #expect(summary(snap).nextBoundary(after: t0) == nil)
        let s = summary(snapshot([row(.clear, age: 3000)]))
        #expect(s.nextBoundary(after: t0.addingTimeInterval(600)) == nil)
        #expect(s.nextBoundary(after: t0.addingTimeInterval(599.5)) == t0.addingTimeInterval(600))
    }

    @Test func nextBoundaryIsNilWhenNothingWillChange() {
        #expect(summary(nil).nextBoundary(after: t0) == nil)
        #expect(summary(snapshot([])).nextBoundary(after: t0) == nil)
        #expect(summary(snapshot([row(.clear, age: 7200)])).nextBoundary(after: t0) == nil)
        #expect(summary(snapshot([row(.clear, age: 7200)], access: .until(t0.addingTimeInterval(-1)))).nextBoundary(after: t0) == nil)
    }

    @Test func legacyExpiredAccessDoesNotHideHealthOrStopFreshnessUpdates() {
        let snap = snapshot([row(.critical)], access: .until(t0.addingTimeInterval(-1)))
        let current = HealthWidgetSummary(snapshot: snap, now: t0)
        #expect(current.display == .attention(.critical))
        #expect(current.nextBoundary(after: t0) == t0.addingTimeInterval(3600))
    }

    @Test func nextBoundaryHonoursACustomStaleThreshold() {
        let s = summary(snapshot([row(.clear, age: 60)]), staleAfter: 300)
        #expect(s.nextBoundary(after: t0) == t0.addingTimeInterval(240))
    }

    @Test func displayAtTheBoundaryDiffersFromBeforeIt() {
        let snap = snapshot([row(.clear, age: 600)])
        let s = HealthWidgetSummary(snapshot: snap, now: t0)
        let boundary = s.nextBoundary(after: t0)!
        #expect(s.display == .allClear)
        #expect(HealthWidgetSummary(snapshot: snap, now: boundary).display == .stale)
    }

    // MARK: Evaluation mapping

    private func finding(_ severity: HealthRuleSeverity, title: String = "x") -> HealthFinding {
        HealthFinding(ruleID: UUID(), title: title, message: "m", severity: severity)
    }

    private func map(
        reachable: Bool = true, findings: [HealthFinding] = [], skipped: Set<UUID> = []
    ) -> HealthWidgetRow {
        HealthWidgetRow.make(
            serverID: UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!,
            checkedAt: t0,
            outcome: BackgroundProbeOutcome(sshReachable: reachable),
            findings: findings,
            skippedRuleIDs: skipped
        )
    }

    @Test func mappingCarriesIdentityAndTimestamp() {
        let r = map()
        #expect(r.serverID == UUID(uuidString: "00000000-0000-0000-0000-0000000000AA"))
        #expect(r.checkedAt == t0)
    }

    @Test func noFindingsAndNothingSkippedIsCompleteClear() {
        let r = map()
        #expect(r.status == .clear)
        #expect(!r.partial)
    }

    @Test func worstFindingSeverityWins() {
        #expect(map(findings: [finding(.info)]).status == .info)
        #expect(map(findings: [finding(.info), finding(.warning)]).status == .warning)
        #expect(map(findings: [finding(.warning), finding(.critical), finding(.info)]).status == .critical)
    }

    @Test func unreachableOutranksEveryFinding() {
        let r = map(reachable: false, findings: [BackgroundReachabilityRule.finding(serverDisplayName: "s")])
        #expect(r.status == .unreachable)
        #expect(map(reachable: false).status == .unreachable)
    }

    @Test func skippedRulesMakeTheRowPartialButKnownFailuresStillCount() {
        let skipped = map(skipped: [UUID()])
        #expect(skipped.partial)
        #expect(skipped.status == .clear)
        let failing = map(findings: [finding(.critical)], skipped: [UUID(), UUID()])
        #expect(failing.partial)
        #expect(failing.status == .critical)
    }

    @Test func mappingMatchesTheRealEvaluator() {
        let ruleID = UUID()
        let rules: [HealthRule] = [.serviceFailed(id: ruleID, serviceName: "nginx.service", severity: .warning, enabled: true)]
        let plan = BackgroundProbePlanner.plan(for: rules)
        let down = BackgroundCheckEvaluator.evaluate(
            serverDisplayName: "s", rules: rules, plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: false), onHostFacts: nil
        )
        let downRow = HealthWidgetRow.make(
            serverID: UUID(), checkedAt: t0, outcome: BackgroundProbeOutcome(sshReachable: false),
            findings: down.findings, skippedRuleIDs: down.skippedRuleIDs
        )
        #expect(downRow.status == .unreachable)
        #expect(downRow.partial)

        let noFacts = BackgroundCheckEvaluator.evaluate(
            serverDisplayName: "s", rules: rules, plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: true), onHostFacts: nil
        )
        let noFactsRow = HealthWidgetRow.make(
            serverID: UUID(), checkedAt: t0, outcome: BackgroundProbeOutcome(sshReachable: true),
            findings: noFacts.findings, skippedRuleIDs: noFacts.skippedRuleIDs
        )
        #expect(noFactsRow.status == .clear)
        #expect(noFactsRow.partial)

        let facts = HealthFacts(failedServices: ["nginx.service"])
        let full = BackgroundCheckEvaluator.evaluate(
            serverDisplayName: "s", rules: rules, plan: plan,
            outcome: BackgroundProbeOutcome(sshReachable: true), onHostFacts: facts,
            onHostCoverage: BackgroundFactCoverage(portsEnumerated: false, failedServicesEnumerated: true)
        )
        let fullRow = HealthWidgetRow.make(
            serverID: UUID(), checkedAt: t0, outcome: BackgroundProbeOutcome(sshReachable: true),
            findings: full.findings, skippedRuleIDs: full.skippedRuleIDs
        )
        #expect(fullRow.status == .warning)
        #expect(!fullRow.partial)
    }

    // MARK: Timeline plan

    /// Legacy access expiry does not add an entry or displace health freshness boundaries.
    @Test func capPlansOnlyHealthFreshnessBoundaries() {
        let expiry = t0.addingTimeInterval(4 * hour)
        var rows = (1...9).map { i in
            HealthWidgetRow(serverID: UUID(), checkedAt: t0.addingTimeInterval(TimeInterval(i * 60) - hour),
                            status: .clear, partial: false)
        }
        rows.append(row(.warning, age: -2 * hour)) // checked in the future: fresh until expiry and beyond
        let snap = snapshot(rows, access: .until(expiry))
        let plan = HealthWidgetTimelinePlan.make(snapshot: snap, now: t0, limit: 10)
        #expect(plan.dates.count <= 10)
        #expect(plan.dates.first == t0)
        #expect(plan.dates.last == t0.addingTimeInterval(9 * 60))
        #expect(HealthWidgetSummary(snapshot: snap, now: expiry).display == .stale)
        #expect(plan.reloadAfter == t0.addingTimeInterval(3 * hour))
        #expect(zip(plan.dates, plan.dates.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func uncappedPlanHasEveryBoundaryAndNoReload() {
        let snap = snapshot([row(.clear, age: 30 * 60), row(.warning, age: 0)], access: .until(t0.addingTimeInterval(15 * 60)))
        let plan = HealthWidgetTimelinePlan.make(snapshot: snap, now: t0, limit: 10)
        #expect(plan.dates == [t0, t0.addingTimeInterval(30 * 60), t0.addingTimeInterval(hour)])
        #expect(plan.reloadAfter == nil)
    }

    @Test func tinyLimitKeepsTheFirstHealthFreshnessReload() {
        let snap = snapshot([row(.clear, age: 30 * 60), row(.warning, age: 0)], access: .until(t0.addingTimeInterval(15 * 60)))
        let plan = HealthWidgetTimelinePlan.make(snapshot: snap, now: t0, limit: 1)
        #expect(plan.dates == [t0])
        #expect(plan.reloadAfter == t0.addingTimeInterval(30 * 60))
    }

    @Test func withoutExpiryTheCapReloadsAtTheFirstOmittedBoundary() {
        let rows = (1...5).map { i in
            HealthWidgetRow(serverID: UUID(), checkedAt: t0.addingTimeInterval(TimeInterval(i * 60) - hour),
                            status: .clear, partial: false)
        }
        let plan = HealthWidgetTimelinePlan.make(snapshot: snapshot(rows), now: t0, limit: 3)
        #expect(plan.dates == [t0, t0.addingTimeInterval(60), t0.addingTimeInterval(120)])
        #expect(plan.reloadAfter == t0.addingTimeInterval(180))
    }

    @Test func pastLegacyExpiryDoesNotSuppressTheHealthTimeline() {
        let past = snapshot([row(.warning)], access: .until(t0.addingTimeInterval(-1)))
        #expect(HealthWidgetTimelinePlan.make(snapshot: past, now: t0, limit: 10).dates == [t0, t0.addingTimeInterval(hour)])
        #expect(HealthWidgetTimelinePlan.make(snapshot: nil, now: t0, limit: 10).dates == [t0])
    }

    // MARK: Coverage (#60)

    @Test func uncheckedEnabledServerBlocksAllClear() {
        let s = summary(snapshot([row(.clear), row(.clear)], expected: 3))
        #expect(s.uncheckedCount == 1)
        #expect(s.display == .attention(.clear))
    }

    @Test func nothingCheckedYetIsUncheckedNotEmpty() {
        #expect(summary(snapshot([], expected: 2)).display == .unchecked)
        #expect(summary(snapshot([], expected: 2)).uncheckedCount == 2)
        #expect(summary(snapshot([], expected: 0)).display == .empty)
    }

    @Test func unknownCoverageIsNeverAllClear() {
        let s = summary(snapshot([row(.clear)], expected: nil))
        #expect(!s.coverageKnown)
        #expect(s.display == .attention(.clear))
        #expect(summary(snapshot([row(.warning)], expected: nil)).display == .attention(.warning))
    }

    @Test func optOutLowersTheExpectedCountAndRestoresAllClear() {
        #expect(summary(snapshot([row(.clear)], expected: 2)).display != .allClear)
        #expect(summary(snapshot([row(.clear)], expected: 1)).display == .allClear)
    }

    @Test func expectedCountSurvivesTheCodecAndOldFilesDecodeAsUnknown() throws {
        let snap = snapshot([row(.clear)], expected: 4)
        #expect(HealthWidgetSnapshot.decode(try snap.encode())?.expectedServerCount == 4)
        let old = #"{"schemaVersion":1,"access":{"kind":"lifetime"},"rows":[]}"#
        #expect(HealthWidgetSnapshot.decode(Data(old.utf8))?.expectedServerCount == nil)
    }

    @Test func latestCheckIsTheNewestRow() {
        let s = summary(snapshot([row(.clear, age: 600), row(.clear, age: 60)]))
        #expect(s.latestCheckedAt == t0.addingTimeInterval(-60))
    }

    @Test func fairOrderPutsNeverAndLeastRecentlyCheckedFirst() {
        let a = UUID(), b = UUID(), c = UUID()
        let order = BackgroundCheckOrder.order([a, b, c], lastCheckedAt: [a: t0, c: t0.addingTimeInterval(-60)])
        #expect(order.first == b)
        #expect(order.dropFirst().first == c)
        #expect(order.last == a)
        let tie = BackgroundCheckOrder.order([a, b], lastCheckedAt: [:])
        #expect(tie == BackgroundCheckOrder.order([b, a], lastCheckedAt: [:]))
    }

    // MARK: Bounded plan (#61)

    @Test func planKeepsNearSimultaneousExpiriesAsOneEntry() {
        let rows = (0..<5).map { _ in row(.clear, age: 600) } + [row(.clear, age: 0)]
        let plan = HealthWidgetTimelinePlan.make(snapshot: snapshot(rows), now: t0, limit: 10)
        #expect(plan.dates == [t0, t0.addingTimeInterval(hour - 600), t0.addingTimeInterval(hour)])
    }

    @Test func planOfAnAllStaleCacheIsJustNow() {
        let plan = HealthWidgetTimelinePlan.make(snapshot: snapshot([row(.clear, age: 7200)]), now: t0, limit: 60)
        #expect(plan.dates == [t0] && plan.reloadAfter == nil)
    }

    @Test func planOverManyDistinctExpiriesIsCappedAndKeepsTheNextReload() {
        let rows = (1...500).map { i in
            HealthWidgetRow(serverID: UUID(), checkedAt: t0.addingTimeInterval(TimeInterval(i) - hour),
                            status: .clear, partial: false)
        }
        let plan = HealthWidgetTimelinePlan.make(snapshot: snapshot(rows), now: t0, limit: 60)
        #expect(plan.dates.count == 60)
        #expect(plan.dates.last == t0.addingTimeInterval(59))
        #expect(plan.reloadAfter == t0.addingTimeInterval(60))
    }
}
