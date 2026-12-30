import Foundation
import Testing

/// The short readings for the Fleet Board: `AppViewModel+FleetCheck.swift` and `BackgroundAlertStore` compiled whole,
/// with the sign-in rules they share with the background check cut from their source by name. The transport, the
/// Keychain and the rest of the view model are stand-ins; no server is contacted.
struct FleetCheckRuntimeTests {
    private static let alerts = "Nodex/App/AppViewModel+BackgroundAlerts.swift"

    private func run(_ scenario: String) throws -> [String] {
        func cut(_ starts: [String]) throws -> String {
            try starts.map { try ConnectionLifecycleRuntimeTests.declaration($0, in: Self.alerts) }
                .joined(separator: "\n\n")
        }
        let types = try cut([
            "struct BackgroundServerReading: Sendable {", "extension HostKeyHoldRefusal {",
            "private extension AuthAttemptTracker {",
        ])
        let members = try cut([
            "nonisolated static func result<T: Sendable>(", "nonisolated static func signInAndRead(",
            "func applySignIn(", "func isUnchanged(", "func forgetRefusedSignIn(",
        ])
        let program = """
            import NodexCore
            let suiteName = "nodex.harness.\\(UUID().uuidString)"
            BackgroundAlertStore.defaults = UserDefaults(suiteName: suiteName)!
            defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

            """ + Self.standIns + "\n" + types + "\n\nextension AppViewModel {\n" + members + "\n}\n"
            + SourceHarness.waitUntil + "\n@MainActor func scenario() async {\n" + scenario + "\n}\nawait scenario()\n"
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/App/AppViewModel+FleetCheck.swift", "Nodex/App/BackgroundAlertStore.swift",
                "Nodex/App/NodexSystemSurfaceStore.swift",
            ],
            program: program, linkNodexCore: true)
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    /// The host name says how a server behaves: "ok" answers with the CPU alone, which counts up with every contact,
    /// "full" with three readings, "zero" with zeros and no memory, and "empty" with none at all. "wrong" refuses the
    /// credential, "silent" never answers it and "off" is not there.
    private static let standIns = #"""
        enum SSHError: Error, Sendable {
            case connectionFailed(String), authenticationFailed(String), hostKeyStoreFailed(String)
            case hostKeyMismatch(host: String), hostKeyNotTrusted(host: String)
        }
        enum AuthMethod: Equatable, Sendable { case password(String) }
        struct HostConfig: Equatable, Sendable {
            var id = UUID()
            var hostname: String
            var port = 22
            var username = "ops"
            var authMethod = AuthMethod.password("slot-a")
        }
        enum ConnectionState { case connected, disconnected }
        struct HostKeyHoldRefusal: Error, Sendable { let hostKeyError: SSHError }

        enum AuthFailureReason { case badCredentials, noAnswer }
        final class AuthAttemptTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var state: (offered: Bool, accepted: Bool, failure: AuthFailureReason?) = (false, false, nil)
            private func read<T>(_ body: (inout (offered: Bool, accepted: Bool, failure: AuthFailureReason?)) -> T) -> T {
                lock.lock()
                defer { lock.unlock() }
                return body(&state)
            }
            var credentialOffered: Bool { read { $0.offered } }
            var credentialAccepted: Bool { read { $0.accepted } }
            var failureReason: AuthFailureReason? { read { $0.failure } }
            func markOffered() { read { $0.offered = true } }
            func markAccepted() { read { $0.accepted = true } }
            func markFailure(_ reason: AuthFailureReason) { read { $0.failure = reason } }
        }
        enum SSHAuthenticationCoordinator {
            static func makeTracker(for host: HostConfig) -> AuthAttemptTracker? { AuthAttemptTracker() }
            static func failureMessage(for tracker: AuthAttemptTracker?, reason: AuthFailureReason) -> String {
                reason == .noAnswer ? "no answer in time" : "wrong"
            }
        }

        /// The hold and the transport of the app's gated client.
        final class HostKeyGatedSSHClient: @unchecked Sendable {
            private let lock = NSLock()
            private var holds: [UUID: SSHError] = [:]
            private var contacted: [String] = []
            private var offers: [String] = []
            private var answers = true
            private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
            var contacts: [String] { locked { contacted } }
            var offered: [String] { locked { offers } }
            /// While false a server that would answer the sign-in takes its time.
            var isAnswering: Bool {
                get { locked { answers } }
                set { locked { answers = newValue } }
            }
            func hold(_ id: UUID, after error: SSHError) { locked { holds[id] = error } }
            func releaseCredentialHold(_ id: UUID) { locked { holds[id] = nil } }
            func heldRefusal(for id: UUID) -> HostKeyHoldRefusal? {
                locked { holds[id].map { HostKeyHoldRefusal(hostKeyError: $0) } }
            }
            func backgroundReading(
                of host: HostConfig, rules: [HealthRule], commandTimeout: TimeInterval, tracker: AuthAttemptTracker?
            ) async -> BackgroundServerReading {
                let contact = locked {
                    contacted.append(host.hostname)
                    return contacted.filter { $0 == host.hostname }.count
                }
                let kind = host.hostname.prefix { $0 != "-" }
                guard kind != "off" else {
                    return BackgroundServerReading(signInFailure: .connectionFailed("refused"))
                }
                tracker?.markOffered()
                locked { offers.append(host.hostname) }
                while kind == "silent" || !isAnswering {
                    try? await Task.sleep(nanoseconds: 5_000_000)
                    if Task.isCancelled { return BackgroundServerReading() }
                }
                if kind == "wrong" {
                    tracker?.markFailure(.badCredentials)
                    return BackgroundServerReading(
                        signIn: .credentialRejected, signInFailure: .authenticationFailed("wrong"))
                }
                tracker?.markAccepted()
                var facts = HealthFacts()
                switch kind {
                case "full": (facts.cpuUsage, facts.memoryUsage, facts.diskUsage) = (21, 34, 56)
                case "zero": (facts.cpuUsage, facts.diskUsage) = (0, 0)
                case "empty": break
                default: facts.cpuUsage = 11 + Double(contact)
                }
                return BackgroundServerReading(onHostFacts: facts, signIn: .accepted)
            }
        }
        @MainActor final class UIApplication {
            enum State { case active }
            static let shared = UIApplication()
            let applicationState = State.active
        }
        @MainActor final class Metrics {
            struct Write {
                let serverId: UUID
                let cpu: Double?, memory: Double?, disk: Double?
                let diskObservedAt: Date?
                let timestamp: Date
            }
            /// Every call with all it was given.
            private(set) var writes: [Write] = []
            var readings: [UUID: Date] { Dictionary(writes.map { ($0.serverId, $0.timestamp) }) { $1 } }
            var latestReadings: [UUID: FleetLatestReadings] {
                readings.mapValues { date in
                    var latest = FleetLatestReadings()
                    latest.record(timestamp: date, cpu: nil, memory: nil, disk: nil)
                    return latest
                }
            }
            func recordLatestReading(
                serverId: UUID, cpu: Double?, memory: Double?, disk: Double?, diskObservedAt: Date?, timestamp: Date
            ) {
                writes.append(Write(
                    serverId: serverId, cpu: cpu, memory: memory, disk: disk, diskObservedAt: diskObservedAt,
                    timestamp: timestamp))
            }
        }
        @MainActor final class AppViewModel {
            let sshClient = HostKeyGatedSSHClient()
            let metricsStore = Metrics()
            var servers: [HostConfig] = []
            var selectedServerID: UUID?
            var connectionState = ConnectionState.disconnected
            var isDemoMode = false
            var serversLoadFailed = false
            var autoConnect = true
            var fleetCheck = FleetCheckTracker()
            var fleetCheckTask: Task<Void, Never>?
            /// Each look at a credential, by host name; the app's own reads the Keychain here.
            var credentialLooks: [String] = []
            var withoutCredential: Set<UUID> = []
            func connectionIssue(for server: HostConfig) -> String? {
                credentialLooks.append(server.hostname)
                return withoutCredential.contains(server.id) ? "Saved credentials are missing." : nil
            }
            func stopForHostKeyFailure(_ error: Error, serverID: UUID) { print("stopped the selected server") }
            /// Names the slot, as the app's hash does.
            static func signInMarker(for host: HostConfig) -> String {
                "\(host.hostname) \(host.port) \(host.username) \(host.authMethod)"
            }

            convenience init(_ hosts: [String]) {
                self.init()
                servers = hosts.map { HostConfig(hostname: $0) }
            }
            /// Sorted, because servers are read side by side.
            var contacts: String { sshClient.contacts.sorted().joined(separator: ",") }
            /// Each stored reading: server, CPU, memory and disk, with "-" for one that was not measured.
            var stored: String {
                metricsStore.writes.map { write in
                    let name = servers.first { $0.id == write.serverId }?.hostname ?? "unknown"
                    let values = [write.cpu, write.memory, write.disk].map { $0.map { "\($0)" } ?? "-" }
                    return ([name] + values).joined(separator: " ")
                }
                .sorted().joined(separator: ",")
            }
            func reason(_ index: Int) -> String {
                fleetCheck.failure(
                    of: servers[index].id, lastSampleAt: metricsStore.readings[servers[index].id], now: Date())?
                    .message ?? "none"
            }
            func problem(_ index: Int) -> BackgroundSignInProblem? {
                BackgroundAlertStore.loadState().signInProblems[servers[index].id]
            }
            /// Runs one check to its end.
            func check(userAsked: Bool = false) async {
                refreshFleetReadings(userAsked: userAsked)
                await fleetCheckTask?.value
            }
        }
        /// The same servers after a new launch: nothing in memory is left.
        @MainActor func relaunch(_ model: AppViewModel) -> AppViewModel {
            let next = AppViewModel()
            next.servers = model.servers
            return next
        }
        """#

    /// None of these servers has background alerts. The refusal is kept all the same, says why the server is
    /// skipped, and ends with a new credential, also one in the Keychain slot of the refused one.
    @Test(.timeLimit(.minutes(5)))
    func aRefusedCredentialIsOfferedOnceAcrossLaunches() throws {
        let lines = try run("""
            let model = AppViewModel(["wrong", "ok"])
            await model.check()
            print("first", model.contacts, model.reason(0), model.reason(1), model.sshClient.heldRefusal(for: model.servers[0].id) != nil)
            await model.check(userAsked: true)
            print("refresh", model.contacts, model.reason(0))
            let next = relaunch(model)
            await next.check(userAsked: true)
            print("relaunch", next.contacts, next.reason(0))
            print("alerts", BackgroundAlertStore.loadConfig().serverIDs.count, BackgroundAlertStore.loadState().firing.count)
            next.forgetRefusedSignIn(of: next.servers[0].id, addressChanged: false)
            print("saved", next.reason(0))
            await next.check()
            print("again", next.contacts)
            """)
        #expect(lines.contains("first ok,wrong Sign-in rejected none true"), "\(lines)")
        #expect(lines.contains("refresh ok,ok,wrong Sign-in rejected"), "\(lines)")
        #expect(lines.contains("relaunch ok Sign-in rejected"), "\(lines)")
        #expect(lines.contains("alerts 0 0"), "\(lines)")
        #expect(lines.contains("saved none"), "\(lines)")
        #expect(lines.contains("again ok,wrong"), "\(lines)")
    }

    /// Each answer is stored once, for the server that gave it. What a server did not measure stays absent, a zero
    /// stays a zero, and an answer without a reading is not stored at all.
    @Test(.timeLimit(.minutes(5)))
    func aReadingIsStoredOnceForItsServerWithWhatWasMeasured() throws {
        let lines = try run("""
            let model = AppViewModel(["ok", "full", "zero", "empty", "wrong"])
            let began = Date()
            await model.check()
            let ended = Date()
            print("stored", model.stored)
            print("times", model.metricsStore.writes.allSatisfy {
                $0.timestamp >= began && $0.timestamp <= ended && $0.diskObservedAt == ($0.disk == nil ? nil : $0.timestamp)
            })
            print("reasons", (0..<5).map(model.reason).joined(separator: ","))
            """)
        #expect(lines.contains("stored full 21.0 34.0 56.0,ok 12.0 - -,zero 0.0 - 0.0"), "\(lines)")
        #expect(lines.contains("times true"), "\(lines)")
        #expect(lines.contains("reasons none,none,none,No answer,Sign-in rejected"), "\(lines)")
    }

    /// An answer that comes after its server was deleted, edited or opened is dropped, and one that a newer turn
    /// replaced does not stand beside the answer of that turn.
    @Test(.timeLimit(.minutes(5)))
    func aLateReadingIsNotStored() throws {
        let lines = try run("""
            func late(_ change: (AppViewModel) -> Void) async -> String {
                let model = AppViewModel(["ok"])
                model.sshClient.isAnswering = false
                model.refreshFleetReadings()
                await waitUntil("it is asked") { model.sshClient.offered.count == 1 }
                change(model)
                model.sshClient.isAnswering = true
                await model.fleetCheckTask?.value
                return "\\(model.contacts) [\\(model.stored)]"
            }
            print("unchanged", await late { _ in })
            print("deleted", await late { $0.servers = [] })
            print("address", await late { $0.servers[0].hostname = "ok-new" })
            print("credential", await late { $0.servers[0].authMethod = .password("slot-b") })
            print("opened", await late { $0.selectedServerID = $0.servers[0].id })
            print("forgotten", await late { $0.forgetRefusedSignIn(of: $0.servers[0].id, addressChanged: false) })
            print("superseded", await late {
                $0.forgetRefusedSignIn(of: $0.servers[0].id, addressChanged: false)
                $0.refreshFleetReadings(userAsked: true)
            })
            """)
        #expect(lines.contains("unchanged ok [ok 12.0 - -]"), "\(lines)")
        for change in ["deleted", "address", "credential", "opened", "forgotten"] {
            #expect(lines.contains("\(change) ok []"), "\(lines)")
        }
        #expect(lines.contains("superseded ok,ok [ok 13.0 - -]"), "\(lines)")
    }

    /// A sign-in that waits for an approval: the limit of the check ends it, and nothing offers it again.
    @Test(.timeLimit(.minutes(5)))
    func aSignInNobodyAnsweredIsNotOfferedAgain() throws {
        let lines = try run("""
            let model = AppViewModel(["silent", "off"])
            for host in model.servers {
                let reading = await AppViewModel.signInAndRead(
                    host, rules: FleetCheckTracker.readings, limit: 0.3, client: model.sshClient)
                print(host.hostname, model.applySignIn(reading, to: host), model.sshClient.heldRefusal(for: host.id) != nil)
            }
            await model.check(userAsked: true)
            print("held", model.contacts, model.reason(0))
            let next = relaunch(model)
            await next.check(userAsked: true)
            print("relaunch", next.contacts, next.reason(0), next.reason(1))
            """)
        #expect(lines.contains("silent signInNotAnswered true"), "\(lines)")
        #expect(lines.contains("off notKnown false"), "\(lines)")
        #expect(lines.contains("held off,off,silent Sign-in not answered"), "\(lines)")
        #expect(lines.contains("relaunch off Sign-in not answered No answer"), "\(lines)")
    }

    /// The app leaves the foreground: the queue ends, the servers that were contacted count as checked, and a
    /// credential that went out without an answer pauses only when that happens twice in a row.
    @Test(.timeLimit(.minutes(5)))
    func aCancelledCheckContactsNobodyElse() throws {
        let lines = try run("""
            let model = AppViewModel(["ok-1", "ok-2", "ok-3", "ok-4", "ok-5"])
            model.sshClient.isAnswering = false
            model.refreshFleetReadings(userAsked: true)
            await waitUntil("three are asked") { model.sshClient.offered.count == 3 }
            model.cancelFleetCheck()
            print("stopped", model.fleetCheck.isRunning)
            await model.fleetCheckTask?.value
            print("cancelled", model.sshClient.contacts.count, model.reason(0), model.problem(0)?.outcome.rawValue ?? "none",
                model.problem(0)?.pausedFor == nil, model.problem(3) == nil)
            model.sshClient.isAnswering = true
            await model.check()
            print("return", model.sshClient.contacts.dropFirst(3).sorted().joined(separator: ","))
            await model.check(userAsked: true)
            print("answered", model.problem(0) == nil, model.sshClient.contacts.count)
            model.sshClient.isAnswering = false
            for _ in 0..<2 {
                let before = model.sshClient.offered.count
                model.refreshFleetReadings(userAsked: true)
                await waitUntil("three are asked") { model.sshClient.offered.count == before + 3 }
                model.cancelFleetCheck()
                await model.fleetCheckTask?.value
            }
            print("twice", model.reason(0), model.sshClient.heldRefusal(for: model.servers[0].id) != nil)
            """)
        #expect(lines.contains("stopped false"), "\(lines)")
        #expect(lines.contains("cancelled 3 none signInCutOff true true"), "\(lines)")
        #expect(lines.contains("return ok-4,ok-5"), "\(lines)")
        #expect(lines.contains("answered true 10"), "\(lines)")
        #expect(lines.contains("twice Sign-in not answered true"), "\(lines)")
    }

    /// While a server waits it can be deleted, opened or held, and Auto-connect can be turned off.
    @Test(.timeLimit(.minutes(5)))
    func aQueuedServerIsLookedAtAgainBeforeItsTurn() throws {
        let lines = try run("""
            let hosts = ["ok-1", "ok-2", "ok-3", "ok-deleted", "ok-opened", "ok-held", "ok-last"]
            let model = AppViewModel(hosts)
            model.sshClient.isAnswering = false
            model.refreshFleetReadings()
            await waitUntil("three are asked") { model.sshClient.offered.count == 3 }
            model.servers.remove(at: 3)
            model.selectedServerID = model.servers[3].id
            model.sshClient.hold(model.servers[4].id, after: .hostKeyMismatch(host: "ok-held"))
            model.sshClient.isAnswering = true
            await model.fleetCheckTask?.value
            print("asked", model.sshClient.contacts.dropFirst(3).joined(separator: ","))
            await model.check()
            print("reason", model.reason(4))

            let manual = AppViewModel(["ok-1", "ok-2", "ok-3", "ok-4"])
            manual.sshClient.isAnswering = false
            manual.refreshFleetReadings()
            await waitUntil("three are asked") { manual.sshClient.offered.count == 3 }
            manual.autoConnect = false
            manual.sshClient.isAnswering = true
            await manual.fleetCheckTask?.value
            print("automatic", manual.sshClient.contacts.count)
            """)
        #expect(lines.contains("asked ok-last"), "\(lines)")
        #expect(lines.contains("reason Host key changed"), "\(lines)")
        #expect(lines.contains("automatic 3"), "\(lines)")
    }

    /// The Keychain is asked only about a server that is due: not with Auto-connect off, not again within two minutes
    /// and not for a server whose sign-in stands refused, which still says why it is skipped.
    @Test(.timeLimit(.minutes(5)))
    func credentialsAreLookedUpOnlyForServersThatAreDue() throws {
        let lines = try run("""
            func looks(_ model: AppViewModel) -> String {
                defer { model.credentialLooks = [] }
                return model.credentialLooks.isEmpty ? "none" : model.credentialLooks.joined(separator: ",")
            }
            let model = AppViewModel(["ok-1", "ok-held"])
            model.sshClient.hold(model.servers[1].id, after: .hostKeyMismatch(host: "ok-held"))
            model.autoConnect = false
            await model.check()
            print("off", looks(model), model.contacts.isEmpty, model.reason(1))
            model.autoConnect = true
            await model.check()
            print("due", looks(model), model.contacts)
            await model.check()
            print("recent", looks(model), model.contacts)
            await model.check(userAsked: true)
            print("refresh", looks(model), model.contacts)
            model.withoutCredential = [model.servers[0].id]
            await model.check(userAsked: true)
            print("missing", looks(model), model.contacts)
            """)
        #expect(lines.contains("off none true Host key changed"), "\(lines)")
        #expect(lines.contains("due ok-1,ok-1 ok-1"), "once to join the queue and once before its turn: \(lines)")
        #expect(lines.contains("recent none ok-1"), "\(lines)")
        #expect(lines.contains("refresh ok-1,ok-1 ok-1,ok-1"), "\(lines)")
        #expect(lines.contains("missing ok-1 ok-1,ok-1"), "\(lines)")
    }

    /// The credential of a server that waits in the queue is looked at again right before its turn.
    @Test(.timeLimit(.minutes(5)))
    func aCredentialEditedInTheQueueCountsAtItsTurn() throws {
        let lines = try run("""
            let model = AppViewModel(["ok-1", "ok-2", "ok-3", "ok-removed", "wrong-old"])
            model.sshClient.isAnswering = false
            model.refreshFleetReadings()
            await waitUntil("three are asked") { model.sshClient.offered.count == 3 }
            model.withoutCredential = [model.servers[3].id]
            model.servers[4].hostname = "ok-new"
            model.servers[4].authMethod = .password("slot-b")
            model.sshClient.isAnswering = true
            await model.fleetCheckTask?.value
            print("asked", model.sshClient.contacts.dropFirst(3).joined(separator: ","))
            """)
        #expect(lines.contains("asked ok-new"), "\(lines)")
    }

    /// What arrives after a deletion, a reset or a new credential is about something that is gone.
    @Test(.timeLimit(.minutes(5)))
    func aLateRefusalIsNotStoredForANewCredential() throws {
        let lines = try run("""
            func late(answers: Bool = true, _ change: (AppViewModel) -> Void) async -> String {
                let model = AppViewModel(["wrong"])
                let id = model.servers[0].id
                model.sshClient.isAnswering = false
                model.refreshFleetReadings()
                await waitUntil("it is asked") { model.sshClient.offered.count == 1 }
                change(model)
                model.sshClient.isAnswering = answers
                await model.fleetCheckTask?.value
                let stored = BackgroundAlertStore.loadState().signInProblems[id] != nil
                return "\\(stored) \\(model.sshClient.heldRefusal(for: id) != nil)"
            }
            print("unchanged", await late { _ in })
            print("saved twice", await late { $0.forgetRefusedSignIn(of: $0.servers[0].id, addressChanged: false) })
            print("deleted", await late { $0.servers = [] })
            print("reset", await late { $0.resetFleetCheck() })
            print("left", await late(answers: false) { $0.cancelFleetCheck() })
            """)
        #expect(lines.contains("unchanged true true"), "\(lines)")
        #expect(lines.contains("saved twice false false"), "\(lines)")
        #expect(lines.contains("deleted false false"), "\(lines)")
        #expect(lines.contains("reset false false"), "\(lines)")
        #expect(lines.contains("left true false"), "\(lines)")
    }

    /// Every way out of the foreground, and into demo mode, ends the run; leaving Overview does not.
    @Test func theRunEndsWithTheForegroundAndNotWithTheScreen() throws {
        func body(_ start: String, _ path: String) throws -> String {
            try SourceScan.stripComments(ConnectionLifecycleRuntimeTests.declaration(start, in: path))
        }
        let background = try body("func sceneDidEnterBackground()", "Nodex/App/AppViewModel+Helpers.swift")
        let cancel = try #require(background.range(of: "cancelFleetCheck()"))
        let connected = try #require(background.range(of: "connectionState == .connected"))
        #expect(cancel.lowerBound < connected.lowerBound, "also when the selected server is not connected")
        let demo = "Nodex/App/AppViewModel+Demo.swift"
        #expect(try body("func enableDemoMode()", demo).contains("cancelFleetCheck()"))
        #expect(try body("func resetAppData()", demo).contains("resetFleetCheck()"))
        let gate = try SourceHarness.text("Nodex/UI/Navigation/ContentGate.swift")
        #expect(gate.contains("if isCovered { viewModel.cancelFleetCheck() }"))
        let overview = try SourceHarness.text("Nodex/UI/Screens/Dashboard/OverviewView.swift")
        #expect(!overview.contains("await viewModel.refreshFleetReadings") && !overview.contains("cancelFleetCheck"))
        #expect(try body("func forgetBackgroundAlerts(", Self.alerts).contains("fleetCheck.forget(serverID)"))
        let board = try SourceHarness.text("Nodex/UI/Screens/Dashboard/OverviewFleetSnapshot.swift")
        #expect(board.contains("fleetCheck.failuresFirst(summary.notConnected, now: now).prefix(5)"))
    }
}
