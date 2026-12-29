import Foundation
import Testing

/// Container statistics belong to the refresh that asked for them (issue #140). The app's own refresh, access and
/// error functions and value models are cut from their source and run against a fake reader that holds an answer
/// until a scenario releases it; only stored state and the collaborators outside them are stand-ins.
struct ContainerRefreshRuntimeTests {
    static let output: Result<[String], any Error> = Result {
        func decl(_ start: String, in path: String) throws -> String {
            try ConnectionLifecycleRuntimeTests.declaration(start, in: path)
        }
        let docker = "Nodex/App/AppViewModel+Docker.swift"
        // Every declaration of a name: the access has one for a container and may have one for an owner.
        let access = try CommandFallbackRuntimeTests.declarations("func containerAccess(", in: docker)
        let members = try [
            "func refreshDockerNow(", "private func readContainerList(", "private func refreshContainerStats(",
            "private func containerErrorText(", "private func sudoAccess(", "private func rememberRefusedSudoPassword(",
        ].map { try decl($0, in: docker) } + access + [decl("func mayApplyResult(", in: "Nodex/App/AppViewModel+Connection.swift")]
        // The value types only: the rest of the file needs the Keychain.
        let allModels = try SourceHarness.text("Nodex/Models/Models.swift")
        guard let start = allModels.range(of: "\nenum AuthMethod"),
            let end = allModels.range(of: "\n// MARK: - Action Types")
        else { throw SourceHarnessError.compileFailed("the value types moved in Models.swift") }
        let program = """
            import Foundation
            import NodexCore
            \(allModels[start.lowerBound..<end.lowerBound])
            \(standIns)
            extension AppViewModel {
            \(members.joined(separator: "\n\n"))
            }
            \(SourceHarness.waitUntil)
            \(scenarios)
            """
        let result = try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
        return result.split(whereSeparator: \.isNewline).map(String.init)
    }

    static let standIns = #"""
    enum SSHError: Error, LocalizedError {
        case commandFailed(String)
        var errorDescription: String? { if case .commandFailed(let text) = self { return text }; return nil }
    }
    enum AppCredentialStore {
        struct Live { func readString(id: String) -> String? { nil } }
        static let live = Live()
    }
    @MainActor final class FeaturePollCoordinator {
        enum PollResult { case success(Date = .now), failure(String, Date = .now), skipped }
        var isPaused = false
    }
    @MainActor final class FakeClient {
        var held: Set<UUID> = []
        func isHeld(_ id: UUID) -> Bool { held.contains(id) }
        func getCachedSudoPassword(for host: HostConfig) async -> String? { nil }
        func sudoRejected(_ password: String, for host: HostConfig) async -> Bool { false }
    }
    /// Answers in the order of the questions. A statistics read that was marked waits until it is released.
    @MainActor final class FakeReader {
        var lists: [Result<[DockerContainer], any Error>] = []
        var stats: [Result<[DockerContainerStats], any Error>] = []
        var held: Set<Int> = []
        private(set) var asked: [String] = []
        private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
        private var statsCount = 0
        func isHolding(_ index: Int) -> Bool { waiting[index] != nil }
        func release(_ index: Int) { waiting.removeValue(forKey: index)?.resume() }
        func fetchDockerContainers(host: HostConfig, access: ContainerAccess) async throws -> [DockerContainer] {
            asked.append("list-\(access.privilege)")
            return try lists.removeFirst().get()
        }
        func fetchDockerStats(host: HostConfig, access: ContainerAccess) async throws -> [DockerContainerStats] {
            asked.append("stats-\(access.privilege)")
            let index = statsCount
            statsCount += 1
            let answer = stats[index]
            if held.contains(index) { await withCheckedContinuation { waiting[index] = $0 } }
            return try answer.get()
        }
    }
    @MainActor final class AppViewModel {
        let sshClient = FakeClient()
        let monitoringService = FakeReader()
        let featurePollCoordinator = FeaturePollCoordinator()
        var connectionState = ConnectionState.connected
        var hostConfig: HostConfig
        var selectedServerID: UUID?
        let isDemoMode = false
        var dockerContainers: [DockerContainer] = []
        var dockerStats: [String: DockerContainerStats] = [:]
        var dockerTabActive = true
        var isRefreshingDocker = false
        var dockerRefreshToken = UUID()
        var dockerError: String?
        var dockerContainersLoaded = false
        var dockerListedAt: Date?
        var dockerRootListing: ContainerRootListing = .sharedDaemon
        var dockerStatsUpdatedAt: Date?
        var dockerStatsError: String?
        var dockerRefusedSudoPassword: Int?
        var dockerSudoNeedsNoPassword = false
        var capabilitiesCheckInFlight = false
        var capabilityDetectionError: String?
        func refreshCapabilities() async {}
        func refreshDemoContainers() {}
        func updateContainerShortcutCatalog(for id: UUID, containers: [DockerContainer]) {}
        init(podman: Bool) {
            hostConfig = HostConfig(
                id: UUID(), displayName: "demo", hostname: "demo.example", port: 22, username: "demo",
                pollIntervalSeconds: 5, alertLookbackMinutes: 60)
            hostConfig.passwordlessSudo = podman
            var capabilities = ServerCapabilities()
            capabilities.hasDocker = true
            capabilities.isPodman = podman
            hostConfig.capabilities = capabilities
            selectedServerID = hostConfig.id
        }
    }
    """#

    static let scenarios = #"""
    func container(_ id: String, running: Bool = true) -> DockerContainer {
        DockerContainer(
            id: id, shortID: id, name: id, image: "demo", imageID: "i", status: running ? .running : .exited,
            statusString: "", ports: [], composeProject: nil, composeService: nil, podName: nil, createdAt: "", command: "")
    }
    func usage(_ id: String, _ cpu: Double) -> DockerContainerStats {
        DockerContainerStats(
            id: id, name: id, cpuPercent: cpu, memUsageBytes: nil, memLimitBytes: nil, memPercent: nil, netRxBytes: nil,
            netTxBytes: nil, blockReadBytes: nil, blockWriteBytes: nil, pids: nil)
    }
    let refused = SSHError.commandFailed("statistics failed")
    @MainActor func shown(_ model: AppViewModel) -> String {
        let stats = model.dockerStats.values.sorted { $0.id < $1.id }.map { "\($0.id):\($0.cpuPercent ?? -1)" }
        return "stats=\(stats.joined(separator: ",")) error=\(model.dockerStatsError ?? "none")"
    }
    func text(_ result: FeaturePollCoordinator.PollResult) -> String {
        switch result { case .success: return "success"; case .failure: return "failure"; case .skipped: return "skipped" }
    }

    /// A asks for its list and statistics; B asks for both and ends while A's statistics are still on their way.
    @MainActor func overlap(_ label: String, a: Result<[DockerContainerStats], any Error>, b: Result<[DockerContainerStats], any Error>) async {
        let model = AppViewModel(podman: false), reader = model.monitoringService
        model.dockerStats = ["old": usage("old", 9)]
        reader.lists = [.success([container("a")]), .success([container("b")])]
        reader.stats = [a, b]
        reader.held = [0]
        let first = Task { await model.refreshDockerNow() }
        await waitUntil("A holds") { reader.isHolding(0) }
        let second = await model.refreshDockerNow()
        let before = shown(model), date = model.dockerStatsUpdatedAt
        reader.release(0)
        let ended = await first.value
        print("\(label) \(shown(model)) same=\(before == shown(model) && date == model.dockerStatsUpdatedAt) "
            + "results=\(text(ended)),\(text(second)) list=\(model.dockerContainers.map(\.id)) busy=\(model.isRefreshingDocker)")
    }

    /// A's statistics of the login user are held while B completes both owners.
    @MainActor func obsoleteRootPass() async {
        let model = AppViewModel(podman: true), reader = model.monitoringService
        reader.lists = [.success([container("u1")]), .success([container("r1")]), .success([container("u2")]), .success([container("r2")])]
        reader.stats = [.success([usage("u1", 1)]), .success([usage("u2", 2)]), .success([usage("r2", 3)]), .success([usage("r1", 4)])]
        reader.held = [0]
        let first = Task { await model.refreshDockerNow() }
        await waitUntil("A holds") { reader.isHolding(0) }
        await model.refreshDockerNow()
        let asked = reader.asked.count
        reader.release(0)
        _ = await first.value
        print("root-pass \(shown(model)) more-reads=\(reader.asked.count - asked)")
        print("root-order \(reader.asked.joined(separator: " "))")
    }

    @MainActor func single(_ label: String, podman: Bool = false, lists: [[DockerContainer]], stats: [Result<[DockerContainerStats], any Error>] = [], prepare: (AppViewModel) -> Void = { _ in }) async {
        let model = AppViewModel(podman: podman), reader = model.monitoringService
        model.dockerStats = ["old": usage("old", 9)]
        reader.lists = lists.map { .success($0) }
        reader.stats = stats
        prepare(model)
        let result = await model.refreshDockerNow()
        print("\(label) \(shown(model)) dated=\(model.dockerStatsUpdatedAt != nil) asked=\(reader.asked.joined(separator: " ")) result=\(text(result))")
    }

    /// What ends a request while its statistics are on their way leaves the screen as it was.
    @MainActor func ended(_ label: String, answer: Result<[DockerContainerStats], any Error>, by end: (AppViewModel, Task<FeaturePollCoordinator.PollResult, Never>) -> Void) async {
        let model = AppViewModel(podman: false), reader = model.monitoringService
        reader.lists = [.success([container("a")])]
        reader.stats = [answer]
        reader.held = [0]
        let task = Task { await model.refreshDockerNow() }
        await waitUntil("the read holds") { reader.isHolding(0) }
        end(model, task)
        reader.release(0)
        _ = await task.value
        print("\(label) \(shown(model)) dated=\(model.dockerStatsUpdatedAt != nil)")
    }

    await overlap("late-success", a: .success([usage("a", 1)]), b: .success([usage("b", 2)]))
    await overlap("late-error", a: .failure(refused), b: .success([usage("b", 2)]))
    await overlap("late-success-after-error", a: .success([usage("a", 1)]), b: .failure(refused))
    await obsoleteRootPass()

    await single("docker", lists: [[container("a")]], stats: [.success([usage("a", 1)])])
    await single("podman", podman: true, lists: [[container("u")], [container("r")]], stats: [.success([usage("u", 1)]), .success([usage("r", 2)])])
    await single("podman-root-only", podman: true, lists: [[container("u", running: false)], [container("r")]], stats: [.success([usage("r", 2)])])
    await single("empty", lists: [[]])
    await single("stopped", lists: [[container("a", running: false)]])
    await single("stats-failed", lists: [[container("a")]], stats: [.failure(refused)])
    await single("tab-inactive", lists: [[container("a")]]) { $0.dockerTabActive = false }
    await single("paused", lists: [[container("a")]]) { $0.featurePollCoordinator.isPaused = true }

    for (label, answer) in [("success", .success([usage("a", 1)])), ("error", .failure(refused))]
        as [(String, Result<[DockerContainerStats], any Error>)]
    {
        await ended("cancelled-\(label)", answer: answer) { $1.cancel() }
        await ended("switched-\(label)", answer: answer) { model, _ in model.selectedServerID = UUID() }
        await ended("held-\(label)", answer: answer) { model, _ in model.sshClient.held = [model.hostConfig.id] }
    }
    """#

    private func expectLines(_ expected: [String]) throws {
        let lines = try Self.output.get()
        for line in expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func lateStatisticsDoNotReplaceThoseOfANewerRefresh() throws {
        try expectLines([
            "late-success stats=b:2.0 error=none same=true results=success,success list=[\"b\"] busy=false",
            "late-error stats=b:2.0 error=none same=true results=success,success list=[\"b\"] busy=false",
            "late-success-after-error stats=old:9.0 error=statistics failed same=true results=success,success list=[\"b\"] busy=false",
        ])
    }

    @Test(.timeLimit(.minutes(5)))
    func anObsoleteRefreshStartsNoFurtherRead() throws {
        try expectLines([
            "root-pass stats=r2:3.0,u2:2.0 error=none more-reads=0",
            "root-order list-user list-sudo stats-user list-user list-sudo stats-user stats-sudo",
        ])
    }

    @Test(.timeLimit(.minutes(5)))
    func aSingleRefreshReadsEachOwnerOnce() throws {
        try expectLines([
            "docker stats=a:1.0 error=none dated=true asked=list-user stats-user result=success",
            "podman stats=r:2.0,u:1.0 error=none dated=true asked=list-user list-sudo stats-user stats-sudo result=success",
            "podman-root-only stats=r:2.0 error=none dated=true asked=list-user list-sudo stats-sudo result=success",
            "empty stats= error=none dated=true asked=list-user result=success",
            "stopped stats= error=none dated=true asked=list-user result=success",
            "stats-failed stats=old:9.0 error=statistics failed dated=false asked=list-user stats-user result=success",
            "tab-inactive stats=old:9.0 error=none dated=false asked=list-user result=success",
            "paused stats=old:9.0 error=none dated=false asked=list-user result=success",
        ])
    }

    @Test(.timeLimit(.minutes(5)))
    func anEndedRequestShowsNothing() throws {
        try expectLines(["cancelled", "switched", "held"].flatMap { end in
            ["success", "error"].map { "\(end)-\($0) stats= error=none dated=false" }
        })
    }
}
