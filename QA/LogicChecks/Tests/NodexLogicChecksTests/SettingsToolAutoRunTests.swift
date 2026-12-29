import Foundation
import Testing

/// A Shortcut opens a Settings tool and lets it run by itself: once, and only on the server that the route named. Runs
/// what the tool screens do when they appear, cut from the views by name, against settings that record each request.
struct SettingsToolAutoRunTests {
    private static let tools = "Nodex/UI/Screens/Settings/Tools/"

    /// What a view does each time it appears, as the body of a function.
    private static func onAppear(_ view: String) throws -> String {
        "func appear() async " + (try ConnectionLifecycleRuntimeTests.declaration(".task {", in: tools + view)).dropFirst(6)
    }

    private static func run(_ program: String) throws -> [String] {
        try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    /// The selection moves after the route was taken and before the tool starts.
    @Test(.timeLimit(.minutes(5)))
    func aToolRunsOnceAndOnlyOnTheServerOfItsRoute() throws {
        let output = try Self.run("""
            import NodexCore
            @MainActor final class Settings { var selectedServerID: UUID? }
            @MainActor class Tool {
                let settings = Settings()
                let autoRunServerID: UUID?
                var didAutoRun = false
                var runs: [UUID?] = []
                init(_ id: UUID?) { autoRunServerID = id }
                func appear() async {}
                func startRun() { runs.append(settings.selectedServerID) }
                func run() async { startRun() }
                func evaluate() async { await run() }
                func reloadRules() {}
                func loadUptimeChecks() {}
                func loadUptimeList() {}
            }
            final class Monitor: Tool {
                override \(Self.onAppear("MonitorToolView.swift"))
            }
            final class HealthRules: Tool {
                override \(Self.onAppear("HealthRulesToolView.swift"))
            }
            let named = UUID(), other = UUID()
            for (label, make) in [("monitor", Monitor.init), ("rules", HealthRules.init)] as [(String, (UUID?) -> Tool)] {
                let tool = make(named)
                tool.settings.selectedServerID = named
                for _ in 0..<2 { await tool.appear() }
                print(label, "named", tool.runs == [named])
                let moved = make(named)
                moved.settings.selectedServerID = other
                await moved.appear()
                moved.settings.selectedServerID = named
                await moved.appear()
                print(label, "moved", moved.runs.count)
                let manual = make(nil)
                await manual.appear()
                print(label, "manual", manual.runs.count)
            }
            """)
        #expect(output == ["monitor", "rules"].flatMap { ["\($0) named true", "\($0) moved 0", "\($0) manual 0"] })
    }

    @Test(.timeLimit(.minutes(5)))
    func aSupportBundleIsRequestedOnceAndSharesOnlyItsOwnFiles() throws {
        let create = try ConnectionLifecycleRuntimeTests.declaration(
            "private func createBundle() async {", in: Self.tools + "SupportBundleToolView.swift")
        let output = try Self.run("""
            import NodexCore
            struct Server { let id: UUID; let displayName: String }
            struct Failed: LocalizedError { var errorDescription: String? { "no answer" } }
            @MainActor var usedServers: [UUID] = []
            @MainActor final class Settings {
                let servers = [Server(id: UUID(), displayName: "one"), Server(id: UUID(), displayName: "two")]
                var selectedServerID: UUID?
                var asked: [String] = []
                init() { usedServers += servers.map(\\.id) }
                /// What each request writes once it is let go on; nil fails it.
                var answers: [CheckedContinuation<[String: Data]?, Never>] = []
                func createSupportBundle(includeDocker: Bool, includeJournal: Bool) async throws -> URL {
                    let server = servers.first { $0.id == selectedServerID }!
                    asked.append(server.displayName)
                    let request = asked.count
                    guard let files = await withCheckedContinuation({ answers.append($0) }) else { throw Failed() }
                    return try ExportFolder.temporary.writeFolder(files, named: "b.nodexbundle", serverID: server.id, request: request)
                }
            }
            @MainActor final class Screen {
                let settings: Settings
                let autoRunServerID: UUID?
                var didAutoRun = false, includeDocker = true, includeJournal = false, isWorking = false
                var bundleURL: URL?
                var status: ToolStatusMessage?
                var requests = ShareRequestTracker()
                init(selected: Int = 0, sharing shared: Settings? = nil) {
                    settings = shared ?? Settings()
                    autoRunServerID = settings.servers[0].id
                    settings.selectedServerID = settings.servers[selected].id
                }
                \(Self.onAppear("SupportBundleToolView.swift"))
                \(create)
                func tapCreate() async { await createBundle() }
                func show(_ label: String) {
                    let names = bundleURL.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) }
                    print("\\(label): asked=\\(settings.asked) files=\\(names?.sorted() ?? []) failed=\\(status?.isFailure == true) busy=\\(isWorking)")
                }
                /// The bundles that this server still has on the device.
                var kept: Int {
                    let folder = ExportFolder.temporary.root.appendingPathComponent(settings.servers[0].id.uuidString)
                    return (try? FileManager.default.contentsOfDirectory(atPath: folder.path).count) ?? 0
                }
            }
            \(SourceHarness.waitUntil)
            Task { @MainActor in
                // It fails on the first server; the user selects the second one and comes back to the screen.
                do {
                    let screen = Screen()
                    let first = Task { await screen.appear() }
                    await waitUntil("the bundle is asked for") { screen.settings.answers.count == 1 }
                    screen.settings.answers[0].resume(returning: nil)
                    await first.value
                    // First on the same server, which the route did name.
                    for (label, server) in [("back", 0), ("switched", 1)] {
                        screen.settings.selectedServerID = screen.settings.servers[server].id
                        let again = Task { await screen.appear() }
                        try? await Task.sleep(nanoseconds: 100_000_000)
                        screen.show(label)
                        guard screen.settings.answers.count == 1 else { exit(0) }
                        await again.value
                    }
                    // An explicit tap still works.
                    let tap = Task { await screen.tapCreate() }
                    await waitUntil("the tap asks") { screen.settings.asked.count == 2 }
                    screen.settings.answers[1].resume(returning: ["tapped.txt": Data()])
                    await tap.value
                    screen.show("tapped")
                }
                // The selection moved before the screen appeared.
                do {
                    let screen = Screen(selected: 1)
                    await screen.appear()
                    screen.show("moved")
                }
                // Two attempts end in reverse order.
                do {
                    let screen = Screen()
                    let older = Task { await screen.tapCreate() }
                    await waitUntil("the first one asks") { screen.settings.answers.count == 1 }
                    let newer = Task { await screen.tapCreate() }
                    await waitUntil("the second one asks") { screen.settings.answers.count == 2 }
                    screen.settings.answers[1].resume(returning: ["new.txt": Data()])
                    await newer.value
                    let shared = screen.bundleURL
                    screen.settings.answers[0].resume(returning: ["old.txt": Data(), "extra.txt": Data()])
                    await older.value
                    screen.show("reversed")
                    print("reversed: same link=\\(shared == screen.bundleURL) kept=\\(screen.kept)")
                    // The screen was left and opened again: the next bundle takes the place of the one before.
                    let reopened = Screen(sharing: screen.settings)
                    let next = Task { await reopened.tapCreate() }
                    await waitUntil("the new screen asks") { screen.settings.answers.count == 3 }
                    screen.settings.answers[2].resume(returning: ["next.txt": Data()])
                    await next.value
                    reopened.show("reopened")
                    print("reopened: kept=\\(screen.kept)")
                    let third = Task { await screen.tapCreate() }
                    await waitUntil("the last one asks") { screen.settings.answers.count == 4 }
                    screen.settings.answers[3].resume(returning: nil)
                    await third.value
                    screen.show("failed")
                }
                for server in usedServers { ExportFolder.temporary.remove(serverID: server) }
                exit(0)
            }
            dispatchMain()
            """)
        #expect(output == [
            "back: asked=[\"one\"] files=[] failed=true busy=false",
            "switched: asked=[\"one\"] files=[] failed=true busy=false",
            "tapped: asked=[\"one\", \"two\"] files=[\"tapped.txt\"] failed=false busy=false",
            "moved: asked=[] files=[] failed=false busy=false",
            "reversed: asked=[\"one\", \"one\"] files=[\"new.txt\"] failed=false busy=false",
            "reversed: same link=true kept=1",
            "reopened: asked=[\"one\", \"one\", \"one\"] files=[\"next.txt\"] failed=false busy=false",
            "reopened: kept=1",
            "failed: asked=[\"one\", \"one\", \"one\", \"one\"] files=[] failed=true busy=false",
        ])
    }

    @Test func theRouteHandsItsServerToTheTool() throws {
        let destination = try ConnectionLifecycleRuntimeTests.declaration(
            "struct SettingsToolRouteDestination: View {", in: "Nodex/UI/Screens/Settings/SettingsToolsSection.swift")
        #expect(destination.contains("private var autoRunServerID: UUID? { route.autoRun ? route.serverID : nil }"))
        #expect(destination.components(separatedBy: "autoRunServerID: autoRunServerID").count - 1 == 4)
    }
}
