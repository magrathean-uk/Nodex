import Foundation
import Testing

/// An alert the user snoozed or acknowledged stays that way through the next checks. Compiles the app's own
/// AppViewModel+AlertOverrides.swift with refreshAlertsNow and readAlerts (cut by name from AppViewModel+Alerts.swift)
/// and the real AlertEngine, against a fake journal that reports the same kernel error every time, or the entries a scenario gives it.
struct AlertOverrideRefreshRuntimeTests {
    private static let prelude = #"""
        import NodexCore
        import Observation

        struct HostConfig: Sendable {
            var id = UUID()
            var alertLookbackMinutes = 60
        }
        struct SSHClient { func isHeld(_ serverID: UUID) -> Bool { false } }

        @MainActor final class FakeMonitoring {
            var events: [LogEvent]?
            var minutesRead: [Int] = []
            func fetchRecentLogs(
                host: HostConfig, minutesBack: Int, lines: Int, useRoot: Bool, sudoPassword: String? = nil,
                failedUnits: [String]
            ) async throws -> JournalReading {
                minutesRead.append(minutesBack)
                return JournalReading(events: events ?? [
                    LogEvent(
                        id: UUID(), timestamp: Date(), category: .system, severity: .critical,
                        message: "Filesystem error", sourceService: "kernel")
                ])
            }
        }

        @MainActor final class AppViewModel {
            let sshClient = SSHClient()
            let monitoringService = FakeMonitoring()
            let alertEngine = AlertEngine()
            let featurePollCoordinator = FeaturePollCoordinator()
            let alertRetentionSeconds: TimeInterval = 72 * 60 * 60
            let userDefaultsAlertOverridesKey = "nodex.harness.alertOverrides"
            let hostConfig: HostConfig
            var selectedServerID: UUID?
            var connectionState: ConnectionState = .connected
            var isDemoMode = false
            var journalUseRoot = false
            var alerts: [AlertItem] = []
            var alertsCheck = AlertsCheckStatus()
            var alertsChecksInFlight = 0
            var alertsRead: AlertsRead?
            var alertHistoryByServerID: [UUID: [String: AlertItem]] = [:]
            var alertOverridesByServerID: [UUID: [String: AlertLocalState]] = [:]
            let services = [
                ServiceInfo(
                    id: "mail.service", name: "mail.service", description: "", loadState: "loaded",
                    activeState: "active", subState: "running", state: .running)
            ]
            var listing = FeaturePollCoordinator.PollResult.success()
            func refreshServices() async -> FeaturePollCoordinator.PollResult { listing }
            // The journal is read without root here.
            func journalSudoPassword(on host: HostConfig) async -> String? { nil }
            func journalNeedsPassword(after error: Error, on host: HostConfig, sent password: String?) -> Bool { false }

            init(server: HostConfig) {
                hostConfig = server
                selectedServerID = server.id
            }
        }

        """#

    private static let scenarios = #"""

        @MainActor func show(_ label: String, _ model: AppViewModel) {
            print("\(label) listed=\(model.alertsBySnooze.listed.count) snoozed=\(model.alertsBySnooze.snoozed.count)"
                + " acknowledged=\(model.alerts.filter { $0.localState?.isAcknowledged == true }.count)")
        }

        Task { @MainActor in
            let server = HostConfig()
            let model = AppViewModel(server: server)
            _ = await model.refreshAlertsNow()
            show("first", model)
            guard let alert = model.alerts.first else { exit(1) }
            model.snoozeAlert(alert, duration: 3600, expectedServerID: server.id)
            show("tapped", model)
            _ = await model.refreshAlertsNow()
            show("next-check", model)

            // The app starts again: the history is new, the snooze is stored.
            let restarted = AppViewModel(server: server)
            restarted.loadAlertOverrides()
            _ = await restarted.refreshAlertsNow()
            show("restarted", restarted)

            // The same start while the service list cannot be read: the journal is shown all the same.
            let withoutList = AppViewModel(server: server)
            withoutList.loadAlertOverrides()
            withoutList.listing = .failure("not listed")
            _ = await withoutList.refreshAlertsNow()
            show("no-list", withoutList)

            restarted.clearAlertOverride(alert, expectedServerID: server.id)
            restarted.acknowledgeAlert(alert, expectedServerID: server.id)
            let later = AppViewModel(server: server)
            later.loadAlertOverrides()
            _ = await later.refreshAlertsNow()
            show("acknowledged", later)

            // An alert that the next check no longer finds: open inside the window of the check, resolved once older,
            // and dropped once older than the history is kept.
            for hours in [0.5, 25, 73] {
                let aging = AppViewModel(server: server)
                aging.monitoringService.events = [
                    LogEvent(
                        id: UUID(), timestamp: Date(timeIntervalSinceNow: -hours * 3600), category: .system,
                        severity: .critical, message: "Disk error", sourceService: "kernel")
                ]
                _ = await aging.refreshAlertsNow()
                let found = aging.alerts.map(\.statusLabel)
                aging.monitoringService.events = []
                _ = await aging.refreshAlertsNow()
                print("aged \(hours) found=\(found) then=\(aging.alerts.map(\.statusLabel))"
                    + " minutes=\(aging.monitoringService.minutesRead)")
            }

            // A read that reaches the line limit says how far back it went, and an alert it pushed out stays open.
            func entry(_ message: String, secondsAgo: Double) -> LogEvent {
                LogEvent(
                    id: UUID(), timestamp: Date(timeIntervalSinceNow: -secondsAgo), category: .system,
                    severity: .critical, message: message, sourceService: "kernel")
            }
            let busy = AppViewModel(server: server)
            busy.monitoringService.events = [entry("Disk error", secondsAgo: 1800)]
            _ = await busy.refreshAlertsNow()
            let unlimited = busy.alertsCheck.gaps.readBackTo == nil
            let flood = (0..<400).map { entry("Link down", secondsAgo: Double($0)) }
            busy.monitoringService.events = flood
            _ = await busy.refreshAlertsNow()
            print("limited before=\(unlimited) readBack=\(busy.alertsCheck.gaps.readBackTo == flood.last?.timestamp)"
                + " \(busy.alerts.map { "\($0.title) \($0.statusLabel) \($0.occurrenceCount) \($0.relatedLogs.count)" })")
            UserDefaults.standard.removeObject(forKey: model.userDefaultsAlertOverridesKey)
            exit(0)
        }
        dispatchMain()
        """#

    @Test(.timeLimit(.minutes(5)))
    func aSnoozedAlertDoesNotComeBackWithTheNextCheck() throws {
        let types = try [
            "enum AlertSeverity:", "enum AlertCategory:", "struct LogEvent:", "struct JournalReading:",
            "struct AlertItem:", "struct AlertLocalState:", "enum ServiceState:", "struct ServiceInfo:",
            "enum ConnectionState:",
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0, in: "Nodex/Models/Models.swift") }
        let engine = try ConnectionLifecycleRuntimeTests.declaration(
            "struct AlertEngine: Sendable {", in: "Nodex/Models/Stores/AlertEngine.swift")
        let members = try [
            ("struct AlertsRead {", "Nodex/App/AppViewModel.swift"),
            ("struct AlertsAggregationResult: Sendable {", "Nodex/App/AppViewModel.swift"),
            ("func mayApplyResult(", "Nodex/App/AppViewModel+Connection.swift"),
            ("func refreshAlertsNow()", "Nodex/App/AppViewModel+Alerts.swift"),
            ("private func isCurrentAlertsRead(", "Nodex/App/AppViewModel+Alerts.swift"),
            ("private func readAlerts(", "Nodex/App/AppViewModel+Alerts.swift"),
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0.0, in: $0.1) }
        let program = Self.prelude + types.joined(separator: "\n\n") + "\n\n" + engine
            + "\n\nextension AppViewModel {\n" + members.joined(separator: "\n\n") + "\n}\n" + Self.scenarios
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/App/AppViewModel+AlertOverrides.swift", "Nodex/App/FeaturePollScheduler.swift"],
            program: program, linkNodexCore: true)
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        for line in [
            "first listed=1 snoozed=0 acknowledged=0",
            "tapped listed=0 snoozed=1 acknowledged=0",
            "next-check listed=0 snoozed=1 acknowledged=0",
            "restarted listed=0 snoozed=1 acknowledged=0",
            "no-list listed=0 snoozed=1 acknowledged=0",
            "acknowledged listed=1 snoozed=0 acknowledged=1",
            #"aged 0.5 found=["Active"] then=["Active"] minutes=[60, 60]"#,
            #"aged 25.0 found=["Active"] then=["Resolved"] minutes=[60, 60]"#,
            #"aged 73.0 found=["Active"] then=[] minutes=[60, 60]"#,
            #"limited before=true readBack=true ["Link down Active 400 10", "Disk error Active 1 1"]"#,
        ] {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }
}
