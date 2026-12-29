import Foundation
import Testing

/// The first overview of a new server shows what onboarding read (issue #137). The app's own prefetch, fast poll,
/// parsers and value models, and the onboarding functions that decide whether a prefetch is applied, are cut from
/// their source and run on synthetic output; only stored state, the connection and the stores are stand-ins.
struct OnboardingPrefetchRuntimeTests {
    static let output: Result<[String], any Error> = Result {
        func decl(_ start: String, in path: String) throws -> String {
            try ConnectionLifecycleRuntimeTests.declaration(start, in: path)
        }
        let parsers = try SourceHarness.text("Nodex/Services/SSH/Parsers/Parsers.swift")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("import ") }
            .joined(separator: "\n")
        // The value types only: the rest of the file needs the Keychain.
        let allModels = try SourceHarness.text("Nodex/Models/Models.swift")
        guard let start = allModels.range(of: "\nenum AuthMethod"),
            let end = allModels.range(of: "\n// MARK: - Action Types")
        else { throw SourceHarnessError.compileFailed("the value types moved in Models.swift") }
        let polling = "Nodex/App/AppViewModel+Polling.swift"
        let onboarding = "Nodex/UI/Screens/Onboarding/OnboardingView.swift"
        let coordinator = "Nodex/UI/Screens/Onboarding/ServerSetupCoordinator.swift"
        let draft = "Nodex/UI/Screens/Onboarding/ServerDraft.swift"
        let program = """
            import Foundation
            import NodexCore
            \(allModels[start.lowerBound..<end.lowerBound])
            \(parsers)
            \(try decl("struct ServerDraft {", in: draft))
            \(try decl("enum ServerInputNormalizer {", in: draft))
            @MainActor
            \(try decl("final class ServerSetupPrefetch<", in: coordinator))
            \(standIns)
            \(SourceHarness.waitUntil)
            extension PollingService {
            \(try decl("nonisolated static func rateAwareNetwork(", in: "Nodex/App/PollingService.swift"))
            \(try decl("nonisolated static func keepingRates(", in: "Nodex/App/PollingService.swift"))
            }
            extension MonitoringService {
            \(try decl("func parseFastPoll(", in: "Nodex/Models/Stores/Stores.swift"))
            }
            extension AppViewModel {
            \(try decl("struct OnboardingPrefetch {", in: "Nodex/App/AppViewModel.swift"))
            \(try decl("static func makeEmptyOverview(", in: "Nodex/App/AppViewModel+Helpers.swift"))
            \(try decl("func overviewFromSnapshot(", in: "Nodex/App/AppViewModel+Helpers.swift"))
            \(try decl("func applyFastPollResult(", in: polling))
            \(try decl("func prefetchOnboardingData(", in: polling))
            \(try decl("func applyOnboardingPrefetch(", in: polling))
            }
            extension OnboardingFlow {
            \(try decl("private func apply(_ prefetch:", in: onboarding))
            \(try decl("private func startPrefetch(", in: onboarding).replacingOccurrences(of: "private func", with: "func"))
            \(try decl("private func completeOnboarding(", in: onboarding).replacingOccurrences(of: "private func", with: "func"))
            }
            \(scenarios)
            """
        let result = try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
        return result.split(whereSeparator: \.isNewline).map(String.init)
    }

    static let standIns = #"""
    struct Logger: Sendable {
        static let ssh = Logger()
        func debug(_ message: String) {}
        func warning(_ message: String) {}
    }
    struct ServerSetupResult { let server: HostConfig }
    // Only the credentialless identity is used here. Credential digests are covered by OnboardingTestedCapabilitiesTests.
    struct ServerSetupTestIdentity: Equatable {
        let host: String
        let port: Int
        let username: Data

        init(draft: ServerDraft) {
            precondition(draft.authChoice == .none)
            host = draft.normalizedHost
            port = ServerInputNormalizer.clampedPort(draft.port)
            username = Data(draft.normalizedUsername.utf8)
        }
    }
    struct PrivateSSHSession { func close() {} }
    /// Holds a prefetch open until `release`, once closed.
    @MainActor final class Gate {
        private var waiting: CheckedContinuation<Void, Never>?
        private(set) var isOpen = true
        var isHolding: Bool { waiting != nil }
        func close() { isOpen = false }
        func pass() async {
            if !isOpen { await withCheckedContinuation { waiting = $0 } }
        }
        func release() { isOpen = true; waiting?.resume(); waiting = nil }
    }
    struct MonitoringService: Sendable {
        let raw: String
        let gate: Gate
        func fetchFastPollDirect(
            host: HostConfig, previousCPUSummary: CPUSummary?, previousNetDevRaw: String?
        ) async throws -> (SystemSnapshot, CPUSummary, Double?, String) {
            await gate.pass()
            return parseFastPoll(
                raw: raw, previousCPUSummary: previousCPUSummary, previousNetDevRaw: previousNetDevRaw, interval: 1)
        }
        func fetchPublicIPDirect(host: HostConfig) async throws -> String? { nil }
    }
    @MainActor final class PollingService {
        var previousNetDevRaw: String?
        var lastSlowPollDate: Date?
    }
    @MainActor final class AppViewModel {
        let pollingService = PollingService()
        var servers: [HostConfig] = []
        var selectedServerID: UUID?
        var hostConfig: HostConfig { servers.first { $0.id == selectedServerID }! }
        var overview = AppViewModel.makeEmptyOverview()
        var network: [NetworkInterfaceSample] = []
        var temperatures = SystemTemperatures()
        var cpuHistory: [ChartSample] = []
        var previousCPUSummary: CPUSummary?
        var lastFastPollDate: Date?
        var lastUpdated: Date?
        var isNetworkStreaming = false
        var lastNetworkFrameAt: Date?
        var capabilities: ServerCapabilities?
        var capabilitiesReady = false
        var capabilityDetectionError: String?
        func mayApplyResult(for id: UUID) -> Bool { selectedServerID == id }
        func recordPublicIPResult(_ ip: String?, at date: Date) {}
        func persistMetricSnapshot(
            fullSnapshot: SystemSnapshot, cpuUsage: Double?, freshTemperature: Double?, now: Date, serverID: UUID
        ) {}
    }
    @MainActor final class OnboardingFlow {
        let viewModel: AppViewModel
        var draft = ServerDraft.prefilled()
        var onboardingPrefetch: ServerSetupPrefetch<AppViewModel.OnboardingPrefetch>?
        var onboardingPrefetchTask: Task<Void, Never>?
        var didCompleteOnboarding = false
        /// The view adds and selects the server here.
        lazy var onComplete: (ServerSetupResult) -> Bool = { [viewModel] result in
            viewModel.servers.append(result.server)
            viewModel.selectedServerID = result.server.id
            return true
        }
        init(_ viewModel: AppViewModel) { self.viewModel = viewModel }
    }
    """#

    static let scenarios = #"""
    func answer(_ zones: String) -> String { "[CPU_STAT]\ncpu 100 0 100 800 0 0 0 0 0 0\n[THERMAL]\n\(zones)\n" }
    func host(_ name: String) -> HostConfig {
        HostConfig(
            id: UUID(), displayName: name, hostname: name, port: 22, username: "demo",
            pollIntervalSeconds: 5, alertLookbackMinutes: 60)
    }
    func old(_ celsius: Double) -> TemperatureReading {
        TemperatureReading(
            id: "old", sensorName: "old", label: "old", currentCelsius: celsius, highCelsius: nil, criticalCelsius: nil,
            observedAt: Date(timeIntervalSince1970: 1_000))
    }
    func text(_ reading: TemperatureReading?) -> String { reading.map { "\($0.id)/\($0.currentCelsius)" } ?? "none" }
    @MainActor func show(_ label: String, _ model: AppViewModel) {
        print("\(label) overview=\(text(model.overview.cpuTemperature)) same=\(model.overview.cpuTemperature == model.temperatures.cpu)")
    }
    @MainActor func livePoll(_ model: AppViewModel, _ zones: String, at date: Date) async {
        let read = MonitoringService(raw: answer(zones), gate: Gate())
            .parseFastPoll(raw: answer(zones), previousCPUSummary: nil, previousNetDevRaw: nil, interval: 1)
        await model.applyFastPollResult(
            for: model.selectedServerID!, snapshot: read.0, cpuSummary: read.1, tempReading: read.2,
            netDevRaw: read.3, fastStart: date)
    }
    @MainActor func start(_ flow: OnboardingFlow, _ server: HostConfig, _ zones: String, _ gate: Gate) {
        flow.draft.host = server.hostname
        flow.draft.port = server.port
        flow.draft.username = server.username
        flow.draft.authChoice = .none
        let prefetch = ServerSetupPrefetch<AppViewModel.OnboardingPrefetch>(testedFor: ServerSetupTestIdentity(draft: flow.draft))
        flow.onboardingPrefetch = prefetch
        flow.startPrefetch(
            prefetch, for: server, on: PrivateSSHSession(), using: MonitoringService(raw: answer(zones), gate: gate),
            capabilities: ServerCapabilities())
    }

    @MainActor func readings() async {
        for (label, zones, previous) in [
            ("no-previous", "cpu-thermal:42000", nil), ("other-server", "cpu-thermal:42000", old(77)),
            ("absent", "", nil), ("absent-other-server", "", old(77)),
        ] as [(String, String, TemperatureReading?)] {
            let model = AppViewModel()
            model.temperatures.cpu = previous
            let flow = OnboardingFlow(model)
            let before = Date()
            start(flow, host("new.example"), zones, Gate())
            await flow.onboardingPrefetchTask!.value
            _ = flow.completeOnboarding(with: ServerSetupResult(server: host("new.example")))
            show(label, model)
            if let shown = model.overview.cpuTemperature { print("\(label) fresh=\(shown.observedAt >= before)") }
        }
    }

    @MainActor func orders() async {
        // The live poll of the saved server ends first; the older prefetch must not replace it.
        do {
            let model = AppViewModel(), flow = OnboardingFlow(model), gate = Gate(), server = host("new.example")
            gate.close()
            start(flow, server, "cpu-thermal:42000", gate)
            _ = flow.completeOnboarding(with: ServerSetupResult(server: server))
            await waitUntil("the prefetch is held") { gate.isHolding }
            await livePoll(model, "cpu-thermal:55000", at: Date())
            gate.release()
            await flow.onboardingPrefetchTask!.value
            show("live-first", model)
        }
        // The prefetch ends after Continue, and a live poll follows; one without a reading keeps the last one.
        do {
            let model = AppViewModel(), flow = OnboardingFlow(model), gate = Gate(), server = host("new.example")
            gate.close()
            start(flow, server, "cpu-thermal:42000", gate)
            _ = flow.completeOnboarding(with: ServerSetupResult(server: server))
            show("continue-first", model)
            gate.release()
            await flow.onboardingPrefetchTask!.value
            show("prefetch-first", model)
            let read = model.temperatures.cpu
            await livePoll(model, "", at: Date())
            print("live-without-reading kept=\(read != nil && model.overview.cpuTemperature == read)")
            await livePoll(model, "cpu-thermal:55000", at: Date())
            show("live-second", model)
        }
        // A cancelled prefetch, and one whose server is no longer the selected one, change nothing.
        for label in ["cancelled", "other-selected"] {
            let model = AppViewModel(), flow = OnboardingFlow(model), gate = Gate(), server = host("new.example")
            gate.close()
            start(flow, server, "cpu-thermal:42000", gate)
            _ = flow.completeOnboarding(with: ServerSetupResult(server: server))
            if label == "cancelled" {
                flow.onboardingPrefetchTask!.cancel()
            } else {
                let other = host(server.hostname)
                model.servers.append(other)
                model.selectedServerID = other.id
                model.temperatures.cpu = old(77)
                model.overview.cpuTemperature = old(77)
            }
            gate.release()
            await flow.onboardingPrefetchTask!.value
            show(label, model)
        }
    }

    await readings()
    await orders()
    """#

    private func expectLines(_ expected: [String]) throws {
        let lines = try Self.output.get()
        for line in expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func theFirstOverviewShowsTheReadingOfOnboarding() throws {
        try expectLines([
            "no-previous overview=cpu-thermal/42.0 same=true", "no-previous fresh=true",
            "other-server overview=cpu-thermal/42.0 same=true", "other-server fresh=true",
        ])
    }

    @Test(.timeLimit(.minutes(5)))
    func anAbsentReadingStaysAbsent() throws {
        try expectLines(["absent overview=none same=true", "absent-other-server overview=none same=true"])
    }

    @Test(.timeLimit(.minutes(5)))
    func theNewestReadingStaysInEitherOrder() throws {
        try expectLines([
            "live-first overview=cpu-thermal/55.0 same=true",
            "continue-first overview=none same=true", "prefetch-first overview=cpu-thermal/42.0 same=true",
            "live-without-reading kept=true", "live-second overview=cpu-thermal/55.0 same=true",
        ])
    }

    @Test(.timeLimit(.minutes(5)))
    func aCancelledOrForeignPrefetchChangesNothing() throws {
        try expectLines([
            "cancelled overview=none same=true", "other-selected overview=old/77.0 same=true",
        ])
    }
}
