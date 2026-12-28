import Foundation
import Testing

/// Members that nothing used are gone, and what stood beside them still works.
struct UnusedMemberTests {
    /// A wake cycle that finds nothing new leaves the stored alert state byte for byte as it was, also when an older
    /// version wrote it. The cycle is the app's own function, cut by name, with the real store.
    @Test(.timeLimit(.minutes(5)))
    func anUnchangedCheckDoesNotRewriteTheAlertState() throws {
        let cycle = try ConnectionLifecycleRuntimeTests.declaration(
            "func runBackgroundHealthCheck() async {", in: "Nodex/App/AppViewModel+BackgroundAlerts.swift")
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/App/BackgroundAlertStore.swift", "Nodex/App/NodexSystemSurfaceStore.swift"],
            program: """
                import NodexCore
                struct Logger { func info(_ text: String) { print(text) } }
                let logger = Logger()
                actor HealthWidgetCacheWriter {
                    static let shared = HealthWidgetCacheWriter()
                    func retainOnly(serverIDs: Set<UUID>, at: Date) {}
                    func removeRows(serverIDs: [UUID], at: Date) {}
                    func beginBatch() {}
                    func endBatch() {}
                }
                enum ExternalProbe { static func isNetworkAvailable() async -> Bool { true } }
                @MainActor final class AppViewModel {
                    struct Server { let id: UUID }
                    let modelContext: Int? = 1
                    let serversLoadFailed = false, isDemoMode = false
                    var servers: [Server]
                    var checked: [UUID] = []
                    init(_ id: UUID) { servers = [Server(id: id)] }
                    func scheduleBackgroundHealthCheck() {}
                    func syncWidgetExpectedCount() async {}
                    /// The check of one server, which decides nothing new here.
                    func checkServers(_ ids: [UUID], notifyRecoveries: Bool, since: Date) async { checked += ids }
                    \(cycle)
                }

                let suiteName = "nodex.harness.unused-members"
                let defaults = UserDefaults(suiteName: suiteName)!
                BackgroundAlertStore.defaults = defaults
                let server = "6F1B2C3D-0000-4000-8000-000000000001", rule = "6F1B2C3D-0000-4000-8000-000000000002"
                /// As version 2027.1.0 wrote it.
                let stored = Data(\"""
                    {"firing":["\\(server)",{"\\(rule)|CPU threshold":{"ruleID":"\\(rule)","title":"CPU threshold",\\
                    "severity":"critical"}}],"overrides":[],"lastCheckedAt":["\\(server)",800000000],\\
                    "lastRunAt":800000000,"recentlyRecovered":[]}
                    \""".utf8)
                Task { @MainActor in
                    let id = UUID(uuidString: server)!
                    BackgroundAlertStore.setEnabled(true, serverID: id)
                    defaults.set(stored, forKey: BackgroundAlertStore.stateKey)
                    let model = AppViewModel(id)
                    for _ in 0..<2 { await model.runBackgroundHealthCheck() }
                    print("checked=\\(model.checked.count)")
                    print("rewritten=\\(defaults.data(forKey: BackgroundAlertStore.stateKey) != stored)")
                    let state = BackgroundAlertStore.loadState()
                    print("firing=\\(state.firing[id]?.count ?? 0) checkedAt=\\(state.lastCheckedAt[id] != nil)")
                    UserDefaults.standard.removePersistentDomain(forName: suiteName)
                    exit(0)
                }
                dispatchMain()
                """,
            linkNodexCore: true)
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        #expect(lines == [
            "Background health check completed", "Background health check completed", "checked=2", "rewritten=false",
            "firing=1 checkedAt=true",
        ])
    }

    /// A Shortcut stores the raw value of its tab; the route turns that into the tab, without a second table.
    @Test(.timeLimit(.minutes(5)))
    func everyTabOfTheShortcutStillOpensItsTab() throws {
        let intent = try ConnectionLifecycleRuntimeTests.declaration(
            "enum NodexTabIntentValue: String, AppEnum {", in: "Nodex/App/NodexAppIntents.swift")
        let tab = try ConnectionLifecycleRuntimeTests.declaration(
            "enum RootTab: Hashable, CaseIterable {", in: "Nodex/UI/Navigation/RootTab.swift")
        let output = try SourceHarness.run(
            sourceFiles: [],
            program: """
                import NodexCore
                enum AppViewModel { enum RefreshScope { case overview, network, services, docker, all } }
                typealias TypeDisplayRepresentation = String
                typealias DisplayRepresentation = String
                protocol AppEnum: CaseIterable, Hashable {
                    static var typeDisplayRepresentation: TypeDisplayRepresentation { get }
                    static var caseDisplayRepresentations: [Self: DisplayRepresentation] { get }
                }
                \(tab)
                \(intent)
                for value in NodexTabIntentValue.allCases {
                    let title = NodexTabIntentValue.caseDisplayRepresentations[value] ?? "no title"
                    print(value.rawValue, title, RootTab.fromIntentIdentifier(value.rawValue).title)
                }
                """,
            linkNodexCore: true)
        #expect(output == """
            overview Overview Overview
            network Network Network
            services Services Services
            docker Containers Containers
            settings Settings Settings

            """)
    }

    @Test func theUnusedMembersAreGone() throws {
        func code(_ path: String) throws -> String { SourceScan.stripCommentsAndStrings(try SourceHarness.text(path)) }
        #expect(!(try code("Nodex/App/NodexAppIntents.swift")).contains("var rootTab"))
        // The local one of a poll sets the interval that the rates are computed with.
        #expect(!(try code("Nodex/App/AppViewModel.swift")).contains("lastPollInterval"))
        #expect(!(try code("Nodex/App/AppViewModel+Demo.swift")).contains("lastPollInterval"))
        let polling = try code("Nodex/App/AppViewModel+Polling.swift")
        #expect(!polling.contains("self.lastPollInterval") && polling.contains("interval: lastPollInterval"))
        #expect(!(try code("Nodex/App/AppViewModel+Helpers.swift")).contains("func serviceState("))
        let executor = try ConnectionLifecycleRuntimeTests.declaration(
            "protocol RemoteCommandExecutor: Sendable {", in: "Nodex/Services/SSH/Client/SSHAbstractions.swift")
        #expect(executor.components(separatedBy: "func ").count == 2 && executor.contains("plan: RemoteCommandPlan"))
    }
}
