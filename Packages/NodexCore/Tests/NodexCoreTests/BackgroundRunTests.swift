import Foundation
import Testing

@testable import NodexCore

/// The order of work in one background run.
struct BackgroundRunQueueTests {
    private let started = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// Servers whose turns put them in the order given.
    private func queue(_ ids: [UUID]) -> BackgroundRunQueue {
        let turns = zip(ids, ids.indices).map { ($0, started.addingTimeInterval(Double($1 - ids.count))) }
        return BackgroundRunQueue(servers: ids.shuffled(), turns: Dictionary(uniqueKeysWithValues: turns), started: started)
    }

    @Test func silentServersDoNotHoldUpTheOthers() {
        let ids = (0..<4).map { _ in UUID() }
        var queue = queue(ids)
        let dialled = allDials(&queue, elapsed: 0)
        #expect(dialled == ids)
        // The first server is still silent; the last one answered and goes straight on.
        queue.finishedDial(ids[3], needsMeasurement: true, elapsed: 1)
        let next = queue.nextMeasurement(elapsed: 1)
        #expect(next == ids[3])
    }

    @Test func eachStepHasItsOwnLimit() {
        let ids = (0..<20).map { _ in UUID() }
        var queue = queue(ids)
        let first = allDials(&queue, elapsed: 0)
        #expect(first == Array(ids.prefix(BackgroundRunQueue.dialLimit)))
        for id in first { queue.finishedDial(id, needsMeasurement: true, elapsed: 1) }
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
        var queue = queue(ids)
        _ = queue.nextDial(elapsed: 0)
        let lateDial = queue.nextDial(elapsed: BackgroundRunQueue.dialBudget)
        #expect(lateDial == nil)
        queue.finishedDial(ids[0], needsMeasurement: true, elapsed: 1)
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

    /// Two servers answered at once, in the wrong order: the one that has waited longer goes first.
    @Test func theLongestWaitLeadsNotTheFastestAnswer() {
        let ids = (0..<5).map { _ in UUID() }
        var queue = queue(ids)
        _ = allDials(&queue, elapsed: 0)
        for id in ids.reversed() { queue.finishedDial(id, needsMeasurement: true, elapsed: 1) }
        let next = queue.nextMeasurement(elapsed: 1)
        #expect(next == ids[0])
    }

    /// The clock was two days ahead during an earlier run.
    @Test func aTurnFromTheFutureDoesNotKeepAServerAtTheBack() {
        let ids = [UUID(), UUID()]
        let turns = [ids[0]: started.addingTimeInterval(-60), ids[1]: started.addingTimeInterval(2 * 86_400)]
        var queue = BackgroundRunQueue(servers: ids, turns: turns, started: started)
        let first = queue.nextDial(elapsed: 0)
        #expect(first == ids[1])
    }

    /// iOS can end a run at any moment, so what is saved has to be right after every step.
    @Test func aTurnIsADialThatLedNowhereOrACheckOfTheRules() {
        let ids = (0..<3).map { _ in UUID() }
        var queue = queue(ids)
        let before = queue.turns
        _ = allDials(&queue, elapsed: 0)
        #expect(ids.allSatisfy { queue.turns[$0] == started })
        queue.finishedDial(ids[0], needsMeasurement: false, elapsed: 8)
        #expect(queue.turns[ids[0]] == started.addingTimeInterval(8))
        // These two answered: their rules still wait, until the first one gets its slot.
        queue.finishedDial(ids[1], needsMeasurement: true, elapsed: 9)
        queue.finishedDial(ids[2], needsMeasurement: true, elapsed: 9)
        #expect(queue.turns[ids[1]] == before[ids[1]])
        _ = queue.nextMeasurement(elapsed: 10)
        #expect(queue.turns[ids[1]] == started.addingTimeInterval(10))
        let left = queue.takeUnmeasured(elapsed: BackgroundRunQueue.measurementBudget)
        #expect(left == [ids[2]])
        #expect(queue.turns[ids[2]] == before[ids[2]])
    }

    struct Fleet: Sendable, CustomTestStringConvertible {
        var answering: Int
        var silent = 0
        /// Seconds that the check of one server's rules takes.
        var check: TimeInterval
        /// The most runs in a row that may leave a server out: an even share of the 3 places, and one more run
        /// when silent servers can hold every dial.
        var longestWait: Int
        var testDescription: String { "\(answering) answering, \(silent) silent, \(Int(check)) s each" }
    }

    /// Two days of runs. What one run left out leads the next, so no server waits longer than its share.
    @Test(arguments: [
        Fleet(answering: 20, check: 4, longestWait: 1), Fleet(answering: 12, check: 8, longestWait: 1),
        Fleet(answering: 40, check: 10, longestWait: 7), Fleet(answering: 20, silent: 12, check: 4, longestWait: 2),
        Fleet(answering: 3, silent: 30, check: 8, longestWait: 2),
    ])
    func everyServersRulesGetTheirTurn(fleet: Fleet) {
        let ids = (0..<UInt8(fleet.answering + fleet.silent)).map {
            UUID(uuid: ($0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        }
        let answering = ids.suffix(fleet.answering)
        let silent = Set(ids.prefix(fleet.silent))
        var turns: [UUID: Date] = [:]
        var waiting = Dictionary(uniqueKeysWithValues: answering.map { ($0, 0) })
        var longestWait = 0
        for run in 0..<96 {
            var queue = BackgroundRunQueue(
                servers: ids, turns: turns, started: started.addingTimeInterval(Double(run) * 1800))
            let measured = Self.simulate(&queue, silent: silent, check: fleet.check)
            turns = queue.turns
            for id in answering { waiting[id] = measured.contains(id) ? 0 : waiting[id, default: 0] + 1 }
            longestWait = max(longestWait, waiting.values.max() ?? 0)
        }
        #expect(longestWait <= fleet.longestWait)
    }

    /// One run as the app drives the queue: silence takes two dials of 8 seconds and the pause between them. The
    /// same servers always answer first, and a check that is still running when iOS ends the run had its turn.
    private static func simulate(
        _ queue: inout BackgroundRunQueue, silent: Set<UUID>, check: TimeInterval
    ) -> Set<UUID> {
        enum Step { case dialled(UUID), measured }
        var pending: [(at: TimeInterval, step: Step)] = []
        var measured: Set<UUID> = []
        var elapsed: TimeInterval = 0
        while elapsed < 28 {
            while let id = queue.nextDial(elapsed: elapsed) {
                pending.append((elapsed + (silent.contains(id) ? 18 : Double(id.uuid.0) / 50), .dialled(id)))
            }
            while let id = queue.nextMeasurement(elapsed: elapsed) {
                measured.insert(id)
                pending.append((elapsed + check, .measured))
            }
            _ = queue.takeUnmeasured(elapsed: elapsed)
            guard let next = pending.indices.min(by: { pending[$0].at < pending[$1].at }) else { break }
            let event = pending.remove(at: next)
            elapsed = event.at
            switch event.step {
            case .dialled(let id): queue.finishedDial(id, needsMeasurement: !silent.contains(id), elapsed: elapsed)
            case .measured: queue.finishedMeasurement()
            }
        }
        return measured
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

    /// The dot of the DNS root changes nothing about where a name leads.
    @Test(arguments: [
        "nas.home.arpa", "NAS.Local", "db.internal", "localhost", "nas", "192.168.1.10", "100.100.1.1",
        "example.com", "ops.example.org", "203.0.113.7",
    ])
    func aFinalDotDoesNotChangeTheKindOfAHost(_ host: String) {
        let isPublic = ["example.com", "ops.example.org", "203.0.113.7"].contains(host)
        for name in [host, host + "."] {
            #expect(BackgroundProbePlanner.isPublicHost(name) == isPublic, "\(name)")
            #expect(BackgroundProbePlanner.isExternallyProbeable(urlString: "https://\(name)/health") == isPublic, "\(name)")
            #expect(BackgroundSignInRule.pausesAfterHostKeyChange(host: name) == isPublic, "\(name)")
            #expect(BackgroundDialOutcome.timedOut.judgesServer(host: name, alertsWhenPrivateHostIsSilent: false) == isPublic)
        }
    }

    /// The text beside the switch follows the policy for silence, and for a name or route that this device lacks.
    @Test(arguments: ["nas.home.arpa.", "203.0.113.7"], [false, true])
    func theReachabilityNoteAgreesWithThePolicy(host: String, alertsWhenSilent: Bool) {
        let note = BackgroundReachabilityNote.text(
            dependsOnNetwork: !BackgroundProbePlanner.isPublicHost(host), alertsWhenSilent: alertsWhenSilent)
        let silenceCounts = BackgroundDialOutcome.timedOut.judgesServer(
            host: host, alertsWhenPrivateHostIsSilent: alertsWhenSilent)
        #expect(note.contains("does not answer counts as unreachable") == silenceCounts, "\(note)")
        #expect(note.contains("no alert appears") == !silenceCounts, "\(note)")
        for outcome in [BackgroundDialOutcome.nameNotResolved, .noRoute] {
            #expect(!outcome.judgesServer(host: host, alertsWhenPrivateHostIsSilent: alertsWhenSilent))
        }
        #expect(note.contains("cannot look up the name or has no route to it, the server counts as not checked") == silenceCounts)
        #expect(note.contains("only works on its own network or VPN") == !BackgroundProbePlanner.isPublicHost(host))
    }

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

    /// sshd closes a new connection at once while too many others are signing in; newer versions say why.
    @Test func aServerThatTurnsConnectionsAwayIsNoOutage() {
        func outcome(_ text: String, after seconds: TimeInterval) -> BackgroundDialOutcome {
            SSHGreetingPolicy.dialOutcome(closedAfter: seconds, received: Data(text.utf8))
        }
        #expect(outcome("", after: 0.1) == .closedAtOnce)
        #expect(outcome("Exceeded MaxStartups\r\n", after: 0.1) == .closedAtOnce)
        #expect(outcome("Not allowed at this time\r\n", after: 3) == .closedAtOnce)
        // A proxy that gave up on the server behind it, or something else than SSH.
        #expect(outcome("", after: 5) == .sshNotAnswering)
        #expect(outcome("220 mail ready\r\n", after: 0.1) == .sshNotAnswering)

        #expect(BackgroundDialOutcome.closedAtOnce.isReachable)
        #expect(BackgroundDialOutcome.closedAtOnce.failureMessage(serverName: "web") == nil)
        #expect(!BackgroundDialOutcome.sshNotAnswering.isReachable)
        #expect(!BackgroundDialOutcome.timedOut.isReachable)
    }

    /// Nothing was checked, so it is neither "All clear" nor the end of an outage that was already announced.
    @Test func aConnectionThatWasTurnedAwayChecksNothing() {
        let rule = HealthRule.threshold(id: UUID(), metric: .disk, warning: 80, critical: 95, enabled: true)
        let dial = BackgroundDialOutcome.closedAtOnce
        let outcome = BackgroundProbeOutcome(sshReachable: dial.isReachable)
        let evaluation = BackgroundCheckEvaluator.evaluate(
            serverDisplayName: "web", rules: [rule], plan: BackgroundProbePlanner.plan(for: [rule]), outcome: outcome,
            onHostFacts: nil)
        #expect(evaluation.findings.isEmpty)
        #expect(evaluation.skippedRuleIDs == [rule.id])

        let down = BackgroundReachabilityRule.finding(serverDisplayName: "web")
        let firing = [down.id: FiringAlert(ruleID: down.ruleID, title: down.title, severity: down.severity)]
        let skipped = evaluation.skippedRuleIDs.union(dial.unjudgedRuleIDs)
        let decision = AlertDeliveryPolicy.decide(
            findings: [], previouslyFiring: firing, overrides: [:], skippedRuleIDs: skipped)
        #expect(decision.recovered.isEmpty)
        #expect(decision.newFiring == firing)
        let row = HealthWidgetRow.make(
            serverID: UUID(), checkedAt: .now, outcome: outcome, findings: [], skippedRuleIDs: skipped,
            firing: decision.newFiring)
        #expect(row.status == .clear && row.partial)
        #expect(row.notRechecked == .critical)
        #expect(BackgroundDialOutcome.connected.unjudgedRuleIDs.isEmpty)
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

    @Test(arguments: [BackgroundSignInOutcome.credentialRejected, .signInNotAnswered, .hostKeyChanged])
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

    /// What the connection shows of a sign-in when it ends or its time runs out.
    @Test func aCredentialThatWentOutWithoutAnAnswerIsNotUnknown() {
        func outcome(offered: Bool, accepted: Bool = false, refused: Bool = false, late: Bool) -> BackgroundSignInOutcome {
            .ofCredential(offered: offered, accepted: accepted, refused: refused, ranOutOfTime: late)
        }
        #expect(outcome(offered: false, late: true) == .notKnown)
        #expect(outcome(offered: false, late: false) == .notKnown)
        #expect(outcome(offered: true, late: true) == .signInNotAnswered)
        #expect(outcome(offered: true, late: false) == .signInCutOff)
        #expect(outcome(offered: true, refused: true, late: false) == .credentialRejected)
        // The command after the sign-in was slow or failed: the credential is fine.
        #expect(outcome(offered: true, accepted: true, late: true) == .accepted)
    }

    /// Offered once: an answer, or the lack of one until the limit, stops the later checks at the first time.
    @Test(arguments: [BackgroundSignInOutcome.credentialRejected, .signInNotAnswered])
    func aRefusalOrSilencePausesAtOnce(outcome: BackgroundSignInOutcome) {
        let kept = BackgroundSignInProblem.after(outcome, marker: "a", host: "web.example.com", previous: nil)
        #expect(kept?.standingOutcome(for: "a") == outcome)
        #expect(kept?.standingOutcome(for: "b") == nil)
        #expect(BackgroundSignInProblem.after(.accepted, marker: "a", host: "web.example.com", previous: kept) == nil)
        #expect(BackgroundSignInProblem.after(.notKnown, marker: "a", host: "web.example.com", previous: kept) == kept)
    }

    /// The phone left the Wi-Fi during the sign-in, or sshd restarted: one such end stops nothing and alerts nobody.
    @Test func aLostConnectionPausesOnlyTheSecondTimeInARow() throws {
        func after(
            _ outcome: BackgroundSignInOutcome, _ marker: String = "a", previous: BackgroundSignInProblem?
        ) -> BackgroundSignInProblem? {
            .after(outcome, marker: marker, host: "web.example.com", previous: previous)
        }
        let once = try #require(after(.signInCutOff, previous: nil))
        #expect(once.pausedFor == nil)
        #expect(once.standingOutcome(for: "a") == nil)
        #expect(decide(once.outcome).notify.isEmpty)
        // A locked phone in between says nothing.
        let twice = after(.signInCutOff, previous: after(.notKnown, previous: once))
        #expect(twice?.standingOutcome(for: "a") == .signInNotAnswered)

        let worked = after(.signInCutOff, previous: after(.accepted, previous: once))
        #expect(worked?.pausedFor == nil)
        let otherCredential = after(.signInCutOff, "b", previous: once)
        #expect(otherCredential?.pausedFor == nil)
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

    /// Without a sign-in, web and port rules can all pass, and that says nothing about a refused password. The row
    /// may only read as all clear once a sign-in worked again.
    @Test func anUnconfirmedSignInWarningIsNotAllClear() {
        let firing = decide(.credentialRejected).newFiring
        #expect(!firing.isEmpty)
        func row(_ signIn: BackgroundSignInOutcome) -> HealthWidgetRow {
            HealthWidgetRow.make(
                serverID: UUID(), checkedAt: now, outcome: BackgroundProbeOutcome(sshReachable: true),
                findings: [], skippedRuleIDs: [], firing: firing, signIn: signIn)
        }
        func summary(_ row: HealthWidgetRow) -> HealthWidgetSummary {
            HealthWidgetSummary(
                snapshot: HealthWidgetSnapshot(access: .unknown, rows: [row], expectedServerCount: 1), now: now)
        }

        let externalOnly = row(.notKnown)
        #expect(externalOnly.status == .clear)
        #expect(externalOnly.partial)
        #expect(summary(externalOnly).display == .attention(.clear))
        #expect(summary(externalOnly).worstUnconfirmedStatus == .warning)

        // A row that an earlier version wrote carries the fault without the mark.
        var stored = externalOnly
        stored.partial = false
        #expect(summary(stored).display == .attention(.clear))

        let signedIn = row(.accepted)
        #expect(!signedIn.partial)
        #expect(summary(signedIn).display == .allClear)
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
        #expect(note(earlier, .signInNotAnswered).contains("did not answer the saved sign-in: connect"))
        #expect(note(earlier, .signInCutOff).contains("the next check tries again"))
    }

    @Test func stateWithSignInProblemsRoundTripsAndCanBeForgotten() throws {
        let server = UUID()
        var state = BackgroundAlertState()
        state.rulesCheckedAt[server] = now
        state.signInProblems[server] = BackgroundSignInProblem(outcome: .credentialRejected, pausedFor: "a")
        state.unannounced[server] = ["f": FiringAlert(ruleID: UUID(), title: "Disk", severity: .critical)]
        let back = try JSONDecoder().decode(BackgroundAlertState.self, from: JSONEncoder().encode(state))
        #expect(back == state)
        // The Fleet Board relies on the refusal too, so it outlives the alerts. Only the server takes it along.
        state.forgetAlerts(of: server)
        #expect(state.signInProblems == back.signInProblems)
        state.signInProblems = [:]
        #expect(state == BackgroundAlertState())
        var deleted = back
        deleted.forget(server)
        #expect(deleted == BackgroundAlertState())
    }

    /// Two saves in a row end in the Keychain slot of the refused password, so the marker alone would match again.
    @Test func anotherCredentialEndsARefusalButNotAChangedHostKey() {
        let server = UUID()
        func left(_ outcome: BackgroundSignInOutcome, addressChanged: Bool) -> BackgroundSignInOutcome? {
            var state = BackgroundAlertState()
            state.signInProblems[server] = BackgroundSignInProblem(outcome: outcome, pausedFor: "a")
            state.signInChanged(for: server, addressChanged: addressChanged)
            return state.signInProblems[server]?.standingOutcome(for: "a")
        }
        #expect(left(.credentialRejected, addressChanged: false) == nil)
        #expect(left(.signInNotAnswered, addressChanged: false) == nil)
        #expect(left(.signInCutOff, addressChanged: false) == nil)
        #expect(left(.hostKeyChanged, addressChanged: false) == .hostKeyChanged)
        #expect(left(.hostKeyChanged, addressChanged: true) == nil)
    }
}

/// A fault that iOS did not announce: notifications are off, the post failed or the run ended first.
struct UnannouncedFaultTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let disk = HealthFinding(ruleID: UUID(), title: "DISK threshold", message: "m", severity: .critical)

    private func decide(
        _ findings: [HealthFinding], firing: [String: FiringAlert] = [:], unannounced: [String: FiringAlert],
        overrides: [UUID: AlertLocalOverrideState] = [:], skipped: Set<UUID> = []
    ) -> BackgroundAlertDecision {
        AlertDeliveryPolicy.decide(
            findings: findings, previouslyFiring: firing, overrides: overrides, skippedRuleIDs: skipped,
            unannounced: unannounced, now: now)
    }

    @Test func itStaysNewUntilItIsPosted() {
        let first = decide([disk], unannounced: [:])
        #expect(first.newUnannounced.map(\.value.title) == ["DISK threshold"])
        let second = decide([disk], unannounced: first.newUnannounced)
        #expect(second.notify == [disk])
        #expect(second.newUnannounced == first.newUnannounced)
        // Once posted it is in the firing state, and an ongoing fault is not news.
        let posted = decide([disk], firing: second.newFiring, unannounced: [:])
        #expect(posted.notify.isEmpty)
        #expect(posted.newUnannounced.isEmpty)
    }

    /// Nobody was told about it, so nobody is told that it is over.
    @Test func itEndsWithoutARecovery() {
        let first = decide([disk], unannounced: [:])
        let gone = decide([], unannounced: first.newUnannounced)
        #expect(gone.recovered.isEmpty)
        #expect(gone.newUnannounced.isEmpty)
        #expect(gone.newRecentlyRecovered.isEmpty)
    }

    /// The phone is locked, or the server silent: the fault was not measured again and is still known.
    @Test func itSurvivesACheckThatCouldNotReadItsRule() {
        let first = decide([disk], unannounced: [:])
        let blind = decide([], unannounced: first.newUnannounced, skipped: [disk.ruleID])
        #expect(blind.newUnannounced == first.newUnannounced)
        #expect(blind.newFiring.isEmpty)
    }

    @Test func aSnoozeKeepsItKnown() {
        let first = decide([disk], unannounced: [:])
        let snooze = [disk.ruleID: AlertLocalOverridePolicy.snooze(current: nil, duration: 3600, now: now)]
        let snoozed = decide([disk], unannounced: first.newUnannounced, overrides: snooze)
        #expect(snoozed.notify.isEmpty)
        #expect(snoozed.newUnannounced == first.newUnannounced)
    }

    /// The warning was announced, the rise to critical was not: both are kept, and the worse one is shown.
    @Test func anEscalationThatWasNotAnnouncedKeepsTheAnnouncedAlert() {
        let server = UUID()
        var warning = FiringAlert(ruleID: disk.ruleID, title: disk.title, severity: .warning)
        warning.lastNotifiedAt = now.addingTimeInterval(-3600)
        var state = BackgroundAlertState(firing: [server: [disk.id: warning]])
        let decision = decide([disk], firing: state.firing[server] ?? [:], unannounced: [:])
        #expect(decision.notify == [disk])
        state.unannounced[server] = decision.newUnannounced
        #expect(state.knownFaults(of: server).values.map(\.severity) == [.critical])
    }

    /// The file as version 2027.1.0 wrote it: UUID keys make each dictionary a list of key, value, key, value.
    @Test func stateOfTheReleasedVersionStillDecodes() throws {
        let server = "6F1B2C3D-0000-4000-8000-000000000001", rule = "6F1B2C3D-0000-4000-8000-000000000002"
        let json = """
            {"firing":["\(server)",{"\(rule)|CPU threshold":{"ruleID":"\(rule)","title":"CPU threshold",\
            "severity":"critical","notifiedSeverity":"critical","lastNotifiedAt":800000000}}],\
            "overrides":["\(server)",["\(rule)",{"snoozedUntil":800003600}]],\
            "lastCheckedAt":["\(server)",800000000],"lastRunAt":800000000,"recentlyRecovered":[]}
            """
        let state = try JSONDecoder().decode(BackgroundAlertState.self, from: Data(json.utf8))
        let id = try #require(UUID(uuidString: server))
        #expect(state.firing[id]?.count == 1)
        #expect(state.overrides[id]?.count == 1)
        #expect(state.lastCheckedAt[id] == now)
        #expect(state.unannounced.isEmpty && state.signInProblems.isEmpty && state.rulesCheckedAt.isEmpty)
    }
}

/// Alerts of rules that are no longer in force end without a note; those of the fixed rules still recover.
struct RulesInForceTests {
    @Test func onlyAnAlertOfARuleInForceIsAnnouncedAsResolved() throws {
        let disk = HealthRule.threshold(id: UUID(), metric: .disk, warning: 80, critical: 95, enabled: true)
        let signIn = try #require(
            BackgroundSignInRule.finding(for: .credentialRejected, serverDisplayName: "web", host: "web.example.com"))
        let hostKey = try #require(
            BackgroundSignInRule.finding(for: .hostKeyChanged, serverDisplayName: "web", host: "web.example.com"))
        let known = [
            HealthFinding(ruleID: disk.id, title: "DISK threshold", message: "m", severity: .critical),
            BackgroundReachabilityRule.finding(serverDisplayName: "web"), signIn, hostKey,
        ]
        // Version 2027.1.0 gave the default rules new IDs at every load.
        let orphan = HealthFinding(ruleID: UUID(), title: "CPU threshold", message: "m", severity: .critical)
        let firing = Dictionary(uniqueKeysWithValues: (known + [orphan]).map {
            ($0.id, FiringAlert(ruleID: $0.ruleID, title: $0.title, severity: $0.severity))
        })
        let decision = AlertDeliveryPolicy.decide(
            findings: [], previouslyFiring: firing, overrides: [:],
            configuredRuleIDs: AlertDeliveryPolicy.ruleIDsInForce([disk]))
        #expect(decision.recovered.count == 5)
        #expect(decision.silentRecoveryIDs == [orphan.id])
    }

    @Test func onlyANewOrChangedRuleNeedsACheck() {
        let disk = HealthRule.threshold(id: UUID(), metric: .disk, warning: 80, critical: 95, enabled: true)
        let port = HealthRule.portClosed(id: UUID(), port: 443, severity: .warning, enabled: true)
        #expect(HealthRuleChange.needsCheck(from: [disk], to: [disk, port]))
        #expect(HealthRuleChange.needsCheck(from: [disk, port.settingEnabled(false)], to: [disk, port]))
        #expect(HealthRuleChange.needsCheck(
            from: [disk], to: [.threshold(id: disk.id, metric: .disk, warning: 70, critical: 95, enabled: true)]))
        #expect(!HealthRuleChange.needsCheck(from: [disk, port], to: [port]))
        #expect(!HealthRuleChange.needsCheck(from: [disk, port], to: [disk, port.settingEnabled(false)]))
    }

    /// Without a rule only the connection is checked, so the last full check no longer answers for the server.
    @Test func losingTheLastEnabledRuleNeedsACheck() {
        let disk = HealthRule.threshold(id: UUID(), metric: .disk, warning: 80, critical: 95, enabled: true)
        let off = disk.settingEnabled(false)
        let otherOff = HealthRule.portClosed(id: UUID(), port: 443, severity: .warning, enabled: false)
        #expect(HealthRuleChange.needsCheck(from: [disk], to: []))
        #expect(HealthRuleChange.needsCheck(from: [disk], to: [off]))
        #expect(HealthRuleChange.needsCheck(from: [disk, otherOff], to: [otherOff]))
        #expect(!HealthRuleChange.needsCheck(from: [], to: []))
        #expect(!HealthRuleChange.needsCheck(from: [off], to: []))
        #expect(!HealthRuleChange.needsCheck(from: [off, otherOff], to: [otherOff]))
    }

    /// The fault of a removed rule leaves quietly: nobody looked, so nothing may call it resolved.
    @Test func losingTheLastEnabledRuleInventsNoRecovery() {
        let disk = HealthRule.threshold(id: UUID(), metric: .disk, warning: 80, critical: 95, enabled: true)
        let firing = ["disk": FiringAlert(ruleID: disk.id, title: "Disk", severity: .warning)]
        for left in [[], [disk.settingEnabled(false)]] {
            let outdated = HealthRuleChange.outdatedFindingIDs(firing: firing, from: [disk], to: left)
            #expect(outdated == ["disk"])
            let decision = AlertDeliveryPolicy.decide(
                findings: [], previouslyFiring: firing.filter { !outdated.contains($0.key) }, overrides: [:],
                configuredRuleIDs: AlertDeliveryPolicy.ruleIDsInForce(left.filter(\.enabled)))
            #expect(decision.recovered.isEmpty)
        }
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
