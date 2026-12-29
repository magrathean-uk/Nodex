import Foundation
import Testing

/// One refresh lists the services once, although the alerts check lists them too. Runs the app's own refreshNow,
/// refreshAlertsNow, readAlerts and refreshServices, cut from their files by name, with the real AlertEngine against
/// a fake server that records what it is asked.
struct AlertsRefreshListingRuntimeTests {
    private static let prelude = #"""
        import NodexCore
        import Observation

        struct HostConfig: Sendable {
            var id = UUID()
            var alertLookbackMinutes = 60
            var capabilities: Capabilities?
        }
        struct Capabilities: Sendable { var hasDocker = true }
        struct SSHClient { func isHeld(_ serverID: UUID) -> Bool { false } }
        struct ReadFailed: LocalizedError { let errorDescription: String? }

        func unit(_ name: String, _ state: ServiceState) -> ServiceInfo {
            ServiceInfo(
                id: name, name: name, description: "", loadState: "loaded", activeState: "", subState: "", state: state)
        }

        @MainActor final class FakeMonitoring {
            var asked: [String] = []
            var listing: Result<[ServiceInfo], any Error> = .success([unit("mail.service", .running)])
            var journal: (any Error)?
            var duringListing: () -> Void = {}
            /// The next journal read waits until the scenario lets it go on.
            var holdsJournal = false
            var held: CheckedContinuation<Void, Never>?
            func fetchServices(host: HostConfig) async throws -> [ServiceInfo] {
                asked.append("services")
                duringListing()
                return try listing.get()
            }
            func fetchRecentLogs(
                host: HostConfig, minutesBack: Int, lines: Int, useRoot: Bool, sudoPassword: String? = nil,
                failedUnits: [String]
            ) async throws -> JournalReading {
                asked.append(failedUnits.isEmpty ? "journal" : "journal(\(failedUnits.joined(separator: ",")))")
                if holdsJournal {
                    holdsJournal = false
                    await withCheckedContinuation { held = $0 }
                }
                if let journal { throw journal }
                return JournalReading(events: [
                    LogEvent(
                        id: UUID(), timestamp: Date(), category: .system, severity: .critical,
                        message: "Filesystem error", sourceService: "kernel")
                ])
            }
        }
        @MainActor final class Session { var requestedFeatures: Set<ServerMonitorFeature> = [] }

        @MainActor final class AppViewModel {
            let sshClient = SSHClient()
            let monitoringService = FakeMonitoring()
            let monitorSession = Session()
            let alertEngine = AlertEngine()
            let alertRetentionSeconds: TimeInterval = 72 * 60 * 60
            var hostConfig = HostConfig()
            var selectedServerID: UUID?
            var connectionState: ConnectionState = .connected
            var isDemoMode = false
            var journalUseRoot = false
            var alerts: [AlertItem] = []
            var alertsCheck = AlertsCheckStatus()
            var alertsChecksInFlight = 0
            var alertsRead: AlertsRead?
            var alertHistoryByServerID: [UUID: [String: AlertItem]] = [:]
            var services: [ServiceInfo] = []
            var servicesListingOrder = ListingOrder()
            var servicesError: String?
            var hasServiceListing = false
            var lastServicesUpdated: Date?
            var lastServicesListed: Date?
            var catalogueWrites = 0
            var capabilityDetectionError: String?
            /// What the core poll of a refresh leaves behind.
            var afterMetrics: (AppViewModel) -> RefreshFeedback = { _ in .succeeded }
            init() { selectedServerID = hostConfig.id }
            func refreshMetricsNow() async -> RefreshFeedback { afterMetrics(self) }
            func refreshDockerNow() async -> FeaturePollCoordinator.PollResult { .success() }
            func refreshCapabilities() async {}
            func updateServiceShortcutCatalog(for id: UUID, services: [ServiceInfo]) { catalogueWrites += 1 }
            func recoverAfterServicesRead() { connectionState = .connected }
            func stopForHostKeyFailure(_ error: any Error, serverID: UUID) -> Bool { false }
            func settleAlertOverrides(for serverID: UUID, now: Date) {}
            func applyAlertOverridesForSelectedServer() {}
            nonisolated static func alertKey(for alert: AlertItem) -> String { alert.title }
            nonisolated static func maxSeverity(_ a: AlertSeverity, _ b: AlertSeverity) -> AlertSeverity { a }
            func journalSudoPassword(on host: HostConfig) async -> String? { nil }
            func journalNeedsPassword(after error: Error, on host: HostConfig, sent password: String?) -> Bool { false }
        }

        """#

    private static let scenarios = #"""

        @MainActor func refresh(
            _ label: String, _ scope: AppViewModel.RefreshScope, _ prepare: (AppViewModel) -> Void = { _ in }
        ) async {
            let model = AppViewModel()
            prepare(model)
            show(label, model, await model.refreshNow(scope: scope))
        }
        @MainActor func show(_ label: String, _ model: AppViewModel, _ feedback: RefreshFeedback) {
            print("\(label) asked=\(model.monitoringService.asked.joined(separator: ",")) \(feedback)"
                + " listed=\(model.lastServicesListed != nil) catalogue=\(model.catalogueWrites)"
                + " alerts=\(model.alerts.map(\.title).sorted().joined(separator: ",")) checked=\(model.alertsCheck.lastSuccess != nil)")
        }

        Task { @MainActor in
            for (name, scope) in [
                ("services", AppViewModel.RefreshScope.services), ("overview", .overview), ("alerts", .alerts), ("all", .all),
            ] {
                await refresh(name, scope)
                await refresh("\(name)-no-listing", scope) {
                    $0.monitoringService.listing = .failure(ReadFailed(errorDescription: "no bus"))
                }
                await refresh("\(name)-empty", scope) { $0.monitoringService.listing = .success([]) }
                await refresh("\(name)-no-journal", scope) { $0.monitoringService.journal = ReadFailed(errorDescription: "no") }
            }
            await refresh("overview-open", .overview) { $0.monitorSession.requestedFeatures = [.alerts] }
            await refresh("failed-unit", .alerts) { $0.monitoringService.listing = .success([unit("web.service", .failed)]) }
            for (name, scope) in [("alerts", AppViewModel.RefreshScope.alerts), ("all", .all)] {
                await refresh("\(name)-demo", scope) { model in
                    model.isDemoMode = true
                    model.services = [unit("demo.service", .running)]
                }
            }
            // The core poll fails, and the services read that follows ends the outage.
            await refresh("all-outage", .all) {
                $0.afterMetrics = { model in model.connectionState = .error(message: "lost"); return .failed }
            }
            // Another server is selected while the services are listed, with and without a connection.
            await refresh("alerts-switched", .alerts) { model in
                model.monitoringService.duringListing = { model.hostConfig = HostConfig(); model.selectedServerID = model.hostConfig.id }
            }
            await refresh("all-outage-switched", .all) { model in
                model.afterMetrics = { model in model.connectionState = .error(message: "lost"); return .failed }
                model.monitoringService.duringListing = { model.hostConfig = HostConfig(); model.selectedServerID = model.hostConfig.id }
            }
            // A poll is reading the journal: the refresh joins its check.
            do {
                let model = AppViewModel()
                model.monitoringService.holdsJournal = true
                let poll = Task { await model.refreshAlertsNow() }
                await waitUntil("the poll reads the journal") { model.monitoringService.held != nil }
                let pull = Task { await model.refreshNow(scope: .alerts) }
                try? await Task.sleep(nanoseconds: 50_000_000)
                model.monitoringService.held?.resume()
                _ = await poll.value
                show("joined", model, await pull.value)
            }
            exit(0)
        }
        dispatchMain()
        """#

    @Test(.timeLimit(.minutes(5)))
    func oneRefreshListsTheServicesOnce() throws {
        func decl(_ start: String, _ path: String) throws -> String {
            try ConnectionLifecycleRuntimeTests.declaration(start, in: path)
        }
        let types = try [
            "enum AlertSeverity:", "enum AlertCategory:", "struct LogEvent:", "struct JournalReading:",
            "struct AlertItem:", "struct AlertLocalState:", "enum ServiceState:", "struct ServiceInfo:",
            "enum ConnectionState:",
        ].map { try decl($0, "Nodex/Models/Models.swift") }
            + [
                decl("struct AlertEngine: Sendable {", "Nodex/Models/Stores/AlertEngine.swift"),
                decl("extension FeaturePollCoordinator.PollResult {", "Nodex/App/AppViewModel+Polling.swift"),
            ]
        let members = try [
            ("struct AlertsRead {", "Nodex/App/AppViewModel.swift"),
            ("struct AlertsAggregationResult: Sendable {", "Nodex/App/AppViewModel.swift"),
            ("func mayApplyResult(", "Nodex/App/AppViewModel+Connection.swift"),
            ("enum RefreshScope {", "Nodex/App/AppViewModel+Polling.swift"),
            ("func refreshNow(scope:", "Nodex/App/AppViewModel+Polling.swift"),
            ("private func refreshServicesAndAlerts()", "Nodex/App/AppViewModel+Polling.swift"),
            ("func refreshAlertsNow()", "Nodex/App/AppViewModel+Alerts.swift"),
            ("private func isCurrentAlertsRead(", "Nodex/App/AppViewModel+Alerts.swift"),
            ("private func readAlerts(", "Nodex/App/AppViewModel+Alerts.swift"),
            ("func refreshServices()", "Nodex/App/AppViewModel+Services.swift"),
            ("private var newerServicesAnswer:", "Nodex/App/AppViewModel+Services.swift"),
        ].map { try decl($0.0, $0.1) }
        let program = Self.prelude + SourceHarness.waitUntil + types.joined(separator: "\n\n")
            + "\n\nextension AppViewModel {\n" + members.joined(separator: "\n\n") + "\n}\n" + Self.scenarios
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/App/FeaturePollScheduler.swift"],
            program: program, linkNodexCore: true)
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        let kernel = "alerts=Filesystem error"
        var expected = [
            "services asked=services succeeded listed=true catalogue=1 alerts= checked=false",
            "services-no-listing asked=services failed listed=false catalogue=0 alerts= checked=false",
            "services-empty asked=services succeeded listed=true catalogue=1 alerts= checked=false",
            "services-no-journal asked=services succeeded listed=true catalogue=1 alerts= checked=false",
            "overview asked= succeeded listed=false catalogue=0 alerts= checked=false",
            "overview-open asked=services,journal succeeded listed=true catalogue=1 \(kernel) checked=true",
            // The journal read names the unit that this same listing showed as failed.
            "failed-unit asked=services,journal(web.service) succeeded listed=true catalogue=1"
                + " \(kernel),Service failed: web.service checked=true",
            // The failed core poll needs a listing of its own to end the outage; the check after it lists again.
            "all-outage asked=services,services,journal failed listed=true catalogue=2 \(kernel) checked=true",
            "alerts-switched asked=services skipped listed=false catalogue=0 alerts= checked=false",
            "all-outage-switched asked=services skipped listed=false catalogue=0 alerts= checked=false",
            "joined asked=services,journal succeeded listed=true catalogue=1 \(kernel) checked=true",
        ]
        for scope in ["alerts", "all"] {
            expected += [
                "\(scope) asked=services,journal succeeded listed=true catalogue=1 \(kernel) checked=true",
                // Without a listing the journal's errors still show, and nothing counts as a success.
                "\(scope)-no-listing asked=services,journal failed listed=false catalogue=0 \(kernel) checked=false",
                "\(scope)-empty asked=services,journal failed listed=true catalogue=1 \(kernel) checked=false",
                "\(scope)-no-journal asked=services,journal failed listed=true catalogue=1 alerts= checked=false",
                "\(scope)-demo asked= succeeded listed=true catalogue=0 alerts= checked=true",
            ]
        }
        for line in expected { #expect(lines.contains(line), "missing \(line) in \(lines)") }
    }
}
