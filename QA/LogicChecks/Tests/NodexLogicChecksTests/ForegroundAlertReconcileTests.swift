import Foundation
import Testing

/// What opening the app may change in the stored alerts, checked against the real store
/// (compiled and run by `SourceHarness`) and the real delivery policy.
struct ForegroundAlertReconcileTests {
    private func runStore(_ body: String) throws -> String {
        let program = """
            import Foundation
            import NodexCore
            let suiteName = "nodex.harness.\(UUID().uuidString)"
            BackgroundAlertStore.defaults = UserDefaults(suiteName: suiteName)!
            defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
            let server = UUID()
            BackgroundAlertStore.setEnabled(true, serverID: server)
            func finding(_ rule: UUID, _ title: String) -> HealthFinding {
                HealthFinding(ruleID: rule, title: title, message: "m", severity: .critical)
            }
            /// One background check; returns the titles it posted. `duringDelivery` runs while each
            /// alert or recovery is being posted.
            @MainActor func background(
                _ findings: [HealthFinding], duringDelivery: @MainActor () -> Void = {}
            ) async -> [String] {
                let (stamp, state) = BackgroundAlertStore.beginEvaluation()
                let seen = state.overrides[server] ?? [:]
                let decision = AlertDeliveryPolicy.decide(
                    findings: findings, previouslyFiring: state.firing[server] ?? [:], overrides: seen,
                    recentlyRecovered: state.recentlyRecovered[server] ?? [:], now: Date())
                var posted: [String] = []
                await BackgroundAlertStore.deliver(
                    serverID: server, decision: decision, seenOverrides: seen, notifyRecoveries: true,
                    isCancelled: { false }, stamp: stamp,
                    post: { finding in
                        posted.append(finding.title)
                        duringDelivery()
                    },
                    clearDelivered: { _ in }, postRecovery: { _ in duringDelivery() })
                return posted
            }
            @MainActor func foreground(_ findings: [HealthFinding], unevaluated: Set<UUID> = []) -> [String] {
                var cleared: [String] = []
                BackgroundAlertStore.reconcileForeground(
                    serverID: server, rules: [], findings: findings, hasServiceListing: true,
                    unevaluatedRuleIDs: unevaluated, clearDelivered: { cleared += $0 })
                return cleared
            }
            @MainActor func firingTitles() -> [String] {
                (BackgroundAlertStore.loadState().firing[server] ?? [:]).values.map { $0.title }.sorted()
            }
            \(body)
            """
        return try SourceHarness.run(
            sourceFiles: ["Nodex/App/BackgroundAlertStore.swift", "Nodex/App/NodexSystemSurfaceStore.swift"],
            program: program, linkNodexCore: true)
    }

    @Test func faultFirstSeenInTheAppIsStillPostedOnceByTheNextBackgroundCheck() throws {
        let output = try runStore("""
            let port = finding(UUID(), "Port")
            _ = foreground([port])
            print("afterForeground", firingTitles())
            let first = await background([port])
            _ = foreground([port])
            let second = await background([port])
            print("posted", first, second)
            """)
        #expect(output.contains("afterForeground []"), "\(output)")
        #expect(output.contains("posted [\"Port\"] []"), "\(output)")
    }

    @Test func lapsedSnoozeIsNotUsedUpByOpeningTheApp() throws {
        let output = try runStore("""
            let port = finding(UUID(), "Port")
            _ = await background([port])
            BackgroundAlertStore.update {
                $0.overrides[server] = [port.ruleID: AlertLocalOverrideState(snoozedUntil: Date(timeIntervalSinceNow: -60))]
            }
            _ = foreground([port])
            let reminder = await background([port])
            print("reminder", reminder)
            """)
        #expect(output.contains("reminder [\"Port\"]"), "\(output)")
    }

    @Test func ruleThatCouldNotBeCheckedKeepsItsAlertAndAcknowledgement() throws {
        let output = try runStore("""
            let gpu = finding(UUID(), "GPU"), disk = finding(UUID(), "Disk")
            let down = BackgroundReachabilityRule.finding(serverDisplayName: "alpha")
            _ = await background([gpu, disk, down])
            BackgroundAlertStore.acknowledgeRule(serverID: server, ruleID: gpu.ruleID)
            // The disk was read and is fine; the GPU reading is missing; the server answered.
            let cleared = foreground([], unevaluated: [gpu.ruleID])
            print("cleared", Set(cleared) == [disk.id, down.id], "firing", firingTitles())
            print("acknowledged", BackgroundAlertStore.loadState().overrides[server]?[gpu.ruleID]?.acknowledgedAt != nil)
            """)
        #expect(output.contains("cleared true firing [\"GPU\"]"), "\(output)")
        #expect(output.contains("acknowledged true"), "\(output)")
    }

    @Test func anotherAlertRecoveringInTheAppDoesNotLoseTheOneBeingPosted() throws {
        let output = try runStore("""
            let memory = finding(UUID(), "Memory"), disk = finding(UUID(), "Disk")
            _ = await background([memory])
            let first = await background([memory, disk], duringDelivery: {
                print("cleared", foreground([disk]) == [memory.id])
            })
            print("first", first, "firing", firingTitles())
            let second = await background([disk])
            print("second", second)
            """)
        #expect(output.contains("cleared true"), "\(output)")
        #expect(output.contains("first [\"Disk\"] firing [\"Disk\"]"), "\(output)")
        #expect(output.contains("second []"), "\(output)")
    }

    @Test func anotherAlertRecoveringInTheAppDoesNotUndoTheRecoveryBeingPosted() throws {
        let output = try runStore("""
            let memory = finding(UUID(), "Memory"), disk = finding(UUID(), "Disk")
            _ = await background([memory, disk])
            _ = await background([memory], duringDelivery: {
                print("cleared", foreground([disk]) == [memory.id])
            })
            print("firing", firingTitles())
            """)
        #expect(output.contains("cleared true"), "\(output)")
        #expect(output.contains("firing []"), "\(output)")
    }

    /// `AppViewModel` cannot be compiled by the harness, so its wiring is checked in the source.
    @Test func catchUpPassesUnevaluatedRulesAndStopsWhenTheServerDidNotAnswer() throws {
        let source = SourceScan.stripCommentsAndStrings(
            try String(
                contentsOf: SourceHarness.repoFile("Nodex/App/AppViewModel+BackgroundAlerts.swift"), encoding: .utf8))
        let start = try #require(source.range(of: "func reconcileBackgroundAlerts(for"))
        let reconcile = source[start.lowerBound...]
        let call = try #require(reconcile.range(of: "BackgroundAlertStore.reconcileForeground("))
        #expect(reconcile[call.upperBound...].contains("unevaluatedRuleIDs: Set(outcome.unevaluated.map("))
        let before = reconcile[..<call.lowerBound]
        #expect(before.contains("$0.reason == .probeFailed || $0.reason == .notConnected"))
        #expect(!before.contains("guard !evaluated.isEmpty"))
    }
}
