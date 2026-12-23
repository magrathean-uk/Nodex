import Foundation
import Testing

/// Issue #26 items 7 and 11 (D94): a host whose CPU temperature comes only from lm-sensors shows it. The
/// app's own fetchSensorsTemperatureIfNeeded, mayApplyResult, resetConnectionState and PollingService.reset
/// are cut from their source by name and run against a fake read-only temperature fetch; only stored state
/// and the collaborators outside them are stand-ins. pollOnce itself needs the whole app, so the call site
/// is a source check (comments stripped).
struct SensorsPollRuntimeTests {
    static let members: [(String, String)] = [
        ("Nodex/App/AppViewModel+Polling.swift", "func fetchSensorsTemperatureIfNeeded("),
        ("Nodex/App/AppViewModel+Connection.swift", "func mayApplyResult("),
        ("Nodex/App/AppViewModel+Connection.swift", "func resetConnectionState("),
    ]

    static let output: Result<[String], any Error> = Result {
        func decl(_ start: String, in path: String) throws -> String {
            try ConnectionLifecycleRuntimeTests.declaration(start, in: path)
        }
        let members = try Self.members.map { try decl($0.1, in: $0.0) }.joined(separator: "\n\n")
        let models = try [
            "enum TemperatureStatus", "struct TemperatureReading", "struct SystemTemperatures",
        ].map { try decl($0, in: "Nodex/Models/Models.swift") }.joined(separator: "\n\n")
        let reset = try decl("func reset() {", in: "Nodex/App/PollingService.swift")
        let program = prelude(models: models, reset: reset) + "\nextension AppViewModel {\n" + members + "\n}\n" + scenarios
        let output = try SourceHarness.run(sourceFiles: [], program: program)
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    static func prelude(models: String, reset: String) -> String {
        #"""
        import Foundation
        \#(models)

        struct HostConfig: Equatable, Sendable { var id = UUID() }
        struct OverviewMetrics { var cpuTemperature: TemperatureReading? }
        struct CPUSummary {}
        enum ConnectionQuality { case unknown }
        struct StubClient { func isHeld(_ id: UUID) -> Bool { false } }

        @MainActor final class PollingState {
            var previousCPUSummary: CPUSummary?
            var previousNetDevRaw: String?
            var previousDiskstatsRaw: String?
            var lastSlowPollDate: Date?
            var lastPublicIPUpdated: Date?
            var sensorsFallbackSettledServerID: UUID?
            var sensorsSourceServerID: UUID?
            \#(reset)
        }

        struct SensorsFailure: Error {}
        @MainActor final class FakeMonitoring {
            var calls = 0
            var outcome: () throws -> SystemTemperatures = { SystemTemperatures() }
            var duringFetch: () -> Void = {}
            func fetchTemperatures(host: HostConfig) async throws -> SystemTemperatures {
                calls += 1
                duringFetch()
                return try outcome()
            }
        }

        @MainActor final class AppViewModel {
            let sshClient = StubClient()
            let monitoringService = FakeMonitoring()
            let pollingService = PollingState()
            var selectedServerID: UUID?
            var temperatures = SystemTemperatures()
            var overview = OverviewMetrics()
            var consecutiveFailures = 0
            var reconnectAttempt = 0
            var isReconnecting = false
            var reconnectDeadline: Date?
            var latencyHistory: [TimeInterval] = []
            var connectionQuality: ConnectionQuality = .unknown
            var hasConnectedOnce = false
            var previousCPUSummary: CPUSummary?
            var lastFastPollDate: Date?
            var capabilities: Int?
            var capabilitiesReady = false
            var capabilityDetectionError: String?
            var storedTemperatures: [Double] = []
            func persistSlowReadings(
                rootUsed: Int64?, rootTotal: Int64?, temperature: Double?, now: Date = Date(), serverID: UUID
            ) {
                guard selectedServerID == serverID, rootUsed == nil, rootTotal == nil, let temperature else { return }
                storedTemperatures.append(temperature)
            }
        }
        """#
    }

    static let scenarios = #"""

    func reading(_ id: String, _ celsius: Double) -> TemperatureReading {
        TemperatureReading(id: id, sensorName: id, label: id, currentCelsius: celsius, highCelsius: nil, criticalCelsius: nil)
    }
    @MainActor func makeModel() -> (AppViewModel, HostConfig) {
        let model = AppViewModel()
        let host = HostConfig()
        model.selectedServerID = host.id
        return (model, host)
    }
    func sensors(cpu: Double?) -> SystemTemperatures {
        var temps = SystemTemperatures()
        if let cpu { temps.cpu = reading("coretemp-Package", cpu) }
        temps.all = [reading("coretemp-Core 0", 51), reading("nvme-Composite", 38)]
        return temps
    }

    @MainActor func scenarios() async {
        // 1. sensors-only host: no static reading, the fetch supplies the CPU temperature.
        do {
            let (model, host) = makeModel()
            model.monitoringService.outcome = { sensors(cpu: 61) }
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            print("only-cpu=\(model.temperatures.cpu?.currentCelsius ?? -1)")
            print("only-overview=\(model.overview.cpuTemperature?.currentCelsius ?? -1)")
            print("only-all=\(model.temperatures.all.count)")
            // Sensors is now the source: a later slow poll refreshes the reading (D98).
            model.monitoringService.outcome = { sensors(cpu: 63) }
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            print("only-calls=\(model.monitoringService.calls) refreshed=\(model.temperatures.cpu?.currentCelsius ?? -1)")
            // One empty answer keeps the last reading and is asked again next time.
            model.monitoringService.outcome = { SystemTemperatures() }
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            model.monitoringService.outcome = { sensors(cpu: 64) }
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            print("only-after-empty calls=\(model.monitoringService.calls) cpu=\(model.temperatures.cpu?.currentCelsius ?? -1)")
            print("only-stored=\(model.storedTemperatures)")
        }
        // 2. an empty result (no sensors, NO_SENSORS) or an error is asked once per connection.
        do {
            let (model, host) = makeModel()
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            print("empty-calls=\(model.monitoringService.calls) cpu=\(model.temperatures.cpu == nil ? "none" : "set")")
            // A new connection (not a preserved prefetch) asks again; a preserved one does not.
            model.resetConnectionState(preservingPrefetch: true)
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            print("empty-after-preserved-reset=\(model.monitoringService.calls)")
            model.resetConnectionState()
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            print("empty-after-reset=\(model.monitoringService.calls)")
        }
        do {
            let (model, host) = makeModel()
            model.monitoringService.outcome = { throw SensorsFailure() }
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            print("error-calls=\(model.monitoringService.calls) cpu=\(model.temperatures.cpu == nil ? "none" : "set")")
        }
        // 3. a CPU reading from the static poll is never fetched over or overwritten.
        do {
            let (model, host) = makeModel()
            model.temperatures.cpu = reading("cpu-thermal", 44)
            model.monitoringService.outcome = { sensors(cpu: 90) }
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            print("static-calls=\(model.monitoringService.calls) cpu=\(model.temperatures.cpu?.currentCelsius ?? -1)")
        }
        do {
            // The static reading lands while the fetch is in flight: it stays, the rest is merged.
            let (model, host) = makeModel()
            model.monitoringService.outcome = { sensors(cpu: 90) }
            model.monitoringService.duringFetch = { model.temperatures.cpu = reading("cpu-thermal", 44) }
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            print("raced-cpu=\(model.temperatures.cpu?.currentCelsius ?? -1) all=\(model.temperatures.all.count)")
            // The static poll stays the source: no further sensors fetch.
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            print("raced-calls=\(model.monitoringService.calls)")
            print("raced-stored=\(model.storedTemperatures)")
        }
        // 5. a result with no CPU reading (GPU or other sensors only) is merged once, never becomes the CPU
        // source and never clears a CPU reading; it settles the fallback.
        do {
            let (model, host) = makeModel()
            var gpuOnly = SystemTemperatures()
            gpuOnly.gpu = reading("amdgpu-edge", 66)
            gpuOnly.all = [reading("amdgpu-edge", 66)]
            model.monitoringService.outcome = { gpuOnly }
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            print("gpuonly-calls=\(model.monitoringService.calls) cpu=\(model.temperatures.cpu == nil ? "none" : "set") gpu=\(model.temperatures.gpu?.currentCelsius ?? -1) source=\(model.pollingService.sensorsSourceServerID == nil ? "none" : "set") settled=\(model.pollingService.sensorsFallbackSettledServerID != nil)")
        }
        do {
            let (model, host) = makeModel()
            model.monitoringService.outcome = { sensors(cpu: 61) }
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            var gpuOnly = SystemTemperatures()
            gpuOnly.gpu = reading("amdgpu-edge", 66)
            model.monitoringService.outcome = { gpuOnly }
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            print("gpuonly-after-cpu cpu=\(model.temperatures.cpu?.currentCelsius ?? -1) overview=\(model.overview.cpuTemperature?.currentCelsius ?? -1) gpu=\(model.temperatures.gpu?.currentCelsius ?? -1) source=\(model.pollingService.sensorsSourceServerID != nil)")
            // It stays the source: the next slow poll still asks.
            model.monitoringService.outcome = { sensors(cpu: 62) }
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            print("gpuonly-recovered cpu=\(model.temperatures.cpu?.currentCelsius ?? -1) calls=\(model.monitoringService.calls)")
            print("gpuonly-stored=\(model.storedTemperatures)")
        }
        // 4. a result for a server that is no longer selected is dropped and does not settle the next one.
        do {
            let (model, host) = makeModel()
            model.monitoringService.outcome = { sensors(cpu: 70) }
            model.monitoringService.duringFetch = { model.selectedServerID = UUID() }
            await model.fetchSensorsTemperatureIfNeeded(for: host)
            print("stale-cpu=\(model.temperatures.cpu == nil ? "none" : "set") settled=\(model.pollingService.sensorsFallbackSettledServerID == nil)")
        }
    }
    await scenarios()
    """#

    @Test(.timeLimit(.minutes(5)))
    func sensorsOnlyHostShowsItsCPUTemperature() throws {
        let lines = try Self.output.get()
        for expected in ["only-cpu=61.0", "only-overview=61.0", "only-all=2", "only-calls=2 refreshed=63.0", "only-after-empty calls=4 cpu=64.0"] {
            #expect(lines.contains(expected), "missing \(expected) in \(lines)")
        }
    }

    /// Only a CPU reading that sensors supplied just now reaches History: not one kept from an earlier poll
    /// (an empty or GPU-only answer) and not the static poll's, which that poll stores itself.
    @Test(.timeLimit(.minutes(5)))
    func everyFreshSensorsReadingIsStoredOnce() throws {
        let lines = try Self.output.get()
        for expected in ["only-stored=[61.0, 63.0, 64.0]", "gpuonly-stored=[61.0, 62.0]", "raced-stored=[]"] {
            #expect(lines.contains(expected), "missing \(expected) in \(lines)")
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func emptyOrFailedFetchIsNotRetriedUntilANewConnection() throws {
        let lines = try Self.output.get()
        for expected in [
            "empty-calls=1 cpu=none", "empty-after-preserved-reset=1", "empty-after-reset=2", "error-calls=1 cpu=none",
        ] {
            #expect(lines.contains(expected), "missing \(expected) in \(lines)")
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func aResultWithoutACPUReadingNeverBecomesTheCPUSource() throws {
        let lines = try Self.output.get()
        for expected in [
            "gpuonly-calls=1 cpu=none gpu=66.0 source=none settled=true",
            "gpuonly-after-cpu cpu=61.0 overview=61.0 gpu=66.0 source=true",
            "gpuonly-recovered cpu=62.0 calls=3",
        ] {
            #expect(lines.contains(expected), "missing \(expected) in \(lines)")
        }
    }

    @Test(.timeLimit(.minutes(5)))
    func staticCPUReadingIsNeverOverwrittenAndStaleResultsAreDropped() throws {
        let lines = try Self.output.get()
        for expected in [
            "static-calls=0 cpu=44.0", "raced-cpu=44.0 all=2", "raced-calls=1", "stale-cpu=none settled=true",
        ] {
            #expect(lines.contains(expected), "missing \(expected) in \(lines)")
        }
    }

    /// pollOnce needs the whole app, so the call site is checked in the source: after the static result is
    /// applied, inside the same do block; the dead refreshTemperatures is gone.
    @Test
    func slowPollCallsTheSensorsFallbackAfterTheStaticResult() throws {
        func code(_ path: String) throws -> String {
            try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { line -> String in
                    var s = String(line)
                    if let r = s.range(of: "//") { s = String(s[..<r.lowerBound]) }
                    return s
                }
                .joined(separator: "\n")
        }
        let polling = try code("Nodex/App/AppViewModel+Polling.swift")
        let apply = try #require(polling.range(of: "applyStaticPollEnrichment(parsed: parsed, for: config.id)"))
        let call = try #require(polling.range(of: "await fetchSensorsTemperatureIfNeeded(for: config)"))
        #expect(apply.upperBound <= call.lowerBound)
        #expect(polling[apply.upperBound..<call.lowerBound].allSatisfy { $0.isWhitespace })
        #expect(!polling.contains("refreshTemperatures"))
        // The sensors await can outlive the poll (endpoint edit, server switch, cancel): nothing starts or
        // replaces the public-IP task until the poll is rechecked.
        let publicIP = try #require(polling.range(of: "publicIPTask?.cancel()"))
        let between = polling[call.upperBound..<publicIP.lowerBound]
        #expect(between.contains("mayApplyResult(for: config.id)"))
        #expect(between.contains("Task.isCancelled"))
        // A static poll that produced a CPU reading takes the source back to thermal.
        let thermal = try #require(polling.range(of: "if let temp = parsed.thermalTemp {"))
        let thermalBody = polling[thermal.upperBound...].prefix(900)
        #expect(thermalBody.contains("sensorsSourceServerID = nil"))
    }
}
