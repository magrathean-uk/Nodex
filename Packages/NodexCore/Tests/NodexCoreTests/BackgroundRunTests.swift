import Foundation
import Testing

@testable import NodexCore

/// The order of work in one background run.
struct BackgroundRunQueueTests {
    @Test func silentServersDoNotHoldUpTheOthers() {
        let ids = (0..<4).map { _ in UUID() }
        var queue = BackgroundRunQueue(order: ids)
        let dialled = allDials(&queue, elapsed: 0)
        #expect(dialled == ids)
        // The first server is still silent; the last one answered and goes straight on.
        queue.finishedDial(ids[3], needsMeasurement: true)
        let next = queue.nextMeasurement(elapsed: 1)
        #expect(next == ids[3])
    }

    @Test func eachStepHasItsOwnLimit() {
        let ids = (0..<20).map { _ in UUID() }
        var queue = BackgroundRunQueue(order: ids)
        let first = allDials(&queue, elapsed: 0)
        #expect(first == Array(ids.prefix(BackgroundRunQueue.dialLimit)))
        for id in first { queue.finishedDial(id, needsMeasurement: true) }
        let second = queue.nextDial(elapsed: 1)
        #expect(second == ids[BackgroundRunQueue.dialLimit])

        var measured = 0
        while queue.nextMeasurement(elapsed: 1) != nil { measured += 1 }
        #expect(measured == BackgroundRunQueue.measurementLimit)
        queue.finishedMeasurement()
        while queue.nextMeasurement(elapsed: 1) != nil { measured += 1 }
        #expect(measured == BackgroundRunQueue.measurementLimit + 1)
    }

    @Test func aServerThatAnsweredTooLateIsStillReported() {
        let ids = [UUID(), UUID()]
        var queue = BackgroundRunQueue(order: ids)
        _ = queue.nextDial(elapsed: 0)
        let lateDial = queue.nextDial(elapsed: BackgroundRunQueue.dialBudget)
        #expect(lateDial == nil)
        queue.finishedDial(ids[0], needsMeasurement: true)
        let early = queue.takeUnmeasured(elapsed: 1)
        #expect(early.isEmpty)
        let late = BackgroundRunQueue.measurementBudget
        let lateMeasurement = queue.nextMeasurement(elapsed: late)
        #expect(lateMeasurement == nil)
        let left = queue.takeUnmeasured(elapsed: late)
        #expect(left == [ids[0]])
        let again = queue.takeUnmeasured(elapsed: late)
        #expect(again.isEmpty)
    }

    private func allDials(_ queue: inout BackgroundRunQueue, elapsed: TimeInterval) -> [UUID] {
        var ids: [UUID] = []
        while let id = queue.nextDial(elapsed: elapsed) { ids.append(id) }
        return ids
    }
}

/// Which failed dials say something about the server.
struct BackgroundDialJudgementTests {
    private let failures: [BackgroundDialOutcome] = [.timedOut, .refused, .sshNotAnswering]

    /// Away from home or without the VPN these addresses lead nowhere, or to somebody else's device.
    @Test(arguments: ["192.168.1.10", "10.0.0.5", "100.64.0.7", "nas.local", "nas", "NAS.home.arpa", "fd12::1", "[fe80::1]"])
    func silenceAtAPrivateAddressIsNoOutageUnlessAskedFor(host: String) {
        for failure in failures {
            #expect(!failure.judgesServer(host: host, alertsWhenPrivateHostIsSilent: false))
            #expect(failure.judgesServer(host: host, alertsWhenPrivateHostIsSilent: true))
        }
        #expect(BackgroundDialOutcome.connected.judgesServer(host: host, alertsWhenPrivateHostIsSilent: false))
    }

    @Test(arguments: ["web.example.com", "192.0.2.10", "2001:db8::1"])
    func silenceAtAPublicAddressIsAnOutage(host: String) {
        for failure in failures {
            #expect(failure.judgesServer(host: host, alertsWhenPrivateHostIsSilent: false))
        }
        #expect(!BackgroundDialOutcome.nameNotResolved.judgesServer(host: host, alertsWhenPrivateHostIsSilent: true))
    }

    @Test func anOpenPortWithoutSSHIsAnOutageWithItsOwnText() {
        #expect(
            BackgroundDialOutcome.sshNotAnswering.failureMessage(serverName: "web")
                == "web: the SSH port is open, but SSH does not answer.")
    }

    @Test func onlyALineThatStartsWithTheMarkIsAGreeting() {
        func verdict(_ text: String) -> Bool? { SSHGreetingPolicy.isSSHServer(Data(text.utf8)) }
        #expect(verdict("SSH-2.0-OpenSSH_9.9\r\n") == true)
        #expect(verdict("Authorised use only\r\nSSH-2.0-test\r\n") == true)
        #expect(verdict("") == nil)
        #expect(verdict("SS") == nil)
        #expect(verdict("HTTP/1.1 400 not SSH-2.0\r\n") == nil)
        #expect(verdict(String(repeating: "x", count: SSHGreetingPolicy.maximumBytes)) == false)
    }
}

/// A check whose sign-in was refused.
struct BackgroundSignInPolicyTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func decide(
        _ outcome: BackgroundSignInOutcome, firing: [String: FiringAlert] = [:]
    ) -> BackgroundAlertDecision {
        AlertDeliveryPolicy.decide(
            findings: [BackgroundSignInRule.finding(for: outcome, serverDisplayName: "web", host: "web.example.com")]
                .compactMap { $0 },
            previouslyFiring: firing, overrides: [:], skippedRuleIDs: outcome.unjudgedRuleIDs, now: now)
    }

    @Test(arguments: [BackgroundSignInOutcome.credentialRejected, .hostKeyChanged])
    func aRefusalAlertsOnceAndLastsUntilASignInWorks(outcome: BackgroundSignInOutcome) {
        let first = decide(outcome)
        #expect(first.notify.count == 1)
        #expect(decide(outcome, firing: first.newFiring).notify.isEmpty)
        // A locked phone or an unreachable server says nothing about the sign-in.
        let unknown = decide(.notKnown, firing: first.newFiring)
        #expect(unknown.recovered.isEmpty)
        #expect(unknown.newFiring == first.newFiring)
        #expect(decide(.accepted, firing: first.newFiring).recovered.count == 1)
    }

    @Test func anUntrustedKeyIsNeitherAnAlertNorARecovery() {
        let changed = decide(.hostKeyChanged)
        let untrusted = decide(.hostKeyNotTrusted, firing: changed.newFiring)
        #expect(untrusted.notify.isEmpty)
        #expect(untrusted.recovered.isEmpty)
    }

    @Test func aRefusalStandsOnlyForTheCredentialItMet() {
        let paused = BackgroundSignInProblem(outcome: .credentialRejected, pausedFor: "a")
        #expect(paused.standingOutcome(for: "a") == .credentialRejected)
        #expect(paused.standingOutcome(for: "b") == nil)
        #expect(BackgroundSignInProblem(outcome: .hostKeyNotTrusted).standingOutcome(for: "a") == nil)
    }

    /// On another network a private address can answer with another device's key.
    @Test func aChangedKeyPausesOnlyAPublicAddress() throws {
        #expect(BackgroundSignInRule.pausesAfterHostKeyChange(host: "web.example.com"))
        #expect(!BackgroundSignInRule.pausesAfterHostKeyChange(host: "192.168.1.10"))
        let finding = try #require(
            BackgroundSignInRule.finding(for: .hostKeyChanged, serverDisplayName: "nas", host: "192.168.1.10"))
        #expect(finding.message.contains("another network"))
    }

    @Test func aRefusedSignInIsNeverAClearRow() throws {
        let finding = try #require(
            BackgroundSignInRule.finding(for: .hostKeyChanged, serverDisplayName: "web", host: "web.example.com"))
        func row(_ findings: [HealthFinding], _ signIn: BackgroundSignInOutcome) -> HealthWidgetRow {
            HealthWidgetRow.make(
                serverID: UUID(), checkedAt: now, outcome: BackgroundProbeOutcome(sshReachable: true),
                findings: findings, skippedRuleIDs: [], firing: decide(.hostKeyChanged).newFiring, signIn: signIn)
        }
        #expect(row([finding], .hostKeyChanged).status == .warning)
        // The next check finds the phone locked: the fault is still known, though not looked at again.
        #expect(row([], .notKnown).notRechecked == .warning)
        #expect(row([], .accepted).notRechecked == nil)
    }

    @Test func theNoteSaysWhatWasNotChecked() {
        let earlier = now.addingTimeInterval(-86_400)
        func note(_ rules: Date?, on: Bool = true, _ signIn: BackgroundSignInOutcome? = nil) -> String {
            BackgroundCheckNote.text(
                lastChecked: now, rulesChecked: rules, hasEnabledRules: on, signIn: signIn,
                relative: { $0 == now ? "now" : "yesterday" })
        }
        #expect(note(now) == "Last checked now.")
        #expect(note(earlier) == "Last checked now. All rules last checked yesterday.")
        #expect(note(nil) == "Last checked now. Some rules have not been checked yet.")
        #expect(note(now, on: false) == "Last checked now. No rule is on, so only the connection is checked.")
        #expect(note(earlier, .credentialRejected).contains("rejected the saved sign-in"))
    }

    @Test func stateWithSignInProblemsRoundTripsAndCanBeForgotten() throws {
        let server = UUID()
        var state = BackgroundAlertState()
        state.rulesCheckedAt[server] = now
        state.signInProblems[server] = BackgroundSignInProblem(outcome: .credentialRejected, pausedFor: "a")
        let back = try JSONDecoder().decode(BackgroundAlertState.self, from: JSONEncoder().encode(state))
        #expect(back == state)
        state.forget(server)
        #expect(state == BackgroundAlertState())
    }
}

/// The one request that an unattended check sends.
struct BackgroundPlanTests {
    private let rule = HealthRule.threshold(id: UUID(), metric: .disk, warning: 80, critical: 95, enabled: true)

    @Test func thePlanIsReadOnlyWithTheUsersOwnRights() throws {
        let plan = try #require(try BackgroundHostFactsPolicy.plan(for: [rule]))
        #expect(plan.privilege == .user)
        #expect(plan.isReadOnly)
        #expect(try BackgroundHostFactsPolicy.plan(for: []) == nil)
    }

    /// A section that fails last must not make the channel report the whole reading as failed.
    @Test func theExecCommandKeepsQuotesAndEndsWell() throws {
        let plan = RemoteCommandPlan.shell("printf '[A]\\n'\nfalse", timeout: 5, readOnly: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", try BackgroundHostFactsPolicy.execCommand(for: plan)]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(String(decoding: data, as: UTF8.self) == "[A]\n")
    }
}

struct BackgroundEvaluationGapTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func aPublicURLThatWasNotProbedIsSkippedNotEvaluated() {
        let rule = HealthRule.httpCheck(
            id: UUID(), name: "site", url: "https://example.com/", severity: .critical, enabled: true)
        let result = BackgroundCheckEvaluator.evaluate(
            serverDisplayName: "web", rules: [rule], plan: BackgroundProbePlanner.plan(for: [rule]),
            outcome: BackgroundProbeOutcome(sshReachable: true), onHostFacts: nil)
        #expect(result.findings.isEmpty)
        #expect(result.skippedRuleIDs == [rule.id])
    }

    /// Only the connection was tested, so the widget must not say "All clear".
    @Test func aServerWithEveryRuleOffIsNotAllClear() {
        let evaluation = BackgroundCheckEvaluator.evaluate(
            serverDisplayName: "web", rules: [], plan: BackgroundProbePlanner.plan(for: []),
            outcome: BackgroundProbeOutcome(sshReachable: true), onHostFacts: nil)
        let row = HealthWidgetRow.make(
            serverID: UUID(), checkedAt: now, outcome: BackgroundProbeOutcome(sshReachable: true),
            findings: evaluation.findings, skippedRuleIDs: evaluation.skippedRuleIDs, hasEnabledRules: false)
        #expect(row.partial)
        let snapshot = HealthWidgetSnapshot(access: .unknown, rows: [row], expectedServerCount: 1)
        #expect(HealthWidgetSummary(snapshot: snapshot, now: now).display == .attention(.clear))
    }

    /// Snooze, a check that still sees the fault, a check that does not: the end of the fault is reported.
    @Test func aFaultThatEndsDuringASnoozeRecovers() {
        let finding = HealthFinding(ruleID: UUID(), title: "CPU threshold", message: "m", severity: .critical)
        func decide(
            _ findings: [HealthFinding], _ firing: [String: FiringAlert], _ overrides: [UUID: AlertLocalOverrideState],
            at offset: TimeInterval
        ) -> BackgroundAlertDecision {
            AlertDeliveryPolicy.decide(
                findings: findings, previouslyFiring: firing, overrides: overrides, now: now.addingTimeInterval(offset))
        }
        let first = decide([finding], [:], [:], at: 0)
        let snooze = [finding.ruleID: AlertLocalOverridePolicy.snooze(current: nil, duration: 3600, now: now)]
        let snoozed = decide([finding], first.newFiring, snooze, at: 900)
        #expect(snoozed.notify.isEmpty)
        #expect(snoozed.recovered.isEmpty)
        #expect(decide([], snoozed.newFiring, snoozed.newOverrides, at: 1800).recovered.count == 1)
        // Still there when the snooze has run out: it reminds.
        #expect(decide([finding], snoozed.newFiring, snoozed.newOverrides, at: 3601).notify == [finding])
    }
}

/// Values stored while the device's clock was days ahead.
struct ClockPolicyTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var ahead: Date { now.addingTimeInterval(2 * 86_400) }

    @Test func aSmallCorrectionIsNotAhead() {
        #expect(!ClockPolicy.isAhead(now.addingTimeInterval(ClockPolicy.tolerance), of: now))
        #expect(ClockPolicy.isAhead(now.addingTimeInterval(ClockPolicy.tolerance + 1), of: now))
    }

    @Test func aDateAheadOfTheClockGivesWay() {
        #expect(ClockPolicy.replaces(now, ahead, now: now))
        #expect(!ClockPolicy.replaces(ahead, now, now: now))
        #expect(ClockPolicy.replaces(ahead, nil, now: now))
        #expect(!ClockPolicy.replaces(now.addingTimeInterval(-60), now, now: now))
    }

    @Test func aWidgetRowFromTheFutureIsOutOfDateWithoutAnAge() {
        let row = HealthWidgetRow(serverID: UUID(), checkedAt: ahead, status: .clear, partial: false)
        let summary = HealthWidgetSummary(
            snapshot: HealthWidgetSnapshot(access: .unknown, rows: [row], expectedServerCount: 1), now: now)
        #expect(summary.display == .stale)
        #expect(summary.latestCheckedAt == nil)
    }

    @Test func theFleetBoardTakesTheNewSampleAndNeverTrustsTheFutureOne() {
        let server = FleetMember(id: UUID(), name: "web", groupName: nil)
        var readings = FleetLatestReadings()
        readings.record(timestamp: ahead, cpu: 99, memory: nil, disk: nil, now: now)
        func summary() -> FleetSummary {
            FleetSummaryPolicy.summarise([server], readings: [server.id: readings], now: now, pollInterval: 10)
        }
        #expect(summary().coverage.fresh == 0)
        #expect(summary().cpu.contributing == 0)

        var live = FleetLatestReadings()
        live.record(timestamp: now, cpu: 5, memory: nil, disk: nil, now: now)
        // A cold load that arrives after a live sample does not bring the future one back.
        var merged = live
        merged.merge(readings, now: now)
        #expect(merged == live)

        readings.record(timestamp: now, cpu: 5, memory: nil, disk: nil, now: now)
        #expect(readings == live)
        #expect(summary().coverage.fresh == 1)
    }
}
