import Foundation
import Testing

/// Background alerts after the user changed something: another address, other rules, alerts off, an acknowledgement.
/// Runs the real store and the app's own check functions, cut by name, against stand-ins for the network.
struct AlertValidityRuntimeTests {
    private static let alerts = "Nodex/App/AppViewModel+BackgroundAlerts.swift"

    private static let prelude = #"""
        import NodexCore

        func finding(_ rule: UUID, _ title: String) -> HealthFinding {
            HealthFinding(ruleID: rule, title: title, message: "m", severity: .critical)
        }
        func serviceRule(_ id: UUID, _ name: String) -> HealthRule {
            .serviceFailed(id: id, serviceName: name, severity: .critical, enabled: true)
        }
        /// One background check: the real policy decides from the stored state, and the real `deliver` posts and saves.
        /// `duringPost` runs while the first notification is on its way.
        /// What it clears and the recoveries it reports go to `log`.
        @MainActor var log: [String] = []
        @MainActor func check(
            _ server: UUID, _ findings: [HealthFinding], duringPost: @escaping () -> Void = {}
        ) async -> [String] {
            let (stamp, state) = BackgroundAlertStore.beginEvaluation()
            let seen = state.overrides[server] ?? [:]
            let decision = AlertDeliveryPolicy.decide(
                findings: findings, previouslyFiring: state.firing[server] ?? [:], overrides: seen,
                recentlyRecovered: state.recentlyRecovered[server] ?? [:], unannounced: state.unannounced[server] ?? [:])
            var posted: [String] = []
            await BackgroundAlertStore.deliver(
                serverID: server, decision: decision, seenOverrides: seen, notifyRecoveries: true, allRulesChecked: true,
                isCancelled: { false }, stamp: stamp,
                post: { posted.append($0.title); if posted.count == 1 { duringPost() }; return true },
                clearDelivered: { ids in
                    log += findings.filter { ids.contains($0.id) }.map { "cleared " + $0.title }
                },
                postRecovery: { log.append("recovered " + $0.title) })
            return posted
        }
        func foreground(_ server: UUID, _ findings: [HealthFinding]) {
            BackgroundAlertStore.reconcileForeground(
                serverID: server, rules: [], findings: findings, hasServiceListing: true, clearDelivered: { _ in })
        }
        func known(_ server: UUID) -> [String] {
            BackgroundAlertStore.loadState().knownFaults(of: server).values.map(\.title).sorted()
        }
        enum AuthMethod: Equatable { case none, password }
        struct HostConfig: Equatable, Sendable {
            var id = UUID()
            var displayName = "web", hostname = "192.0.2.1", port = 22, username = "root"
            var authMethod = AuthMethod.none
        }
        @MainActor enum HealthRuleStorage {
            static var rules: [UUID: [HealthRule]] = [:]
            static func load(for id: UUID) -> [HealthRule] { rules[id] ?? [] }
        }

        """#

    private static func run(_ declarations: String, _ scenarios: String) throws -> [String] {
        return try SourceHarness.run(
            sourceFiles: ["Nodex/App/BackgroundAlertStore.swift", "Nodex/App/NodexSystemSurfaceStore.swift"],
            program: prelude + SourceHarness.waitUntil + declarations + """

                let suiteName = "nodex.harness.\\(UUID().uuidString)"
                BackgroundAlertStore.defaults = UserDefaults(suiteName: suiteName)!
                Task { @MainActor in
                \(scenarios)
                    UserDefaults.standard.removePersistentDomain(forName: suiteName)
                    exit(0)
                }
                dispatchMain()
                """,
            linkNodexCore: true)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    private static func cut(_ starts: [String]) throws -> String {
        try starts.map { try ConnectionLifecycleRuntimeTests.declaration($0, in: alerts) }.joined(separator: "\n\n")
    }

    /// The same fault on the new address is a new fault, and the check of the old address that was still running
    /// writes nothing.
    @Test(.timeLimit(.minutes(5)))
    func anotherEndpointStartsAfresh() throws {
        let lines = try Self.run("", #"""
                let server = UUID(), rule = UUID()
                let nginx = finding(rule, "nginx"), disk = finding(UUID(), "disk")
                BackgroundAlertStore.setEnabled(true, serverID: server)
                print("first", await check(server, [nginx]))
                BackgroundAlertStore.acknowledgeRule(serverID: server, ruleID: rule)
                print("acknowledged", await check(server, [nginx]))
                print("cleared", BackgroundAlertStore.endpointChanged(serverID: server) == [nginx.id], known(server))
                let state = BackgroundAlertStore.loadState()
                print("kept", state.overrides.count, state.lastCheckedAt.count, state.rulesCheckedAt.count)
                print("again", await check(server, [nginx]))
                let late = await check(server, [disk, nginx, finding(UUID(), "zfs")], duringPost: {
                    _ = BackgroundAlertStore.endpointChanged(serverID: server)
                })
                print("during", late, known(server))
                // A fault and a recovery in one check: with the address unchanged both are reported.
                for moves in [false, true] {
                    _ = await check(server, [nginx])
                    log = []
                    let posted = await check(server, [disk], duringPost: {
                        if moves { _ = BackgroundAlertStore.endpointChanged(serverID: server) }
                    })
                    print("moves", moves, posted, log, known(server))
                    _ = BackgroundAlertStore.endpointChanged(serverID: server)
                }
            """#)
        #expect(lines == [
            "first [\"nginx\"]", "acknowledged []", "cleared true []", "kept 0 0 0", "again [\"nginx\"]",
            "during [\"disk\"] []",
            "moves false [\"disk\"] [\"recovered nginx\"] [\"disk\"]",
            "moves true [\"disk\"] [\"cleared disk\"] []",
        ])
        let commit = try ConnectionLifecycleRuntimeTests.declaration(
            "func commitServerCredentials(", in: "Nodex/App/AppViewModel+ServerList.swift")
        #expect(commit.contains("!saved.username.utf8.elementsEqual(previous.username.utf8)"))
        let changed = try #require(commit.range(of: "if addressChanged || usernameChanged {"))
        #expect(commit[changed.upperBound...].prefix(300).contains("forgetAlertsOfEarlierEndpoint(saved.id)"))
        #expect(commit.components(separatedBy: "forgetAlertsOfEarlierEndpoint(").count == 2, "a rename keeps the alerts")
        #expect(try Self.cut(["func forgetAlertsOfEarlierEndpoint("]).contains("NotificationService.shared.clearDelivered("))
    }

    /// Acknowledged A recovers while B fails, and the app sees that first.
    @Test(.timeLimit(.minutes(5)))
    func anAcknowledgementDoesNotSilenceAnotherUnit() throws {
        let lines = try Self.run("", #"""
                let rule = UUID()
                let a = finding(rule, "a"), b = finding(rule, "b")
                do {
                    let server = UUID()
                    BackgroundAlertStore.setEnabled(true, serverID: server)
                    print("a", await check(server, [a]))
                    BackgroundAlertStore.acknowledgeRule(serverID: server, ruleID: rule)
                    foreground(server, [b])
                    print("b", await check(server, [b]), await check(server, [b]))
                    print("a returns", await check(server, [a, b]))
                }
                do {
                    let server = UUID()
                    BackgroundAlertStore.setEnabled(true, serverID: server)
                    _ = await check(server, [a])
                    BackgroundAlertStore.acknowledgeRule(serverID: server, ruleID: rule)
                    print("both", await check(server, [a, b]), await check(server, [a, b]))
                }
                // The tap on Acknowledge comes while the first of two notifications is on its way.
                do {
                    let server = UUID()
                    BackgroundAlertStore.setEnabled(true, serverID: server)
                    print("tap", await check(server, [a, b], duringPost: {
                        BackgroundAlertStore.acknowledgeRule(serverID: server, ruleID: rule)
                    }))
                }
            """#)
        // A returns within the ten minutes in which a recovered alert does not notify again.
        #expect(lines == [
            "a [\"a\"]", "b [\"b\"] []", "a returns []", "both [\"b\"] []", "tap [\"a\"]",
        ])
    }

    /// Three servers are measured and more wait. What the user withdraws meanwhile is not measured, and its slot goes
    /// to the next one.
    @Test(.timeLimit(.minutes(5)))
    func aWithdrawnServerIsNotMeasured() throws {
        let declarations = try "typealias SSHError = Never\n"
            + Self.cut(["private struct BackgroundCheckTarget: Sendable {", "struct BackgroundServerReading: Sendable {",
                        "private enum BackgroundCheckStep: Sendable {"])
            + #"""

                struct Logger { func info(_ text: String) {} }
                let logger = Logger()
                @MainActor enum Network {
                    static var measured: [String] = []
                    static var waiting: [CheckedContinuation<Void, Never>] = []
                    static func measure(_ name: String) async {
                        measured.append(name)
                        await withCheckedContinuation { waiting.append($0) }
                    }
                }
                @MainActor private final class AppViewModel {
                    var servers: [HostConfig] = []
                    var completed: [String] = []
                    let sshClient = 0
                    static func loadTurns() -> [UUID: Date] { [:] }
                    static func saveTurns(_ turns: [UUID: Date]) {}
                    static func signInMarker(for host: HostConfig) -> String { "" }
                    nonisolated static func dial(_ host: HostConfig) async -> BackgroundDialOutcome { .connected }
                    nonisolated static func measure(
                        _ target: BackgroundCheckTarget, standingSignIn: BackgroundSignInOutcome?, client: Int
                    ) async -> BackgroundServerReading {
                        await Network.measure(target.host.displayName)
                        return BackgroundServerReading()
                    }
                    func keepSignIn(of step: BackgroundCheckStep) {}
                    func completeCheck(
                        _ target: BackgroundCheckTarget, dial: BackgroundDialOutcome, reading: BackgroundServerReading,
                        notifyRecoveries: Bool
                    ) async { completed.append(target.host.displayName) }
                    func run() async {
                        await checkServers(servers.map(\.id), notifyRecoveries: false, since: Date())
                    }

                """#
            + Self.cut([
                "private func checkServers(", "private func checkTarget(", "private func isStillChecked(",
                "func isUnchanged(", "private func hasCurrentRules(",
            ]) + "\n}\n"
        let lines = try Self.run(declarations, #"""
                for change in ["off", "deleted", "moved", "rules", "nothing"] {
                    Network.measured = []
                    Network.waiting = []
                    let model = AppViewModel()
                    model.servers = (1...5).map { HostConfig(displayName: "s\($0)") }
                        .sorted { $0.id.uuidString < $1.id.uuidString }
                    for index in model.servers.indices { model.servers[index].displayName = "s\(index + 1)" }
                    for server in model.servers {
                        BackgroundAlertStore.setEnabled(true, serverID: server.id)
                        HealthRuleStorage.rules[server.id] = [serviceRule(UUID(), "nginx")]
                    }
                    let run = Task { await model.run() }
                    await waitUntil("three are measured") { Network.waiting.count == 3 }
                    // Whoever waits first is withdrawn.
                    let next = model.servers.first { !Network.measured.contains($0.displayName) }!
                    let index = model.servers.firstIndex(of: next)!
                    switch change {
                    case "off": BackgroundAlertStore.setEnabled(false, serverID: next.id)
                    case "deleted": model.servers.remove(at: index)
                    case "moved": model.servers[index].hostname = "192.0.2.9"
                    case "rules": HealthRuleStorage.rules[next.id] = [serviceRule(UUID(), "caddy")]
                    default: break
                    }
                    let others = change == "nothing" ? 5 : 4
                    var released = 0
                    while released < others {
                        await waitUntil("another one is measured") { Network.waiting.count > released }
                        Network.waiting[released].resume()
                        released += 1
                    }
                    await run.value
                    print(change, Network.measured.contains(next.displayName), Network.measured.count, model.completed.count)
                }
            """#)
        #expect(lines == ["off", "deleted", "moved", "rules"].map { "\($0) false 4 4" } + ["nothing true 5 5"])
    }

    /// The app reads the rules' values itself after a return. Nothing that was withdrawn during the read comes back.
    @Test(.timeLimit(.minutes(5)))
    func aForegroundReadJudgesOnlyWhatIsStillSetUp() throws {
        let declarations = try #"""
            struct ForegroundHealthOutcome {
                var findings: [HealthFinding], unevaluated: [UnevaluatedHealthRule] = [], evaluatedRuleIDs: Set<UUID>
            }
            enum ConnectionState { case connected, disconnected }
            @MainActor final class NotificationService {
                static let shared = NotificationService()
                func clearDelivered(serverID: UUID, findingIDs: [String]) {}
            }
            @MainActor final class AppViewModel {
                var servers = [HostConfig()]
                var hostConfig: HostConfig { servers.first ?? HostConfig() }
                var connectionState = ConnectionState.connected
                let isDemoMode = false, isSceneActive = true, hasServiceListing = true
                var alertCatchUpTask: Task<Void, Never>?
                var reads: [CheckedContinuation<Void, Never>] = []
                var applied = 0
                let fault: HealthFinding
                init(_ fault: HealthFinding) { self.fault = fault }
                func syncWidgetExpectedCount() async {}
                func backgroundSignInWorked(for id: UUID) { applied += 1 }
                func evaluateHealthRulesOutcome(_ rules: [HealthRule]) async -> ForegroundHealthOutcome? {
                    await withCheckedContinuation { reads.append($0) }
                    guard !Task.isCancelled else { return nil }
                    return ForegroundHealthOutcome(findings: [fault], evaluatedRuleIDs: Set(rules.map(\.id)))
                }

            """# + Self.cut([
                "func reconcileBackgroundAlertsWhenConnected() {", "func reconcileBackgroundAlerts(for serverID: UUID) async {",
                "private func isStillChecked(", "func isUnchanged(",
            ]) + "\n}\n"
        let lines = try Self.run(declarations, #"""
                for change in ["nothing", "rule", "off", "moved", "renamed"] {
                    let rule = UUID()
                    let model = AppViewModel(finding(rule, "nginx"))
                    let id = model.hostConfig.id
                    BackgroundAlertStore.setEnabled(true, serverID: id)
                    HealthRuleStorage.rules[id] = [serviceRule(rule, "nginx")]
                    model.reconcileBackgroundAlertsWhenConnected()
                    await waitUntil("the read starts") { model.reads.count == 1 }
                    switch change {
                    case "rule": HealthRuleStorage.rules[id] = []
                    case "off": BackgroundAlertStore.setEnabled(false, serverID: id)
                    case "moved": model.servers[0].hostname = "192.0.2.9"
                    case "renamed": model.servers[0].displayName = "other"
                    default: break
                    }
                    model.reads[0].resume()
                    await model.alertCatchUpTask?.value
                    print(change, known(id))
                }
                // Three returns to the app in a row: only the last read is used.
                let model = AppViewModel(finding(UUID(), "nginx"))
                let id = model.hostConfig.id
                BackgroundAlertStore.setEnabled(true, serverID: id)
                HealthRuleStorage.rules[id] = [serviceRule(model.fault.ruleID, "nginx")]
                for count in 1...3 {
                    model.reconcileBackgroundAlertsWhenConnected()
                    await waitUntil("read \(count) starts") { model.reads.count == count }
                }
                for read in model.reads { read.resume() }
                await model.alertCatchUpTask?.value
                try? await Task.sleep(nanoseconds: 100_000_000)
                print("returns", model.reads.count, "applied", model.applied, known(id))
            """#)
        #expect(lines == [
            "nothing [\"nginx\"]", "rule []", "off []", "moved []", "renamed [\"nginx\"]",
            "returns 3 applied 1 [\"nginx\"]",
        ])
    }
}
