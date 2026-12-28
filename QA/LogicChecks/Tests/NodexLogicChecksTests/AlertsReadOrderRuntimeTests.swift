import Foundation
import Testing

/// Switching journal access starts a new alerts check beside the one that runs. Runs the app's own refreshAlertsNow
/// and readAlerts, cut from AppViewModel+Alerts.swift by name, with a journal and an alert engine that wait until
/// the scenario lets them go on.
struct AlertsReadOrderRuntimeTests {
    private static let prelude = #"""
        import NodexCore
        import Observation

        struct HostConfig: Sendable {
            var id = UUID()
            var alertLookbackMinutes = 60
        }
        struct SSHClient { func isHeld(_ serverID: UUID) -> Bool { false } }
        struct JournalFailed: LocalizedError { var errorDescription: String? { "journal failed" } }

        @MainActor final class FakeMonitoring {
            typealias Waiting = CheckedContinuation<JournalReading, any Error>
            var reads: [Waiting] = []
            func fetchRecentLogs(
                host: HostConfig, minutesBack: Int, lines: Int, useRoot: Bool, sudoPassword: String? = nil,
                failedUnits: [String]
            ) async throws -> JournalReading {
                try await withCheckedThrowingContinuation { reads.append($0) }
            }
        }

        /// Puts one alert together per event. An event named "slow …" holds its thread until `gate` opens.
        struct AlertEngine: Sendable {
            static let gate = DispatchSemaphore(value: 0)
            static let entered = DispatchSemaphore(value: 0)
            func aggregateAlerts(events: [LogEvent], services: [ServiceInfo], lookbackMinutes: Int) -> [AlertItem] {
                if events.contains(where: { $0.message.hasPrefix("slow") }) {
                    Self.entered.signal()
                    Self.gate.wait()
                }
                return events.map { event in
                    AlertItem(
                        id: UUID(), title: event.message, serviceName: nil, severity: event.severity,
                        category: event.category, timestamp: event.timestamp, message: event.message, rawLog: "",
                        currentServiceState: .other("active alert"), firstSeen: event.timestamp,
                        lastSeen: event.timestamp, occurrenceCount: 1, relatedLogs: [])
                }
            }
        }

        @MainActor final class AppViewModel {
            let sshClient = SSHClient()
            let monitoringService = FakeMonitoring()
            let alertEngine = AlertEngine()
            let featurePollCoordinator = FeaturePollCoordinator()
            let alertRetentionSeconds: TimeInterval = 72 * 60 * 60
            let userDefaultsAlertOverridesKey = "nodex.harness.alertOrder"
            let hostConfig = HostConfig()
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
            var settled = 0
            func settleAlertOverrides(for serverID: UUID, now: Date) { settled += 1 }
            func applyAlertOverridesForSelectedServer() {}
            nonisolated static func alertKey(for alert: AlertItem) -> String { alert.message }
            nonisolated static func maxSeverity(_ a: AlertSeverity, _ b: AlertSeverity) -> AlertSeverity { a }
            func refreshServices() async -> FeaturePollCoordinator.PollResult { .success() }
            func journalSudoPassword(on host: HostConfig) async -> String? { nil }
            func journalNeedsPassword(after error: Error, on host: HostConfig, sent password: String?) -> Bool { true }
            init() { selectedServerID = hostConfig.id }
        }

        """#

    private static let scenarios = #"""

        func reading(_ message: String, unreadable: Int = 0) -> JournalReading {
            JournalReading(
                events: [
                    LogEvent(
                        id: UUID(), timestamp: Date(), category: .system, severity: .critical, message: message,
                        sourceService: "kernel")
                ], unreadableEntries: unreadable)
        }
        @MainActor func start(_ model: AppViewModel, root: Bool) async -> Task<FeaturePollCoordinator.PollResult, Never> {
            model.journalUseRoot = root
            let before = model.monitoringService.reads.count
            let task = Task { await model.refreshAlertsNow() }
            await waitUntil("read \(before + 1) asks") { model.monitoringService.reads.count == before + 1 }
            return task
        }
        @MainActor func show(_ label: String, _ model: AppViewModel, _ results: [FeaturePollCoordinator.PollResult]) {
            let outcomes = results.map { result in
                switch result {
                case .success: "success"
                case .failure: "failure"
                case .skipped: "skipped"
                }
            }
            let history = (model.alertHistoryByServerID[model.hostConfig.id] ?? [:]).keys.sorted()
            print("\(label) history=\(history) unreadable=\(model.alertsCheck.gaps.unreadableEntries)"
                + " error=\(model.alertsCheck.failure ?? "none") password=\(model.alertsCheck.needsSudoPassword)"
                + " succeeded=\(model.alertsCheck.lastSuccess != nil) settled=\(model.settled)"
                + " running=\(model.alertsChecksInFlight) checking=\(model.alertsCheck.isChecking) \(outcomes)")
        }
        @MainActor func entered() async {
            await Task.detached { await withCheckedContinuation { done in
                DispatchQueue.global().async { AlertEngine.entered.wait(); done.resume() }
            } }.value
        }

        Task { @MainActor in
            // The first read is being put together when access is switched and the second one completes.
            do {
                let model = AppViewModel()
                let a = await start(model, root: false)
                model.monitoringService.reads[0].resume(returning: reading("slow old", unreadable: 7))
                await entered()
                let b = await start(model, root: true)
                model.monitoringService.reads[1].resume(returning: reading("new"))
                let second = await b.value
                let time = model.alertsCheck.lastSuccess
                AlertEngine.gate.signal()
                show("newer-first", model, [await a.value, second])
                print("newer-first time=\(model.alertsCheck.lastSuccess == time ? "kept" : "moved")")
            }
            // The first read ends while the second still waits for its journal.
            do {
                let model = AppViewModel()
                let a = await start(model, root: false)
                model.monitoringService.reads[0].resume(returning: reading("slow old", unreadable: 7))
                await entered()
                let b = await start(model, root: true)
                AlertEngine.gate.signal()
                let first = await a.value
                show("older-first-between", model, [first])
                model.monitoringService.reads[1].resume(returning: reading("new"))
                show("older-first", model, [first, await b.value])
            }
            // Access is switched and back: the first and the third read are made in the same way.
            for (label, late) in [("back", Result<JournalReading, any Error>.success(reading("old"))),
                                  ("back-failure", .failure(JournalFailed()))] {
                let model = AppViewModel()
                let a = await start(model, root: true)
                let b = await start(model, root: false)
                let c = await start(model, root: true)
                model.monitoringService.reads[2].resume(returning: reading("new"))
                let third = await c.value
                model.monitoringService.reads[0].resume(with: late)
                model.monitoringService.reads[1].resume(returning: reading("middle"))
                show(label, model, [await a.value, await b.value, third])
            }
            // Without a switch a second request joins the first, and a failure of the only read is shown.
            do {
                let model = AppViewModel()
                let a = await start(model, root: false)
                let b = Task { await model.refreshAlertsNow() }
                try? await Task.sleep(nanoseconds: 50_000_000)
                let asked = model.monitoringService.reads.count
                model.monitoringService.reads[0].resume(returning: reading("only"))
                show("joined asked=\(asked)", model, [await a.value, await b.value])
                let failing = await start(model, root: true)
                model.monitoringService.reads[1].resume(throwing: JournalFailed())
                show("failed", model, [await failing.value])
            }
            // Another server is selected, or the connection ends, while the read is put together.
            for (label, change) in [
                ("switched", { (model: AppViewModel) in model.selectedServerID = UUID() }),
                ("disconnected", { model in model.alertsRead?.task.cancel(); model.alertsRead = nil }),
            ] {
                let model = AppViewModel()
                let a = await start(model, root: false)
                model.monitoringService.reads[0].resume(returning: reading("slow old"))
                await entered()
                change(model)
                AlertEngine.gate.signal()
                show(label, model, [await a.value])
            }
            exit(0)
        }
        dispatchMain()
        """#

    /// Only the read that runs now may publish its history, gaps, error and time, and settle the overrides.
    @Test(.timeLimit(.minutes(5)))
    func onlyTheCurrentReadPublishes() throws {
        let types = try [
            "enum AlertSeverity:", "enum AlertCategory:", "struct LogEvent:", "struct JournalReading:",
            "struct AlertItem:", "struct AlertLocalState:", "enum ServiceState:", "struct ServiceInfo:",
            "enum ConnectionState:",
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0, in: "Nodex/Models/Models.swift") }
        let members = try [
            ("struct AlertsRead {", "Nodex/App/AppViewModel.swift"),
            ("struct AlertsAggregationResult: Sendable {", "Nodex/App/AppViewModel.swift"),
            ("func mayApplyResult(", "Nodex/App/AppViewModel+Connection.swift"),
            ("func refreshAlertsNow()", "Nodex/App/AppViewModel+Alerts.swift"),
            ("private func isCurrentAlertsRead(", "Nodex/App/AppViewModel+Alerts.swift"),
            ("private func readAlerts(", "Nodex/App/AppViewModel+Alerts.swift"),
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0.0, in: $0.1) }
        let program = Self.prelude + SourceHarness.waitUntil + types.joined(separator: "\n\n")
            + "\n\nextension AppViewModel {\n" + members.joined(separator: "\n\n") + "\n}\n" + Self.scenarios
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/App/FeaturePollScheduler.swift"], program: program, linkNodexCore: true)
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        let idle = "running=0 checking=false"
        let new = "history=[\"new\"] unreadable=0 error=none password=false succeeded=true settled=1 \(idle)"
        for line in [
            "newer-first \(new) [\"skipped\", \"success\"]",
            "newer-first time=kept",
            "older-first-between history=[] unreadable=0 error=none password=false succeeded=false settled=0"
                + " running=1 checking=true [\"skipped\"]",
            "older-first \(new) [\"skipped\", \"success\"]",
            "back \(new) [\"skipped\", \"skipped\", \"success\"]",
            "back-failure \(new) [\"skipped\", \"skipped\", \"success\"]",
            "joined asked=1 history=[\"only\"] unreadable=0 error=none password=false succeeded=true settled=1"
                + " \(idle) [\"success\", \"success\"]",
            "switched history=[] unreadable=0 error=none password=false succeeded=false settled=0 \(idle) [\"skipped\"]",
            "disconnected history=[] unreadable=0 error=none password=false succeeded=false settled=0 \(idle) [\"skipped\"]",
        ] {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
        #expect(lines.contains { $0.hasPrefix("failed history=[\"only\"]") && $0.hasSuffix("[\"failure\"]") }, "\(lines)")
    }
}
