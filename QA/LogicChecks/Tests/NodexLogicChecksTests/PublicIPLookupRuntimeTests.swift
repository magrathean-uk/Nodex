import Foundation
import Testing

/// One lookup of the public address at a time. Runs the app's own seedPublicIPIfNeeded, lookUpPublicIP,
/// cancelAllTasks, pollOnce, performPollOnce and refreshMetricsNow, cut from their files by name, against a fake
/// server whose lookups wait until the scenario answers them. No outside service is asked.
struct PublicIPLookupRuntimeTests {
    private static let prelude = #"""
        import NodexCore

        struct HostConfig: Sendable { var id = UUID(); var publicIPEnabled = true }
        struct SSHClient { var held = false; func isHeld(_ serverID: UUID) -> Bool { held } }
        struct Logger { func info(_ text: String) {}; func warning(_ text: String) {} }
        let logger = Logger()
        #if os(Linux)
        extension Foundation.ProcessInfo { var isLowPowerModeEnabled: Bool { false } }
        #endif
        enum ConnectionState { case disconnected, connected }
        enum SSHError: Error { case hostKeyMismatch, hostKeyNotTrusted, hostKeyStoreFailed, other }
        struct HostKeyHoldRefusal: Error {}
        struct LookupFailed: LocalizedError { var errorDescription: String? { "lookup failed" } }
        struct StaticPollResult: Sendable {}
        enum Parsers { static func parseStaticPollSections(raw: String) -> StaticPollResult { StaticPollResult() } }
        struct Overview { var volumesIncomplete = false }

        @MainActor final class FakeMonitoring {
            var lookups: [CheckedContinuation<String?, any Error>] = []
            func fetchPublicIPDirect(host: HostConfig) async throws -> String? {
                try await withCheckedThrowingContinuation { lookups.append($0) }
            }
            func fetchFastPollRaw(host: HostConfig) async throws -> String { "" }
            func fetchStaticPollRaw(host: HostConfig) async throws -> String { "" }
            func parseFastPoll(
                raw: String, previousCPUSummary: Double?, previousNetDevRaw: String?, interval: TimeInterval
            ) -> (Int, Double, Double?, String, String) { (0, 0, nil, "", "") }
        }
        @MainActor final class PollingState {
            var previousNetDevRaw: String?
            var lastSlowPollDate: Date?
            var lastPublicIPUpdated: Date?
            var slowPollIsDue = false
            func shouldRunSlowPoll(now: Date) -> Bool { slowPollIsDue }
        }
        struct Check { let task: Task<Void, Never> }
        extension AppViewModel { var asked: Int { monitoringService.lookups.count } }

        @MainActor final class AppViewModel {
            var sshClient = SSHClient()
            let monitoringService = FakeMonitoring()
            let pollingService = PollingState()
            var hostConfig = HostConfig()
            var selectedServerID: UUID?
            var connectionState = ConnectionState.connected
            let isDemoMode = false
            var isSceneActive = true
            var overview = Overview()
            var lastUpdated: Date?
            var previousCPUSummary: Double?
            var lastFastPollDate: Date?
            var lastPollInterval: TimeInterval = 2
            var configuredPollInterval: TimeInterval { 2 }
            var publicIP: String?
            var publicIPRecord = PublicIPRecord()
            var records: [String] = []
            var publicIPTask: Task<Void, Never>?
            var publicIPTaskToken = UUID()
            var inFlightPollOnceTask: Task<Void, Error>?
            var inFlightPollOnceToken = UUID()
            var connectionAttemptToken = UUID()
            // What cancelAllTasks ends besides the lookup.
            var pollTask, heartbeatTask, servicesSeedTask, networkStreamTask: Task<Void, Never>?
            var pollTaskToken = UUID(), servicesSeedTaskToken = UUID()
            var capabilitiesCheck, alertsRead: Check?
            struct Polls { func cancelAll() {} }
            let featurePollCoordinator = Polls()
            func cancelReconnectAttempt() {}
            func stopNetworkStreaming() async {}

            init() { selectedServerID = hostConfig.id }
            func applyFastPollResult(
                for id: UUID, snapshot: Int, cpuSummary: Double, tempReading: Double?, netDevRaw: String, fastStart: Date
            ) async { lastUpdated = Date() }
            func applyStaticPollEnrichment(parsed: StaticPollResult, for id: UUID) {}
            func fetchSensorsTemperatureIfNeeded(for config: HostConfig) async {}
            func handlePollError(_ error: any Error, serverID: UUID) {}
            func stopForHostKeyFailure(_ error: any Error, serverID: UUID) -> Bool { false }
            func pollDemoOnce() async {}
            func clearPublicIP() { publicIP = nil; publicIPRecord = PublicIPRecord() }
            func recordPublicIPResult(_ ip: String?, at date: Date) {
                records.append(ip ?? "failure")
                publicIPRecord.record(result: ip, at: date)
                publicIP = publicIPRecord.address
                pollingService.lastPublicIPUpdated = date
            }
        }

        """#

    private static let scenarios = #"""

        @MainActor func settle() async { try? await Task.sleep(nanoseconds: 50_000_000) }
        @MainActor func answer(_ model: AppViewModel, _ index: Int, _ address: String?) async {
            guard index < model.asked else { return }
            if let address {
                model.monitoringService.lookups[index].resume(returning: address)
            } else {
                model.monitoringService.lookups[index].resume(throwing: LookupFailed())
            }
            await settle()
        }
        @MainActor func show(_ label: String, _ model: AppViewModel, _ more: String = "") {
            print("\(label) asked=\(model.asked) address=\(model.publicIP ?? "none") records=\(model.records)"
                + " failed=\(model.publicIPRecord.lastAttemptFailed) running=\(model.publicIPTask != nil) \(more)")
        }

        Task { @MainActor in
            // After a connect: the lookup runs while a slow poll is due and the user refreshes twice.
            do {
                let model = AppViewModel()
                model.seedPublicIPIfNeeded(for: model.hostConfig)
                await waitUntil("the seed asks") { model.asked == 1 }
                model.pollingService.slowPollIsDue = true
                try? await model.performPollOnce()
                let refreshes = [0, 1].map { _ in Task { await model.refreshMetricsNow() } }
                await settle()
                show("connect", model)
                await answer(model, 0, "192.0.2.1")
                // Any further request answers last, with a failure.
                for index in 1..<max(1, model.asked) { await answer(model, index, nil) }
                show("connect-answered", model, "\(await refreshes[0].value) \(await refreshes[1].value)")
                _ = await model.refreshMetricsNow()
                show("cached", model)
            }
            // The poll of a refresh starts the lookup: the refresh waits for it, also when it fails.
            for (label, result) in [("refresh", "192.0.2.2"), ("refresh-failed", nil)] as [(String, String?)] {
                let model = AppViewModel()
                model.pollingService.slowPollIsDue = true
                var ended = false
                let refresh = Task { let feedback = await model.refreshMetricsNow(); ended = true; return feedback }
                await waitUntil("the refresh asks") { model.asked > 0 }
                await settle()
                show(label, model, "ended=\(ended)")
                for index in (0..<model.asked).reversed() { await answer(model, index, index == 0 ? result : "192.0.2.99") }
                show("\(label)-answered", model, "\(await refresh.value)")
                guard result == nil else { continue }
                // An automatic lookup waits longer after a failure. The user's refresh asks again.
                try? await model.performPollOnce()
                await settle()
                show("interval", model)
                let retry = Task { await model.refreshMetricsNow() }
                await settle()
                await answer(model, model.asked - 1, "192.0.2.3")
                show("retry", model, "\(await retry.value)")
            }
            // Switched off, or in the background, no poll asks; switched off, no refresh does.
            do {
                let model = AppViewModel()
                model.pollingService.slowPollIsDue = true
                model.hostConfig.publicIPEnabled = false
                model.seedPublicIPIfNeeded(for: model.hostConfig)
                _ = await model.refreshMetricsNow()
                model.hostConfig.publicIPEnabled = true
                model.isSceneActive = false
                try? await model.performPollOnce()
                await settle()
                show("off", model)
            }
            // A refresh is given up while it waits: it ends at once, and the lookup goes on for the next refresh.
            do {
                let model = AppViewModel()
                let refresh = Task { await model.refreshMetricsNow() }
                await waitUntil("the refresh asks") { model.asked == 1 }
                await settle()
                refresh.cancel()
                show("cancelled", model, "\(await refresh.value)")
                let next = Task { await model.refreshMetricsNow() }
                await settle()
                await answer(model, 0, "192.0.2.6")
                show("cancelled-next", model, "\(await next.value)")
            }
            // Another server is selected while a refresh waits: it asks for itself, and the late answer is dropped.
            do {
                let model = AppViewModel()
                let refresh = Task { await model.refreshMetricsNow() }
                await waitUntil("the refresh asks") { model.asked == 1 }
                model.cancelAllTasks()
                model.hostConfig = HostConfig()
                model.selectedServerID = model.hostConfig.id
                model.seedPublicIPIfNeeded(for: model.hostConfig)
                await waitUntil("the next server is asked") { model.asked == 2 }
                await answer(model, 0, "192.0.2.4")
                show("switched", model, "\(await refresh.value)")
                await answer(model, 1, "192.0.2.5")
                show("switched-answered", model)
            }
            exit(0)
        }
        dispatchMain()
        """#

    /// Members of the view model that take part. `lookUpPublicIP` is the only place that asks.
    private static let members: [(String, String)] = [
        ("func mayApplyResult(", "Nodex/App/AppViewModel+Connection.swift"),
        ("func seedPublicIPIfNeeded(", "Nodex/App/AppViewModel+Connection.swift"),
        ("func lookUpPublicIP(", "Nodex/App/AppViewModel+Connection.swift"),
        ("func waitForPublicIP(", "Nodex/App/AppViewModel+Connection.swift"),
        ("func cancelAllTasks()", "Nodex/App/AppViewModel+Connection.swift"),
        ("func performPollOnce()", "Nodex/App/AppViewModel+Polling.swift"),
        ("func pollOnce()", "Nodex/App/AppViewModel+Polling.swift"),
        ("func refreshMetricsNow()", "Nodex/App/AppViewModel+Polling.swift"),
    ]

    @Test(.timeLimit(.minutes(5)))
    func overlappingRequestsShareOneLookup() throws {
        let members = try Self.members.map { try ConnectionLifecycleRuntimeTests.declaration($0.0, in: $0.1) }
        let program = Self.prelude + SourceHarness.waitUntil + "extension AppViewModel {\n"
            + members.joined(separator: "\n\n") + "\n}\n" + Self.scenarios
        let output = try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        func row(_ asked: Int, _ address: String, _ records: [String], failed: Bool = false, running: Bool = false) -> String {
            "asked=\(asked) address=\(address) records=\(records) failed=\(failed) running=\(running)"
        }
        for line in [
            "connect \(row(1, "none", [], running: true))",
            "connect-answered \(row(1, "192.0.2.1", ["192.0.2.1"])) succeeded succeeded",
            "cached \(row(1, "192.0.2.1", ["192.0.2.1"]))",
            "refresh \(row(1, "none", [], running: true)) ended=false",
            "refresh-answered \(row(1, "192.0.2.2", ["192.0.2.2"])) succeeded",
            "refresh-failed \(row(1, "none", [], running: true)) ended=false",
            "refresh-failed-answered \(row(1, "none", ["failure"], failed: true)) succeeded",
            "interval \(row(1, "none", ["failure"], failed: true))",
            "retry \(row(2, "192.0.2.3", ["failure", "192.0.2.3"])) succeeded",
            "off \(row(0, "none", []))",
            "cancelled \(row(1, "none", [], running: true)) skipped",
            "cancelled-next \(row(1, "192.0.2.6", ["192.0.2.6"])) succeeded",
            "switched \(row(2, "none", [], running: true)) skipped",
            "switched-answered \(row(2, "192.0.2.5", ["192.0.2.5"]))",
        ] {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }
}
