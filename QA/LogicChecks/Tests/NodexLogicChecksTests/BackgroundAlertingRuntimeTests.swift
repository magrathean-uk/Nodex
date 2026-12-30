import Foundation
import Testing

/// Real-code checks for the background-alerting state, delivery and probe fixes
/// (issue #26 items 17 to 20, D79, D81). The store and probe sources are compiled
/// and run by `SourceHarness`; the delivery loop is `BackgroundAlertStore.deliver`,
/// driven here with recording stand-ins for the notification centre only.
struct BackgroundAlertingRuntimeTests {
    private static let storeFiles = [
        "Nodex/App/BackgroundAlertStore.swift",
        "Nodex/App/NodexSystemSurfaceStore.swift",
    ]

    /// Runs `body` against the real store with its own UserDefaults suite (removed
    /// when the program ends), so parallel harness programs never share a domain.
    /// `cycle` is one wake cycle for one server: the real policy decides from the
    /// persisted state, the real `deliver` posts and persists.
    private func runStore(_ body: String) throws -> String {
        let program = """
            import Foundation
            import NodexCore
            let suiteName = "nodex.harness.\\(UUID().uuidString)"
            BackgroundAlertStore.defaults = UserDefaults(suiteName: suiteName)!
            defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
            func finding(_ rule: UUID, _ title: String, _ severity: HealthRuleSeverity = .critical) -> HealthFinding {
                HealthFinding(ruleID: rule, title: title, message: "m", severity: severity)
            }
            struct Outcome { var posted: [String] = [], cleared: [String] = [], recovered: [String] = [] }
            @MainActor func cycle(
                _ server: UUID, _ findings: [HealthFinding], cancelAfterFirst: Bool = false,
                refusesPosts: Bool = false, skipped: Set<UUID> = [],
                afterDecision: () -> Void = {}, duringPost: @MainActor (HealthFinding) -> Void = { _ in }
            ) async -> Outcome {
                let (stamp, state) = BackgroundAlertStore.beginEvaluation()
                let seen = state.overrides[server] ?? [:]
                let decision = AlertDeliveryPolicy.decide(
                    findings: findings, previouslyFiring: state.firing[server] ?? [:], overrides: seen,
                    skippedRuleIDs: skipped, recentlyRecovered: state.recentlyRecovered[server] ?? [:],
                    unannounced: state.unannounced[server] ?? [:], now: Date())
                afterDecision()
                var outcome = Outcome()
                var cancelled = false
                await BackgroundAlertStore.deliver(
                    serverID: server, decision: decision, seenOverrides: seen, notifyRecoveries: true,
                    allRulesChecked: skipped.isEmpty, isCancelled: { cancelled }, stamp: stamp,
                    post: { f in
                        if refusesPosts { return false }
                        outcome.posted.append(f.title)
                        duringPost(f)
                        if cancelAfterFirst { cancelled = true }
                        return true
                    },
                    clearDelivered: { outcome.cleared += $0 },
                    postRecovery: { a in
                        outcome.recovered.append(a.title)
                        if cancelAfterFirst { cancelled = true }
                    })
                return outcome
            }
            /// The real foreground catch-up (no posting); returns the finding IDs whose delivered
            /// notification it cleared.
            @discardableResult func foreground(
                _ server: UUID, _ findings: [HealthFinding], rules: [HealthRule] = [], hasServiceListing: Bool = true
            ) -> [String] {
                var cleared: [String] = []
                BackgroundAlertStore.reconcileForeground(
                    serverID: server, rules: rules, findings: findings, hasServiceListing: hasServiceListing,
                    clearDelivered: { cleared += $0 })
                return cleared
            }
            func firingTitles(_ server: UUID) -> [String] {
                (BackgroundAlertStore.loadState().firing[server] ?? [:]).values.map { $0.title }.sorted()
            }
            func unannouncedTitles(_ server: UUID) -> [String] {
                (BackgroundAlertStore.loadState().unannounced[server] ?? [:]).values.map { $0.title }.sorted()
            }
            \(body)
            """
        return try SourceHarness.run(sourceFiles: Self.storeFiles, program: program, linkNodexCore: true)
    }

    /// 18: the check loaded a state with an expired snooze on rule A, decided, and
    /// before it saved the user snoozed A again and acknowledged B. The check's save
    /// applies firing and last evaluation, and must not undo either tap.
    @Test func snoozeWrittenBetweenLoadAndSaveSurvivesTheChecksSave() throws {
        let output = try runStore("""
            let server = UUID(), ruleA = UUID(), ruleB = UUID(), ruleC = UUID()
            BackgroundAlertStore.setEnabled(true, serverID: server)
            let expired = AlertLocalOverrideState(snoozedUntil: Date(timeIntervalSinceNow: -60))
            BackgroundAlertStore.update { $0.overrides[server] = [ruleA: expired, ruleC: expired] }

            let seen = BackgroundAlertStore.loadState().overrides[server] ?? [:]
            let decision = AlertDeliveryPolicy.decide(
                findings: [], previouslyFiring: [:], overrides: seen, now: Date())
            // The tap lands while the check is still working.
            MainActor.assumeIsolated {
                BackgroundAlertStore.snoozeRule(serverID: server, ruleID: ruleA, duration: 3600)
                BackgroundAlertStore.acknowledgeRule(serverID: server, ruleID: ruleB)
            }
            BackgroundAlertStore.applyEvaluation(
                serverID: server, decision: decision, seenOverrides: seen, checkedAt: Date())

            let state = BackgroundAlertStore.loadState()
            let o = state.overrides[server] ?? [:]
            print("snoozeA", (o[ruleA]?.snoozedUntil ?? .distantPast) > Date())
            print("ackB", o[ruleB]?.acknowledgedAt != nil)
            print("prunedC", o[ruleC] == nil)
            print("checked", state.lastCheckedAt[server] != nil)
            """)
        #expect(output.contains("snoozeA true"), "\(output)")
        #expect(output.contains("ackB true"), "\(output)")
        #expect(output.contains("prunedC true"), "\(output)")
        #expect(output.contains("checked true"), "\(output)")
    }

    /// Changing the rules drops the alerts they no longer raise, so the next check posts no "Resolved" for a
    /// fault that nobody measured again. The other alerts of the server stay as they were.
    @Test func ruleChangeClearsItsAlertsWithoutARecoveryNote() throws {
        let output = try runStore("""
            let server = UUID(), named = UUID(), disk = UUID()
            BackgroundAlertStore.setEnabled(true, serverID: server)
            let old: [HealthRule] = [
                .serviceFailed(id: named, serviceName: "nginx.service", severity: .critical, enabled: true),
                .threshold(id: disk, metric: .disk, warning: 80, critical: 95, enabled: true),
            ]
            let full = finding(disk, "DISK threshold")
            _ = await cycle(server, [finding(named, "Service failed: nginx.service"), full])
            BackgroundAlertStore.snoozeRule(serverID: server, ruleID: named, duration: 3600)
            let cleared = BackgroundAlertStore.rulesChanged(serverID: server, from: old, to: [old[1]])
            print("cleared", cleared.count, "left", firingTitles(server))
            print("snooze", BackgroundAlertStore.loadState().overrides[server]?[named] == nil)
            let next = await cycle(server, [full])
            print("next", next.posted, next.recovered)
            """)
        #expect(output.contains("cleared 1 left [\"DISK threshold\"]"), "\(output)")
        #expect(output.contains("snooze true"), "\(output)")
        #expect(output.contains("next [] []"), "\(output)")
    }

    @Test func concurrentUpdatesAreSerialised() throws {
        let output = try runStore("""
            let server = UUID()
            let rules = (0..<60).map { _ in UUID() }
            DispatchQueue.concurrentPerform(iterations: rules.count) { i in
                BackgroundAlertStore.update {
                    $0.overrides[server, default: [:]][rules[i]] = AlertLocalOverrideState(snoozedUntil: .distantFuture)
                }
            }
            print("count", BackgroundAlertStore.loadState().overrides[server]?.count ?? 0)
            """)
        #expect(output.contains("count 60"), "\(output)")
    }

    /// Saving announces the change before it returns, and SwiftUI may wait for the main thread to answer. A Snooze or
    /// Acknowledge on a notification arrives on another thread, so its write must not hold the state lock there while
    /// the main thread asks for it. The observer stands in for SwiftUI; without the repair it gives up waiting.
    @Test func aTapOnANotificationDoesNotBlockTheMainThread() throws {
        let output = try runStore("""
            let server = UUID(), rule = UUID()
            nonisolated(unsafe) var answers: [Bool] = []
            let observer = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: BackgroundAlertStore.defaults, queue: nil
            ) { _ in
                if Thread.isMainThread { return answers.append(true) }
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async {
                    _ = BackgroundAlertStore.beginEvaluation()
                    done.signal()
                }
                answers.append(done.wait(timeout: .now() + 5) == .success)
            }
            await Task.detached {
                await BackgroundAlertStore.snoozeRule(serverID: server, ruleID: rule, duration: 3600)
                await BackgroundAlertStore.acknowledgeRule(serverID: server, ruleID: rule)
            }.value
            NotificationCenter.default.removeObserver(observer)
            print("answers", answers)
            """)
        #expect(output.contains("answers [true, true]"), "\(output)")
    }

    /// 1: two findings are ready and the task is cancelled after the first post.
    /// Only the posted one is firing, so the next cycle posts the second.
    @Test func cancelAfterTheFirstOfTwoPostsLeavesTheSecondForTheNextCycle() throws {
        let output = try runStore("""
            let server = UUID(), a = UUID(), b = UUID()
            BackgroundAlertStore.setEnabled(true, serverID: server)
            let findings = [finding(a, "A"), finding(b, "B")]
            let first = await cycle(server, findings, cancelAfterFirst: true)
            print("first", first.posted, firingTitles(server))
            let second = await cycle(server, findings)
            print("second", second.posted, firingTitles(server))
            """)
        #expect(output.contains("first [\"A\"] [\"A\"]"), "\(output)")
        #expect(output.contains("second [\"B\"] [\"A\", \"B\"]"), "\(output)")
    }

    /// iOS shows nothing once the user has turned notifications off. A fault found then is known but not counted
    /// as announced, so it is posted as soon as notifications are allowed again. When it ends first, nobody is
    /// told that it recovered.
    @Test func aRefusedPostIsMadeAgainByTheNextCycle() throws {
        let output = try runStore("""
            let server = UUID(), a = UUID(), b = UUID()
            BackgroundAlertStore.setEnabled(true, serverID: server)
            let refused = await cycle(server, [finding(a, "A")], refusesPosts: true)
            print("refused", refused.posted, firingTitles(server), unannouncedTitles(server))
            _ = await cycle(server, [], skipped: [a])
            foreground(server, [finding(a, "A")])
            print("still", firingTitles(server), unannouncedTitles(server))
            let allowed = await cycle(server, [finding(a, "A")])
            print("allowed", allowed.posted, firingTitles(server), unannouncedTitles(server))
            _ = await cycle(server, [finding(a, "A"), finding(b, "B")], refusesPosts: true)
            let gone = await cycle(server, [finding(a, "A")])
            print("gone", gone.recovered, unannouncedTitles(server))
            """)
        #expect(output.contains("refused [] [] [\"A\"]"), "\(output)")
        #expect(output.contains("still [] [\"A\"]"), "\(output)")
        #expect(output.contains("allowed [\"A\"] [\"A\"] []"), "\(output)")
        #expect(output.contains("gone [] []"), "\(output)")
    }

    /// A rule is deleted while the first of two alerts is being posted: the old rules raise nothing any more. A
    /// rule that is added makes the finished check an incomplete one.
    @Test func rulesThatChangeDuringTheDeliveryRaiseNothingMore() throws {
        let output = try runStore("""
            let server = UUID(), disk = UUID(), named = UUID(), port = UUID()
            BackgroundAlertStore.setEnabled(true, serverID: server)
            let diskRule = HealthRule.threshold(id: disk, metric: .disk, warning: 80, critical: 95, enabled: true)
            let old = [diskRule, .serviceFailed(id: named, serviceName: "nginx.service", severity: .warning, enabled: true)]
            let run = await cycle(
                server, [finding(disk, "DISK threshold"), finding(named, "Service failed: nginx.service", .warning)],
                duringPost: { _ in _ = BackgroundAlertStore.rulesChanged(serverID: server, from: old, to: [diskRule]) })
            print("posted", run.posted, firingTitles(server), unannouncedTitles(server))
            func isComplete() -> Bool { BackgroundAlertStore.loadState().rulesCheckedAt[server] != nil }
            print("removed", isComplete())
            let added = [diskRule, HealthRule.portClosed(id: port, port: 443, severity: .warning, enabled: true)]
            _ = BackgroundAlertStore.rulesChanged(serverID: server, from: [diskRule], to: added)
            print("added", isComplete(), BackgroundAlertStore.loadState().lastCheckedAt[server] != nil)
            """)
        #expect(output.contains("posted [\"DISK threshold\"] [\"DISK threshold\"] []"), "\(output)")
        #expect(output.contains("removed true"), "\(output)")
        #expect(output.contains("added false true"), "\(output)")
    }

    /// A service recovered, and while an alert about the disk is being posted, before the recovery is announced,
    /// something changes. A rule that is gone or edited announces no recovery and clears nothing; a change to
    /// another rule, or a foreground check that still sees the fault, leaves the recovery as it was (D85, D141).
    @Test func aRuleThatChangesDuringTheDeliveryAnnouncesNoRecovery() throws {
        let output = try runStore("""
            let disk = UUID(), named = UUID()
            let diskRule = HealthRule.threshold(id: disk, metric: .disk, warning: 80, critical: 95, enabled: true)
            func service(_ name: String) -> HealthRule {
                .serviceFailed(id: named, serviceName: name, severity: .critical, enabled: true)
            }
            let old = [diskRule, service("nginx.service")]
            let fault = finding(named, "Service failed: nginx.service")
            @MainActor func run(_ label: String, _ change: (UUID) -> Void) async {
                let server = UUID()
                BackgroundAlertStore.setEnabled(true, serverID: server)
                _ = await cycle(server, [fault])
                let next = await cycle(server, [finding(disk, "DISK threshold")], duringPost: { _ in change(server) })
                print(label, next.posted.count, next.cleared == [fault.id], next.recovered, firingTitles(server))
            }
            func save(_ rules: [HealthRule]) -> (UUID) -> Void {
                { _ = BackgroundAlertStore.rulesChanged(serverID: $0, from: old, to: rules) }
            }
            await run("nothing", { _ in })
            await run("removed", save([diskRule]))
            await run("edited", save([diskRule, service("caddy.service")]))
            await run("unrelated", save(old + [.portClosed(id: UUID(), port: 443, severity: .warning, enabled: true)]))
            await run("still failing", { foreground($0, [fault]) })
            await run("switched off", { BackgroundAlertStore.setEnabled(false, serverID: $0) })
            """)
        let announced = "1 true [\"Service failed: nginx.service\"] [\"DISK threshold\"]"
        #expect(output.contains("nothing \(announced)"), "\(output)")
        #expect(output.contains("removed 1 false [] [\"DISK threshold\"]"), "\(output)")
        #expect(output.contains("edited 1 false [] [\"DISK threshold\"]"), "\(output)")
        #expect(output.contains("unrelated \(announced)"), "\(output)")
        #expect(output.contains("still failing \(announced)"), "\(output)")
        #expect(output.contains("switched off 1 true [] []"), "\(output)")
    }

    /// A check that could not read the rules moves only the connection's time, not the rules'.
    @Test func onlyACheckOfEveryRuleMovesTheRulesTime() throws {
        let output = try runStore("""
            let server = UUID(), rule = UUID()
            BackgroundAlertStore.setEnabled(true, serverID: server)
            _ = await cycle(server, [], skipped: [rule])
            let blind = BackgroundAlertStore.loadState()
            print("blind", blind.lastCheckedAt[server] != nil, blind.rulesCheckedAt[server] == nil)
            _ = await cycle(server, [])
            let full = BackgroundAlertStore.loadState()
            print("full", full.rulesCheckedAt[server] == full.lastCheckedAt[server], full.rulesCheckedAt[server] != nil)
            """)
        #expect(output.contains("blind true true"), "\(output)")
        #expect(output.contains("full true true"), "\(output)")
    }

    /// A refused sign-in is kept for later launches, stands only for the credential that was refused, and ends
    /// with the user's own connection, a new credential or the server. The Fleet Board needs it without alerts too.
    @Test func aRefusedSignInStandsUntilTheUserConnects() throws {
        let output = try runStore("""
            let server = UUID()
            func standing(_ marker: String) -> String {
                BackgroundAlertStore.loadState().signInProblems[server]?.standingOutcome(for: marker)?.rawValue ?? "none"
            }
            @discardableResult
            func record(_ outcome: BackgroundSignInOutcome, _ marker: String = "old") -> BackgroundSignInProblem? {
                BackgroundAlertStore.recordSignIn(outcome, marker: marker, host: "a.example", serverID: server)
            }
            BackgroundAlertStore.setEnabled(true, serverID: server)
            print("recorded", record(.credentialRejected)?.pausedFor ?? "none", record(.notKnown) == nil)
            print("standing", standing("old"), standing("new"))
            let rejected = BackgroundSignInRule.finding(
                for: .credentialRejected, serverDisplayName: "alpha", host: "a.example")!
            let first = await cycle(server, [rejected])
            let second = await cycle(server, [rejected])
            print("posted", first.posted, second.posted)
            print("cleared", BackgroundAlertStore.signInWorked(serverID: server) == [rejected.id])
            print("after", standing("old"), firingTitles(server))
            print("cut off", record(.signInCutOff)?.pausedFor ?? "none", record(.signInCutOff)?.pausedFor ?? "none")
            print("accepted", record(.accepted) == nil, standing("old"))
            record(.hostKeyNotTrusted)
            print("untrusted", standing("old"), BackgroundAlertStore.loadState().signInProblems[server] != nil)
            BackgroundAlertStore.setEnabled(false, serverID: server)
            record(.credentialRejected)
            print("off", standing("old"), BackgroundAlertStore.loadConfig().serverIDs.isEmpty)
            let silent = await cycle(server, [rejected])
            print("silent", silent.posted, firingTitles(server))
            BackgroundAlertStore.setEnabled(true, serverID: server)
            BackgroundAlertStore.setEnabled(false, serverID: server)
            print("toggled", standing("old"))
            BackgroundAlertStore.signInChanged(serverID: server, addressChanged: false)
            print("changed", standing("old"))
            record(.credentialRejected)
            BackgroundAlertStore.removeServers([server])
            print("removed", BackgroundAlertStore.loadState().signInProblems.isEmpty)
            """)
        #expect(output.contains("recorded old true"), "\(output)")
        #expect(output.contains("standing credentialRejected none"), "\(output)")
        #expect(output.contains("cut off none old"), "\(output)")
        #expect(output.contains("accepted true none"), "\(output)")
        #expect(output.contains("posted [\"Sign-in rejected\"] []"), "\(output)")
        #expect(output.contains("cleared true"), "\(output)")
        #expect(output.contains("after none []"), "\(output)")
        #expect(output.contains("untrusted none true"), "\(output)")
        #expect(output.contains("off credentialRejected true"), "\(output)")
        #expect(output.contains("silent [] []"), "\(output)")
        #expect(output.contains("toggled credentialRejected"), "\(output)")
        #expect(output.contains("changed none"), "\(output)")
        #expect(output.contains("removed true"), "\(output)")
    }

    /// A configuration saved before the setting for private addresses existed keeps its servers.
    @Test func anOlderConfigurationStillDecodes() throws {
        let output = try runStore("""
            let server = UUID()
            BackgroundAlertStore.defaults.set(
                Data(#"{"serverIDs":["\\#(server.uuidString)"],"notifyRecoveries":false}"#.utf8),
                forKey: BackgroundAlertStore.configKey)
            print("old", BackgroundAlertStore.isEnabled(serverID: server), BackgroundAlertStore.loadConfig().notifyRecoveries)
            print("default", BackgroundAlertStore.alertsWhenPrivateHostIsSilent(serverID: server))
            BackgroundAlertStore.setAlertsWhenPrivateHostIsSilent(true, serverID: server)
            print("on", BackgroundAlertStore.alertsWhenPrivateHostIsSilent(serverID: server))
            BackgroundAlertStore.removeServers([server])
            print("gone", BackgroundAlertStore.alertsWhenPrivateHostIsSilent(serverID: server))
            """)
        #expect(output.contains("old true false"), "\(output)")
        #expect(output.contains("default false"), "\(output)")
        #expect(output.contains("on true"), "\(output)")
        #expect(output.contains("gone false"), "\(output)")
    }

    /// The Background Checks list decodes the configuration once however many servers it names, and gives the same
    /// reports in the same order as asking for every server. The next list sees toggles and deleted servers.
    @Test func theReportListReadsTheConfigurationOnce() throws {
        let output = try runStore(#"""
            final class CountingDefaults: UserDefaults {
                var configReads = 0
                override func data(forKey defaultName: String) -> Data? {
                    if defaultName == BackgroundAlertStore.configKey { configReads += 1 }
                    return super.data(forKey: defaultName)
                }
            }
            let defaults = CountingDefaults(suiteName: suiteName)!
            BackgroundAlertStore.defaults = defaults
            let now = Date()
            var servers: [(id: UUID, name: String)] = ["d", "b", "e", "a", "c"].map { (UUID(), $0) }
            let ids = servers.map { $0.id }
            var state = BackgroundAlertState()
            for id in ids {
                state.lastCheckedAt[id] = now
                state.rulesCheckedAt[id] = now
            }
            state.firing[ids[2]] = ["x": FiringAlert(ruleID: UUID(), title: "X", severity: .critical)]
            // The first server has two rows, and the first of them counts. The last server has none.
            let rows = [(0, HealthWidgetStatus.clear), (1, .clear), (0, .critical), (2, .critical), (3, .clear)].map {
                HealthWidgetRow(serverID: ids[$0.0], checkedAt: now, status: $0.1, partial: false)
            }
            func show(_ label: String) {
                defaults.configReads = 0
                let list = BackgroundAlertStore.reports(of: servers, state: state, rows: rows, now: now)
                let reads = defaults.configReads
                let oneByOne = BackgroundCheckReport.ordered(servers.map { server in
                    .make(
                        serverID: server.id, serverName: server.name,
                        isEnabled: BackgroundAlertStore.isEnabled(serverID: server.id), state: state,
                        row: rows.first { $0.serverID == server.id }, now: now)
                })
                let text = list.map { "\($0.serverName)=\($0.status)" }.joined(separator: " ")
                print(label, "reads", reads, "same", list == oneByOne, text)
            }
            show("missing")
            let older = ids[0...2].map { "\"\($0.uuidString)\"" }.joined(separator: ",")
            defaults.set(
                Data("{\"serverIDs\":[\(older)],\"notifyRecoveries\":true}".utf8),
                forKey: BackgroundAlertStore.configKey)
            show("older")
            BackgroundAlertStore.setAlertsWhenPrivateHostIsSilent(true, serverID: ids[0])
            BackgroundAlertStore.setEnabled(true, serverID: ids[4])
            show("current")
            BackgroundAlertStore.setEnabled(false, serverID: ids[1])
            show("toggled")
            BackgroundAlertStore.removeServers([ids[2]])
            servers.remove(at: 2)
            show("deleted")
            """#)
        let lines = output.split(separator: "\n").map(String.init)
        #expect(lines == [
            "missing reads 1 same true a=off b=off c=off d=off e=off",
            "older reads 1 same true e=findings(NodexCore.HealthRuleSeverity.critical) b=clear d=clear a=off c=off",
            "current reads 1 same true e=findings(NodexCore.HealthRuleSeverity.critical) c=incomplete b=clear d=clear a=off",
            "toggled reads 1 same true e=findings(NodexCore.HealthRuleSeverity.critical) c=incomplete d=clear a=off b=off",
            "deleted reads 1 same true c=incomplete d=clear a=off b=off",
        ], "\(output)")
        let view = try stripped("Nodex/UI/Screens/Settings/Tools/BackgroundChecksView.swift")
        #expect(view.contains("BackgroundAlertStore.reports("))
        #expect(!view.contains("isEnabled(serverID:"), "the list asks for no server on its own")
    }

    /// 1, recovery half: a cancel between two recoveries leaves the second one
    /// firing, so its delivered notification is cleared on the next cycle.
    @Test func cancelBetweenRecoveriesKeepsTheUnclearedOneFiring() throws {
        let output = try runStore("""
            let server = UUID(), a = UUID(), b = UUID()
            BackgroundAlertStore.setEnabled(true, serverID: server)
            _ = await cycle(server, [finding(a, "A"), finding(b, "B")])
            let first = await cycle(server, [], cancelAfterFirst: true)
            print("first", first.cleared.count, first.recovered.count, firingTitles(server).count)
            let second = await cycle(server, [])
            print("second", second.cleared.count, second.recovered.count, firingTitles(server).count)
            """)
        #expect(output.contains("first 1 1 1"), "\(output)")
        #expect(output.contains("second 1 1 0"), "\(output)")
    }

    /// 2: alerts are switched off while the probe is suspended (after the decision,
    /// before delivery). Nothing is posted, nothing becomes firing, and the first
    /// alert after re-enabling is not suppressed. The foreground path (apply only)
    /// must not restore firing either.
    @Test func disablingDuringAProbeStopsThePostAndTheFiringState() throws {
        let output = try runStore("""
            let server = UUID(), a = UUID()
            BackgroundAlertStore.setEnabled(true, serverID: server)
            let findings = [finding(a, "A")]
            let run = await cycle(server, findings, afterDecision: {
                BackgroundAlertStore.setEnabled(false, serverID: server)
            })
            print("disabled", run.posted, firingTitles(server))

            let decision = AlertDeliveryPolicy.decide(
                findings: findings, previouslyFiring: [:], overrides: [:], now: Date())
            BackgroundAlertStore.applyEvaluation(
                serverID: server, decision: decision, seenOverrides: [:], checkedAt: nil)
            print("foreground", firingTitles(server))

            BackgroundAlertStore.setEnabled(true, serverID: server)
            let again = await cycle(server, findings)
            print("reenabled", again.posted)
            """)
        #expect(output.contains("disabled [] []"), "\(output)")
        #expect(output.contains("foreground []"), "\(output)")
        #expect(output.contains("reenabled [\"A\"]"), "\(output)")
    }

    /// 3: a stale server is pruned while the user toggled servers during the run.
    /// Only the stale ID leaves the configuration as it is now.
    @Test func stalePruningKeepsTogglesMadeDuringTheRun() throws {
        let output = try runStore("""
            let a = UUID(), b = UUID(), c = UUID()
            BackgroundAlertStore.setEnabled(true, serverID: a)
            BackgroundAlertStore.setEnabled(true, serverID: b)
            let startOfRun = BackgroundAlertStore.loadConfig()
            BackgroundAlertStore.setEnabled(false, serverID: a)
            BackgroundAlertStore.setEnabled(true, serverID: c)
            BackgroundAlertStore.removeServers([b])
            let now = BackgroundAlertStore.loadConfig().serverIDs
            print("startHadAB", Set(startOfRun.serverIDs) == [a, b])
            print("now", now == [c])
            """)
        #expect(output.contains("startHadAB true"), "\(output)")
        #expect(output.contains("now true"), "\(output)")
    }

    /// 4: while the first post is suspended the user snoozes one pending finding
    /// (an escalation of a delivered alert) and acknowledges another. Neither is
    /// posted or marked firing; the escalated one keeps its delivered severity.
    @Test func snoozeOrAcknowledgeDuringSubmissionSkipsThePendingPost() throws {
        let output = try runStore("""
            let server = UUID(), a = UUID(), disk = UUID(), e = UUID()
            BackgroundAlertStore.setEnabled(true, serverID: server)
            _ = await cycle(server, [finding(disk, "Disk", .warning)])
            let run = await cycle(
                server, [finding(a, "A"), finding(disk, "Disk", .critical), finding(e, "E", .warning)],
                duringPost: { f in
                    if f.title == "A" {
                        BackgroundAlertStore.snoozeRule(serverID: server, ruleID: disk, duration: 3600)
                        BackgroundAlertStore.acknowledgeRule(serverID: server, ruleID: e)
                    }
                })
            print("posted", run.posted)
            let firing = BackgroundAlertStore.loadState().firing[server] ?? [:]
            print("diskKept", firing.values.first { $0.title == "Disk" }?.severity == .warning)
            print("eNotFiring", firing.values.allSatisfy { $0.title != "E" })
            """)
        #expect(output.contains("posted [\"A\"]"), "\(output)")
        #expect(output.contains("diskKept true"), "\(output)")
        #expect(output.contains("eNotFiring true"), "\(output)")
    }

    /// F1d (D112): a firing service alert survives a foreground catch-up that has no service
    /// listing (empty in-memory list before the first fetch, or after a failed one): not
    /// recovered, its delivered notification not cleared. With a listing it recovers normally.
    @Test func foregroundCatchUpKeepsAFiringServiceAlertWithoutAServiceListing() throws {
        let output = try runStore("""
            let server = UUID(), rule = UUID(), other = UUID()
            BackgroundAlertStore.setEnabled(true, serverID: server)
            let service = HealthRule.serviceFailed(id: rule, serviceName: "nginx.service", severity: .critical, enabled: true)
            let disk = HealthRule.threshold(id: other, metric: .disk, warning: 80, critical: 90, enabled: true)
            _ = await cycle(server, [finding(rule, "nginx")])
            print("before", firingTitles(server))
            print("skipped", BackgroundAlertStore.foregroundSkippedRuleIDs(rules: [service, disk], hasServiceListing: false) == [rule])
            let blind = foreground(server, [], rules: [service, disk], hasServiceListing: false)
            print("blind cleared", blind, "firing", firingTitles(server))
            let read = foreground(server, [], rules: [service, disk], hasServiceListing: true)
            print("read cleared", read.count, "firing", firingTitles(server))
            """)
        #expect(output.contains("before [\"nginx\"]"), "\(output)")
        #expect(output.contains("skipped true"), "\(output)")
        #expect(output.contains("blind cleared [] firing [\"nginx\"]"), "\(output)")
        #expect(output.contains("read cleared 1 firing []"), "\(output)")
    }

    /// The app feeds the catch-up from `hasServiceListing`, set only by a successful listing.
    @Test func catchUpIsFedFromTheSuccessfulListingFlag() throws {
        let alerts = try stripped("Nodex/App/AppViewModel+BackgroundAlerts.swift")
        let reconcile = try body(of: "reconcileBackgroundAlerts(for", in: alerts)
        let args = try arguments(of: "BackgroundAlertStore.reconcileForeground(", in: reconcile)
        #expect(args.contains("hasServiceListing: hasServiceListing") && args.contains("rules: evaluated"), "\(args)")
        let services = try stripped("Nodex/App/AppViewModel+Services.swift")
        let refresh = try body(of: "refreshServices()", in: services)
        #expect(try position(of: "hasServiceListing = true", in: refresh) < (try position(of: "catch", in: refresh)))
        #expect(try position(of: "hasServiceListing = false", in: refresh) > (try position(of: "catch", in: refresh)))
        let helpers = try stripped("Nodex/App/AppViewModel+Helpers.swift")
        #expect(try body(of: "resetLiveData()", in: helpers).contains("hasServiceListing = false"))
    }

    /// D84: the background check is suspended in the post of an escalation (a warning
    /// was delivered earlier); foreground reconciliation records the rule healthy in
    /// the meantime. The post completing must not write the stale critical entry back,
    /// so the firing entry stays cleared and a recurrence alerts.
    @Test func foregroundRecoveryDuringABackgroundPostIsNotUndone() throws {
        let output = try runStore("""
            let server = UUID(), rule = UUID()
            BackgroundAlertStore.setEnabled(true, serverID: server)
            _ = await cycle(server, [finding(rule, "Disk", .warning)])
            let run = await cycle(server, [finding(rule, "Disk", .critical)], duringPost: { _ in
                foreground(server, [])
            })
            print("posted", run.posted, "firing", firingTitles(server))
            let recurrence = await cycle(server, [finding(rule, "Disk", .critical)])
            print("recurrence", recurrence.posted)
            """)
        #expect(output.contains("posted [\"Disk\"] firing []"), "\(output)")
        #expect(output.contains("recurrence [\"Disk\"]"), "\(output)")
    }

    /// Low (D84): `update` saves nothing when the body changed nothing (a disabled
    /// server's evaluation, a stale evaluation).
    @Test func updateThatChangesNothingSavesNothing() throws {
        let output = try runStore("""
            let server = UUID(), rule = UUID()
            BackgroundAlertStore.update { _ in }
            print("noState", BackgroundAlertStore.defaults.data(forKey: BackgroundAlertStore.stateKey) == nil)
            let decision = AlertDeliveryPolicy.decide(
                findings: [finding(rule, "A")], previouslyFiring: [:], overrides: [:], now: Date())
            BackgroundAlertStore.applyEvaluation(
                serverID: server, decision: decision, seenOverrides: [:], checkedAt: Date())
            print("disabledNoState", BackgroundAlertStore.defaults.data(forKey: BackgroundAlertStore.stateKey) == nil)
            """)
        #expect(output.contains("noState true"), "\(output)")
        #expect(output.contains("disabledNoState true"), "\(output)")
    }

    /// The check goes through the store's delivery and config writers; nothing
    /// saves a whole state or configuration loaded earlier. The behaviour is
    /// tested above; this source check (comment-stripped) only guards the wiring.
    @Test func healthCheckUsesTheStoreDeliveryAndPrunesOnlyStaleServers() throws {
        let raw = try SourceHarness.text("Nodex/App/AppViewModel+BackgroundAlerts.swift")
        let source = SourceScan.stripCommentsAndStrings(raw)
        #expect(source.contains("BackgroundAlertStore.deliver("))
        #expect(source.contains("BackgroundAlertStore.removeServers("))
        #expect(source.components(separatedBy: "BackgroundAlertStore.beginEvaluation()").count == 2,
                "the check stamps its evaluation; the foreground reconciliation stamps its own inside the store")
        #expect(source.contains("stamp: stamp,") && source.contains("BackgroundAlertStore.reconcileForeground("))
        #expect(!source.contains("saveState("), "callers must go through BackgroundAlertStore.update")
        #expect(!source.contains("saveConfig("), "callers must not write a configuration copy")

        let store = SourceScan.stripCommentsAndStrings(
            try SourceHarness.text("Nodex/App/BackgroundAlertStore.swift"))
        let foreground = try body(of: "reconcileForeground(", in: store)
        #expect(foreground.contains("beginEvaluation()") && foreground.contains("checkedAt: nil, stamp: stamp"))
        #expect(store.contains("private static func saveState("))
        #expect(store.contains("private static func saveConfig("))
    }

    // MARK: - F3 widget cache publishing

    /// The text of `func name` (signature to closing brace) in comment- and string-stripped source.
    private func body(of name: String, in source: String) throws -> String {
        let start = try #require(source.range(of: "func \(name)"), "no func \(name)")
        let braces = try #require(SourceScan.braces(in: source.unicodeScalars, from: start.upperBound), "func \(name) is unbalanced")
        return String(source[start.lowerBound...braces.upperBound])
    }

    /// The text between the parentheses of the first call of `needle` (which ends in "("), balanced.
    private func arguments(of needle: String, in text: String) throws -> String {
        let start = try #require(text.range(of: needle), "missing \(needle)")
        var depth = 1
        var index = start.upperBound
        while index < text.endIndex {
            if text[index] == "(" { depth += 1 }
            if text[index] == ")" { depth -= 1; if depth == 0 { break } }
            index = text.index(after: index)
        }
        return String(text[start.upperBound..<index])
    }

    private func position(of needle: String, in text: String) throws -> Int {
        let range = try #require(text.range(of: needle), "missing \(needle)")
        return text.distance(from: text.startIndex, to: range.lowerBound)
    }

    private func stripped(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(
            try SourceHarness.text(path))
    }

    /// `AppViewModel` cannot be compiled by the harness, so the wiring is checked in comment-stripped
    /// source order: the row is built from the completed evaluation and published before delivery can
    /// suspend; a cancelled or budget-skipped server never reaches it. Both the row and the alerts follow a
    /// check of the opt-in and the endpoint.
    @Test func completedCheckPublishesItsRowBeforeDeliveryAndOnlyWhileCurrent() throws {
        let source = try stripped("Nodex/App/AppViewModel+BackgroundAlerts.swift")
        let complete = try body(of: "completeCheck(", in: source)
        let evaluate = try position(of: "BackgroundCheckEvaluator.evaluate(", in: complete)
        let publish = try position(of: "HealthWidgetCacheWriter.shared.upsert(", in: complete)
        let deliver = try position(of: "BackgroundAlertStore.deliver(", in: complete)
        #expect(source.components(separatedBy: "HealthWidgetCacheWriter.shared.upsert(").count == 2, "one publish call")
        #expect(evaluate < publish && publish < deliver, "publish sits between evaluation and delivery")
        // Lost in a merge once: without the rules in force a rule that is gone reads as resolved.
        let decideArgs = try arguments(of: "AlertDeliveryPolicy.decide(", in: complete)
        #expect(decideArgs.contains("configuredRuleIDs: AlertDeliveryPolicy.ruleIDsInForce(target.rules)"), "\(decideArgs)")
        #expect(decideArgs.contains("unannounced: seenState.unannounced[serverID]"), "\(decideArgs)")
        // Rules that changed meanwhile judge nothing, but a refused sign-in is kept all the same.
        let currentRules = "hasCurrentRules(target) else { return }"
        #expect(try position(of: "applySignIn(reading, to: host)", in: complete) < position(of: currentRules, in: complete))
        #expect(try position(of: currentRules, in: complete) < evaluate)
        let current = "guard !Task.isCancelled, isStillChecked("
        #expect(try position(of: current, in: complete) < evaluate, "a cancelled or outdated check publishes nothing")
        let afterPublish = String(complete[complete.index(complete.startIndex, offsetBy: publish)...])
        #expect(try position(of: current, in: afterPublish) < position(of: "BackgroundAlertStore.deliver(", in: afterPublish),
                "nor does it alert when the server changed while the row was written")
        #expect(try position(of: currentRules, in: afterPublish) < position(of: "BackgroundAlertStore.deliver(", in: afterPublish))
        // The widget row's coverage comes from THIS evaluation, in the publish call itself: the
        // notification decision above also names skippedRuleIDs, so a whole-run search proves nothing.
        let makeArgs = try arguments(of: "row: HealthWidgetRow.make(", in: complete)
        #expect(makeArgs.contains("findings: evaluation.findings"), "\(makeArgs)")
        #expect(makeArgs.contains("skippedRuleIDs: evaluation.skippedRuleIDs"), "\(makeArgs)")
        #expect(makeArgs.contains("checkedAt: target.startedAt") && makeArgs.contains("outcome: outcome"), "\(makeArgs)")
        #expect(makeArgs.contains("hasEnabledRules: !target.rules.isEmpty"), "\(makeArgs)")

        let check = try body(of: "isStillChecked(", in: source)
        #expect(check.contains("BackgroundAlertStore.isEnabled(serverID:") && check.contains("&& isUnchanged(host)"))
        try expectOnlyTheSameAddressAndSignInToBeUnchanged()
    }

    /// Stand-ins for a saved server, as far as the comparisons of an edit read it.
    private static let savedServer = #"""
        import Foundation
        enum AuthMethod: Equatable { case password(keychainID: String), keyData(keychainID: String) }
        struct HostConfig: Equatable {
            var id = UUID()
            var hostname = "a.example"
            var port = 22
            var username = "caf\u{E9}"
            var authMethod = AuthMethod.password(keychainID: "first")
            var publicIPEnabled = false
        }
        /// The server, then one edit of each part of its address and sign-in. "bytes" is the same user name to
        /// Swift's string comparison and another one to SSH.
        let edits: [(String, (inout HostConfig) -> Void)] = [
            ("same", { _ in }), ("hostname", { $0.hostname = "b.example" }), ("port", { $0.port = 2222 }),
            ("username", { $0.username = "other" }), ("bytes", { $0.username = "cafe\u{301}" }),
            ("method", { $0.authMethod = .keyData(keychainID: "first") }),
        ]

        """#

    /// Runs the app's `isUnchanged` against each edit of a saved server, and against its deletion.
    private func expectOnlyTheSameAddressAndSignInToBeUnchanged() throws {
        let unchanged = try SourceHarness.declaration(
            "func isUnchanged(", in: "Nodex/App/AppViewModel+BackgroundAlerts.swift")
        let program = Self.savedServer + """
            final class AppViewModel {
                var servers: [HostConfig] = []
            }
            extension AppViewModel {
            \(unchanged)
            }
            let checked = HostConfig()
            let model = AppViewModel()
            for (label, edit) in edits {
                var current = checked
                edit(&current)
                model.servers = [current]
                print(label, model.isUnchanged(checked))
            }
            model.servers = []
            print("deleted", model.isUnchanged(checked))
            """
        let output = try SourceHarness.run(sourceFiles: [], program: program)
        #expect(output.split(whereSeparator: \.isNewline).map(String.init) == [
            "same true", "hostname false", "port false", "username false", "bytes false", "method false",
            "deleted false",
        ], "\(output)")
    }

    /// Runs the app's `didSaveServer` after each edit of a server that is not the selected one: a row goes only
    /// when the host name, the port or the bytes of the user name changed.
    private func expectAChangedEndpointToRemoveItsRow() throws {
        let identity = try SourceHarness.declaration(
            "struct SSHServerID:", in: "Nodex/Services/SSH/Client/SSHRuntimeTypes.swift")
        let saved = try SourceHarness.declaration(
            "private func didSaveServer(", in: "Nodex/App/AppViewModel+Helpers.swift")
        let program = Self.savedServer + identity + "\n" + SourceHarness.waitUntil + """
            actor HealthWidgetCacheWriter {
                static let shared = HealthWidgetCacheWriter()
                private(set) var removed: Set<UUID> = []
                func removeRows(serverIDs: Set<UUID>) { removed.formUnion(serverIDs) }
            }
            enum ServerReconnectPolicy {
                static func requiresReconnect(from previous: HostConfig, to next: HostConfig) -> Bool { false }
            }
            struct PollingService { var lastSlowPollDate: Date? }
            @MainActor final class AppViewModel {
                var servers: [HostConfig] = []
                var selectedServerID: UUID? = UUID()
                var pollingService = PollingService()
                var canConnectSelectedServer: Bool { false }
                func updateSystemSurfaceCatalog() {}
                func clearPublicIP() {}
                func disconnect(markManual: Bool, preservePrefetch: Bool, closing: HostConfig) {}
                func connect(preservePrefetch: Bool) async {}
            }
            extension AppViewModel {
            \(saved)
                func finishSave(from previous: HostConfig) { didSaveServer(from: previous) }
            }
            @MainActor func scenario() async {
                let model = AppViewModel()
                var labels: [UUID: String] = [:]
                for (label, edit) in edits where label != "method" {
                    let previous = HostConfig()
                    var current = previous
                    edit(&current)
                    labels[previous.id] = label
                    model.servers = [current]
                    model.finishSave(from: previous)
                }
                await waitUntil("the rows are removed") { await HealthWidgetCacheWriter.shared.removed.count >= 4 }
                try? await Task.sleep(nanoseconds: 100_000_000)
                print("removed", await HealthWidgetCacheWriter.shared.removed.compactMap { labels[$0] }.sorted())
            }
            await scenario()
            """
        let output = try SourceHarness.run(sourceFiles: [], program: program)
        #expect(output.contains("removed [\"bytes\", \"hostname\", \"port\", \"username\"]"), "\(output)")
    }

    @Test func invalidationRemovesRowsOnDisableDeleteEndpointEditAndStaleRunStart() throws {
        let alerts = try stripped("Nodex/App/AppViewModel+BackgroundAlerts.swift")
        let toggle = try body(of: "setBackgroundAlerts(", in: alerts)
        let setEnabled = try position(of: "BackgroundAlertStore.setEnabled(", in: toggle)
        let removeOnDisable = try position(of: "HealthWidgetCacheWriter.shared.removeRows(", in: toggle)
        #expect(setEnabled < removeOnDisable && toggle.contains("if !enabled"), "disabling removes the row")
        #expect(try arguments(of: "HealthWidgetCacheWriter.shared.removeRows(", in: toggle).contains("at: Date()"),
                "the invalidation is stamped with the current time")

        let run = try body(of: "runBackgroundHealthCheck()", in: alerts)
        let retain = try position(of: "HealthWidgetCacheWriter.shared.retainOnly(serverIDs:", in: run)
        #expect(retain < (try position(of: "for serverID in", in: run)), "retain before the per-server loop")
        #expect(try position(of: "!serversLoadFailed else", in: run) < retain,
                "after a failed load the empty server list prunes nobody")
        #expect(run.contains("config.serverIDs"))
        let stale = try position(of: "staleServerIDs.insert(", in: run)
        let afterStale = String(run[run.index(run.startIndex, offsetBy: stale)...])
        #expect(try arguments(of: "HealthWidgetCacheWriter.shared.removeRows(", in: afterStale).contains("at: Date()"),
                "a server missing from the store loses its row, stamped with the current time")
        #expect(try arguments(of: "HealthWidgetCacheWriter.shared.retainOnly(", in: run).contains("at: Date()"),
                "pruning is stamped with the current time")

        let helpers = try stripped("Nodex/App/AppViewModel+Helpers.swift")
        let delete = try body(of: "deleteServer(", in: helpers)
        #expect(try position(of: "servers = serverStore.servers", in: delete)
                < position(of: "forgetBackgroundAlerts(for: id)", in: delete))
        // The count follows the opt-in: otherwise the widget waits for a check of a server that is gone.
        let forget = try body(of: "forgetBackgroundAlerts(", in: alerts)
        let optOut = try position(of: "BackgroundAlertStore.removeServers([serverID])", in: forget)
        let row = try position(of: "HealthWidgetCacheWriter.shared.removeRows(serverIDs: [serverID]", in: forget)
        let count = try position(of: "syncWidgetExpectedCount()", in: forget)
        #expect(optOut < row && row < count)
        try expectAChangedEndpointToRemoveItsRow()
    }

    /// The queue keeps the order fair between runs (tested in NodexCore). That only works when its turns are saved
    /// after every step, also for a server whose name does not resolve, and read again by the next run.
    @Test func theTurnsOfARunAreSavedAfterEveryStep() throws {
        let run = try body(of: "checkServers(", in: try stripped("Nodex/App/AppViewModel+BackgroundAlerts.swift"))
        #expect(try arguments(of: "BackgroundRunQueue(", in: run).contains("turns: Self.loadTurns()"))
        let save = "Self.saveTurns(queue.turns)"
        #expect(run.components(separatedBy: save).count == 4)
        for (step, next) in [
            ("queue.nextDial(", "group.addTask"), ("queue.nextMeasurement(", "group.addTask"),
            ("case .dialled(", "guard probe.judgesServer("),
        ] {
            let start = try #require(run.range(of: step))
            let rest = String(run[start.upperBound...])
            #expect(try position(of: save, in: rest) < position(of: next, in: rest), "\(step)")
        }
    }

    /// `AppViewModel` cannot be compiled by the harness. A credential that went out is remembered however the check
    /// ends, and the app's own hold is never written down as an answer of the server.
    @Test func aSignInIsRecordedOnlyWhenTheServerWasAsked() throws {
        let source = try stripped("Nodex/App/AppViewModel+BackgroundAlerts.swift")
        #expect(try body(of: "measure(", in: source).contains("reading = await signInAndRead("))
        #expect(try body(of: "signInAndRead(", in: source).contains("tracker?.outcome(ranOutOfTime: !Task.isCancelled)"))
        let complete = try body(of: "completeCheck(", in: source)
        #expect(try position(of: "keepSignIn(of: reading, on: target.host)", in: complete)
                < position(of: "applySignIn(", in: complete), "a check that is no longer wanted keeps it as well")
        let run = try body(of: "checkServers(", in: source)
        #expect(run.contains("for await step in group { keepSignIn(of: step) }"), "a run that iOS ends keeps them too")

        let reading = try body(of: "backgroundReading(", in: source)
        let start = try position(of: "as HostKeyHoldRefusal {", in: reading)
        let refusal = String(reading.dropFirst(start))
        #expect(!refusal[..<(try #require(refusal.range(of: "as SSHError {"))).lowerBound].contains("signInFailure"))
        let apply = try body(of: "applySignIn(", in: source)
        #expect(try position(of: "reading.signInFailure != nil else { return reading.signIn }", in: apply)
                < position(of: "BackgroundAlertStore.recordSignIn(", in: apply))
    }

    /// Every way in which the user's own connection gets connected ends the pause of the background checks.
    @Test func everyConnectionOfTheUsersEndsThePause() throws {
        for (path, name) in [
            ("Nodex/App/AppViewModel+Connection.swift", "reconnectWithBackoff(after"),
            ("Nodex/App/AppViewModel+Polling.swift", "pollLoop("),
            ("Nodex/App/AppViewModel+Connection.swift", "recoverAfterServicesRead()"),
        ] {
            let text = try body(of: name, in: try stripped(path))
            let rest = String(text.dropFirst(try position(of: "connectionState = .connected", in: text)))
            #expect(try position(of: "backgroundSignInWorked(for:", in: rest) < 200, "\(name)")
        }
    }

    /// Without servers the app shows onboarding, which has no Reset App: the alert itself has to offer the retry.
    @Test func anIncompleteResetCanBeRunAgainFromItsAlert() throws {
        let gate = try stripped("Nodex/UI/Navigation/ContentGate.swift")
        #expect(gate.contains("Task { retryReset() }"))
        #expect(try body(of: "retryReset()", in: gate).contains("viewModel.resetAppData()"))
    }

    /// Reset App clears every widget row, after the server records are gone (F3 review finding 2).
    @Test func resetAppClearsTheWidgetRowsAfterTheServerRecords() throws {
        let demo = try stripped("Nodex/App/AppViewModel+Demo.swift")
        let reset = try body(of: "resetAppData()", in: demo)
        #expect(reset.contains("ExportFolder.temporary.removeAll()"), "shared reports and exports go as well")
        #expect(reset.contains("BackgroundAlertStore.withdrawAllChoices()"), "a late permission answer saves nothing")
        let records = try position(of: "serverStore.reset()", in: reset)
        let clear = try position(of: "HealthWidgetCacheWriter.shared.retainOnly(", in: reset)
        #expect(records < clear, "rows are cleared after the server records")
        #expect(records < (try position(of: "SSHKeyStore.shared.reload()", in: reset)), "the key list is read after its rows are gone")
        let args = try arguments(of: "HealthWidgetCacheWriter.shared.retainOnly(", in: reset)
        #expect(args.contains("serverIDs: []") && args.contains("at:"), "\(args)")
        #expect(reset.components(separatedBy: "HealthWidgetCacheWriter.shared").count == 2)
    }

    /// Reset App with a refused row deletion keeps the servers but forgets every favourite, in the store
    /// too: the next toggle brings back only its own server. The app's resetAppData, toggleFavoriteServer
    /// and the store's favourite functions are cut from their source by name; the rest are stand-ins,
    /// UserDefaults included, so this never touches the settings domain the harness programs share.
    @Test func favouriteToggleAfterARefusedResetBringsBackNoOldFavourite() throws {
        func cut(_ starts: [String], from path: String) throws -> String {
            try starts.map { try ConnectionLifecycleRuntimeTests.declaration($0, in: path) }.joined(separator: "\n\n")
        }
        let store = try cut(
            ["func toggleFavorite(", "func clearFavorites(", "private func saveFavorites("],
            from: "Nodex/Models/Stores/ServerPersistenceStore.swift")
        let reset = try cut(["func resetAppData("], from: "Nodex/App/AppViewModel+Demo.swift")
        let toggle = try cut(["func toggleFavoriteServer("], from: "Nodex/App/AppViewModel+Helpers.swift")
        let program = #"""
            import Foundation

            @MainActor final class UserDefaults {
                static let standard = UserDefaults()
                private var values: [String: Any] = [:]
                func set(_ value: Any?, forKey key: String) { values[key] = value }
                func removeObject(forKey key: String) { values[key] = nil }
                func removePersistentDomain(forName name: String) { values = [:] }
                @discardableResult func synchronize() -> Bool { true }
            }
            struct HostConfig: Equatable, Sendable { var id = UUID() }
            struct SystemTemperatures {}
            enum ConnectionState { case disconnected }
            enum HapticEvent { case warning }
            enum KeychainHelper { static func deleteAll() {} }
            struct ExportFolder: Sendable {
                static let temporary = ExportFolder()
                func removeAll() {}
            }
            @MainActor final class MetricsStore {
                static let shared = MetricsStore()
                func resetAll() -> Bool { true }
            }
            enum BackgroundAlertStore { static func withdrawAllChoices() {} }
            @MainActor enum DataContainer { static func deleteStoresSetAside() -> Bool { true } }
            @MainActor final class SSHKeyStore {
                static let shared = SSHKeyStore()
                func reload() {}
            }
            actor HealthWidgetCacheWriter {
                static let shared = HealthWidgetCacheWriter()
                func retainOnly(serverIDs: Set<UUID>, at date: Date) {}
            }

            /// Its rows cannot be deleted, so reset() keeps the servers and favourites, as the app's store does.
            @MainActor final class ServerPersistenceStore {
                var servers: [HostConfig] = []
                var favoriteServerIDs: Set<UUID> = []
                let loadFailed = false
                let userDefaultsFavoriteServersKey = "com.nodex.favoriteServers"
                func reset() -> Bool { false }
            }
            extension ServerPersistenceStore {
            \#(store)
            }

            @MainActor final class AppViewModel {
                static let demoServerConfig = HostConfig()
                let serverStore = ServerPersistenceStore()
                let minimumPollInterval: TimeInterval = 2
                let userDefaultsServersKey = "com.nodex.servers"
                let userDefaultsAutoConnectKey = "autoConnect"
                let userDefaultsFavoriteServersKey = "com.nodex.favoriteServers"
                let userDefaultsSavedLogSearchesKey = "savedLogSearches"
                var servers: [HostConfig] = []
                var selectedServerID: UUID?
                var favoriteServerIDs: Set<UUID> = []
                var savedLogSearchesByServerID: [UUID: [String]] = [:]
                var alertHistoryByServerID: [UUID: [String]] = [:]
                var alertOverridesByServerID: [UUID: [String]] = [:]
                var isResetIncomplete = false
                var connectionState = ConnectionState.disconnected
                var isManuallyDisconnected = false
                var isReconnecting = false
                var reconnectAttempt = 0
                var consecutiveFailures = 0
                var lastPollInterval: TimeInterval = 2
                var journalUseRoot = false
                var temperatures = SystemTemperatures()
                var distroDetectionAttempted = false
                var hasConnectedOnce = false
                var capabilities: Int?
                var capabilitiesReady = false
                var capabilityDetectionError: String?
                var isDemoMode = false
                var autoConnect = true
                func disconnect() {}
                func cancelAllTasks() {}
                func resetFleetCheck() {}
                func resetLiveData() {}
                func resetConnectionState() {}
                func releaseHostKeyHolds(ofDeleted server: HostConfig) {}
                func forgetSudoPassword(of server: HostConfig) {}
                func updateSystemSurfaceCatalog() {}
                func triggerHaptic(_ event: HapticEvent) {}
            }
            extension AppViewModel {
            \#(reset)

            \#(toggle)
            }

            @MainActor func scenario() async {
                let old = HostConfig(), other = HostConfig()
                let model = AppViewModel()
                model.serverStore.servers = [old, other]
                model.servers = [old, other]
                model.toggleFavoriteServer(old.id)
                print("before", model.favoriteServerIDs == [old.id])
                model.alertOverridesByServerID = [old.id: ["snoozed"]]
                let deleted = model.resetAppData()
                print("reset", deleted, model.isResetIncomplete, model.alertOverridesByServerID.count, model.servers.count, model.favoriteServerIDs.count, model.serverStore.favoriteServerIDs.count)
                model.toggleFavoriteServer(other.id)
                print("toggled", model.favoriteServerIDs == [other.id], model.serverStore.favoriteServerIDs == [other.id])
            }
            await scenario()
            """#
        let output = try SourceHarness.run(sourceFiles: [], program: program)
        #expect(output.contains("before true"), "\(output)")
        #expect(output.contains("reset false true 0 2 0 0"), "\(output)")
        #expect(output.contains("toggled true true"), "\(output)")
    }

    // MARK: - SSH probe

    /// Real listeners on the loopback address. One accepts and stays silent, as a hung server's kernel does;
    /// one sends other text; one sends a line of text and then the SSH greeting. Two close at once, as sshd does
    /// above MaxStartups, with and without its notice.
    @Test func onlyAnSSHGreetingCountsAsReachable() throws {
        let output = try runProbe("""
            /// A listener that sends `reply` to each connection and keeps it open or closes it. Returns its port.
            func startListener(_ reply: String, closes: Bool = false) -> Int {
                let server = socket(AF_INET, SOCK_STREAM, 0)
                var address = sockaddr_in()
                address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                address.sin_family = sa_family_t(AF_INET)
                address.sin_addr.s_addr = inet_addr("127.0.0.1")
                var size = socklen_t(MemoryLayout<sockaddr_in>.size)
                withUnsafeMutablePointer(to: &address) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        precondition(bind(server, $0, size) == 0)
                        precondition(listen(server, 4) == 0)
                        precondition(getsockname(server, $0, &size) == 0)
                    }
                }
                Thread.detachNewThread {
                    while true {
                        let client = accept(server, nil, nil)
                        guard client >= 0 else { return }
                        let bytes = Array(reply.utf8)
                        if !bytes.isEmpty { _ = send(client, bytes, bytes.count, 0) }
                        if closes { close(client) }
                    }
                }
                return Int(UInt16(bigEndian: address.sin_port))
            }
            // The connection has to be open before the time is up, also on a busy Mac, so the time is long. The two
            // listeners that never greet use all of it, side by side.
            func dial(_ port: Int) async -> BackgroundDialOutcome {
                await ExternalProbe.sshProbe(host: "127.0.0.1", port: port, timeout: 5)
            }
            async let silent = dial(startListener(""))
            async let text = dial(startListener("220 mail ready\\r\\n"))
            async let greeting = dial(startListener("Welcome\\r\\nSSH-2.0-test\\r\\n"))
            async let busy = dial(startListener("Exceeded MaxStartups\\r\\n", closes: true))
            async let closed = dial(startListener("", closes: true))
            print("silent", await silent)
            print("text", await text)
            print("greeting", await greeting)
            print("busy", await busy)
            print("closed", await closed)
            """)
        #expect(output.contains("silent sshNotAnswering"), "\(output)")
        #expect(output.contains("text sshNotAnswering"), "\(output)")
        #expect(output.contains("greeting connected"), "\(output)")
        #expect(output.contains("busy closedAtOnce"), "\(output)")
        #expect(output.contains("closed closedAtOnce"), "\(output)")
    }

    // MARK: - 19 redirects

    /// Every URL is keyed by its absolute string: a 302 to the listed location, a
    /// listed status, or 200. `probe` returns the health result and the URLs requested.
    private func runProbe(_ body: String) throws -> String {
        let program = """
            import Foundation
            import NodexCore
            final class Stub: URLProtocol {
                static let lock = NSLock()
                nonisolated(unsafe) static var requested: [String] = []
                static let redirects = [
                    "https://a.test/cross": "https://b.test/", "https://a.test/lan": "http://192.168.1.10/",
                    "https://a.test/same": "https://a.test/ok", "https://a.test/downgrade": "http://a.test/ok",
                    "https://a.test/port": "https://a.test:8443/ok",
                    "http://a.test/up503": "https://a.test/up503", "http://a.test/up200": "https://a.test/up200",
                    "http://a.test:8080/chain": "https://a.test:8080/chain",
                    "https://a.test:8080/chain": "http://a.test:8080/chain",
                ]
                static let statuses = ["https://a.test/up503": 503]
                override class func canInit(with request: URLRequest) -> Bool { true }
                override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
                override func stopLoading() {}
                override func startLoading() {
                    let url = request.url!
                    Stub.lock.lock(); Stub.requested.append(url.absoluteString); Stub.lock.unlock()
                    if let location = Stub.redirects[url.absoluteString] {
                        let redirect = HTTPURLResponse(
                            url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": location])!
                        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: location)!), redirectResponse: redirect)
                        // A refused redirect leaves this 3xx as the response, as on a real connection.
                        client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
                        client?.urlProtocolDidFinishLoading(self)
                        return
                    }
                    let ok = HTTPURLResponse(
                        url: url, statusCode: Stub.statuses[url.absoluteString] ?? 200, httpVersion: "HTTP/1.1",
                        headerFields: [:])!
                    client?.urlProtocol(self, didReceive: ok, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocolDidFinishLoading(self)
                }
            }
            func probe(_ url: String) async -> String {
                Stub.requested = []
                let healthy = await ExternalProbe.httpHealthy(urlString: url, timeout: 5, protocolClasses: [Stub.self])
                return "\\(healthy) \\(Stub.requested)"
            }
            \(body)
            """
        return try SourceHarness.run(
            sourceFiles: ["Nodex/Services/Monitoring/ExternalProbe.swift"], program: program, linkNodexCore: true)
    }

    /// A refused redirect leaves the 3xx as the response, which the existing
    /// 200..<400 rule classifies healthy; the point is that the target is never requested.
    @Test func probeRefusesRedirectsToAnotherHostPortOrDowngradedScheme() throws {
        let output = try runProbe("""
            for path in ["cross", "lan", "downgrade", "port"] {
                print(path, await probe("https://a.test/\\(path)"))
            }
            """)
        #expect(output.contains("cross true [\"https://a.test/cross\"]"), "\(output)")
        #expect(output.contains("lan true [\"https://a.test/lan\"]"), "\(output)")
        #expect(output.contains("downgrade true [\"https://a.test/downgrade\"]"), "\(output)")
        #expect(output.contains("port true [\"https://a.test/port\"]"), "\(output)")
    }

    @Test func probeStillFollowsSameHostHTTPSRedirects() throws {
        let output = try runProbe("""
            print("same", await probe("https://a.test/same"))
            """)
        #expect(output.contains("same true [\"https://a.test/same\", \"https://a.test/ok\"]"), "\(output)")
    }

    /// 7: a same-host http:80 to https:443 upgrade is followed and the health result
    /// is the HTTPS answer: 503 unhealthy, 200 healthy.
    @Test func probeFollowsTheDefaultPortUpgradeAndReportsTheHTTPSAnswer() throws {
        let output = try runProbe("""
            print("up503", await probe("http://a.test/up503"))
            print("up200", await probe("http://a.test/up200"))
            """)
        #expect(output.contains("up503 false [\"http://a.test/up503\", \"https://a.test/up503\"]"), "\(output)")
        #expect(output.contains("up200 true [\"http://a.test/up200\", \"https://a.test/up200\"]"), "\(output)")
    }

    /// 5 and 7: http to https on a fixed port is followed, the https to http step
    /// back is refused (judged against the hop, not the first request).
    @Test func probeRefusesTheDowngradeAfterAnUpgrade() throws {
        let output = try runProbe("""
            print("chain", await probe("http://a.test:8080/chain"))
            """)
        #expect(output.contains("chain true [\"http://a.test:8080/chain\", \"https://a.test:8080/chain\"]"), "\(output)")
    }
}
