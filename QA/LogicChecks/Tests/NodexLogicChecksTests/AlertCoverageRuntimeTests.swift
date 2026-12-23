import Foundation
import Testing

/// Runs the app's own AlertEngine (cut from Stores.swift) and network stream on synthetic input, and checks how
/// the alerts check and the journal sudo prompt are wired.
struct AlertCoverageRuntimeTests {
    static let engineOutput: Result<[String], any Error> = Result {
        let models = try [
            "enum AlertSeverity:", "enum AlertCategory:", "struct LogEvent:", "struct AlertItem:",
            "struct AlertLocalState:", "enum ServiceState:", "struct ServiceInfo:",
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0, in: "Nodex/Models/Models.swift") }
        let engine = try ConnectionLifecycleRuntimeTests.declaration(
            "struct AlertEngine: Sendable {", in: "Nodex/Models/Stores/Stores.swift")
        let program = "import Foundation\nimport NodexCore\n" + models.joined(separator: "\n\n") + "\n\n" + engine
            + "\n" + scenarios
        return try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    static let scenarios = #"""
        func service(_ name: String, _ state: ServiceState) -> ServiceInfo {
            ServiceInfo(id: name, name: name, description: "", loadState: "loaded", activeState: "", subState: "", state: state)
        }
        func event(
            _ source: String?, _ severity: AlertSeverity, _ message: String, priority: Int? = nil, program: String? = nil
        ) -> LogEvent {
            LogEvent(
                id: UUID(), timestamp: Date(), category: .service, severity: severity, message: message,
                sourceService: source, priority: priority, program: program)
        }
        func show(_ label: String, _ events: [LogEvent], _ services: [ServiceInfo]) {
            let alerts = AlertEngine().aggregateAlerts(events: events, services: services, lookbackMinutes: 60)
            let text = alerts.map {
                "\($0.title)/\($0.severity.rawValue)/\($0.serviceName ?? "-")/logs=\($0.relatedLogs.count)/resolved=\($0.isResolved)"
            }
            print("\(label) \(text.sorted().joined(separator: ";"))")
        }
        let web = service("web.service", .failed)
        let mail = service("mail.service", .running)
        show("failed-with-log", [event("web.service", .info, "Listening")], [web, mail])
        show("failed-silent", [], [web, mail])
        show("kernel-critical", [event("kernel", .critical, "Filesystem error")], [mail])
        show("kernel-error", [event("kernel", .warning, "Out of memory", priority: 3)], [mail])
        show("firewall", [event("kernel", .warning, "[UFW BLOCK] IN=eth0", priority: 4)], [mail])
        show("sudo-refused", [
            event("session-12.scope", .critical, "example : a password is required", priority: 1, program: "sudo"),
            event("user@1000.service", .critical, "example : a password is required", priority: 1, program: "sudo"),
            event("session-12.scope", .critical, "FAILED SU (to root) example", priority: 1, program: "su"),
            event("sudo", .critical, "example : a password is required", priority: 1),
        ], [mail])
        show("cron-session", [event("session-34.scope", .critical, "Nightly backup failed", priority: 2, program: "backup")], [mail])
        show("unlisted-critical", [event("backup.scope", .critical, "Disk full", priority: 2)], [mail])
        let unloaded = ServiceInfo(
            id: "report.service", name: "report.service", description: "", loadState: InstalledServiceUnit.loadState,
            activeState: "inactive", subState: "dead", state: .stopped)
        show("unloaded-critical", [event("report.service", .critical, "Report lost", priority: 2)], [mail, unloaded])
        show("noise", [event("kernel", .info, "Link up"), event("cron", .warning, "Late"), event("mail.service", .warning, "Slow")], [mail])
        """#

    @Test func aFailedServiceStaysCriticalWhateverItLogged() throws {
        let lines = try Self.engineOutput.get()
        #expect(lines.contains("failed-with-log Service failed: web.service/critical/web.service/logs=1/resolved=false"), "\(lines)")
        #expect(lines.contains("failed-silent Service failed: web.service/critical/web.service/logs=0/resolved=false"), "\(lines)")
    }

    @Test func kernelErrorsBecomeActiveSystemAlerts() throws {
        let lines = try Self.engineOutput.get()
        #expect(lines.contains("kernel-critical Filesystem error/critical/-/logs=1/resolved=false"), "\(lines)")
        #expect(lines.contains("kernel-error Out of memory/warning/-/logs=1/resolved=false"), "\(lines)")
        #expect(lines.contains("unlisted-critical Disk full/critical/-/logs=1/resolved=false"), "\(lines)")
        // systemd forgot the unit after its run, so the entry is the only trace of the failure.
        #expect(lines.contains("unloaded-critical Report lost/critical/-/logs=1/resolved=false"), "\(lines)")
        #expect(lines.contains("cron-session Nightly backup failed/critical/-/logs=1/resolved=false"), "\(lines)")
        #expect(lines.contains { $0.trimmingCharacters(in: .whitespaces) == "noise" }, "\(lines)")
    }

    /// sudo logs its refusal of Nodex's own check at alert level, and a firewall logs every dropped packet as a
    /// kernel warning: neither says that the server is ill.
    @Test func sudoRefusalsAndFirewallLinesRaiseNoAlert() throws {
        let lines = try Self.engineOutput.get()
        for label in ["sudo-refused", "firewall"] {
            #expect(lines.contains { $0.trimmingCharacters(in: .whitespaces) == label }, "\(label): \(lines)")
        }
    }

    /// Counters from the lowest to the highest Int64 in frames that the host sent half a second apart: neither the
    /// difference nor the rate traps.
    @Test func hugeCounterJumpsDoNotTrapTheNetworkStream() throws {
        let original = "return AsyncThrowingStream { $0.finish() }"
        #expect(NetworkStreamGateRuntimeTests.prelude.contains(original))
        let frames = #"""
            return AsyncThrowingStream { continuation in
                Task {
                    for (index, count) in [Int64.min, 0, Int64.max].enumerated() {
                        continuation.yield("\(100 + Double(index) / 2) 0.00\neth0: \(count) 0 0 0 0 0 0 0 \(count) 0\n\n__NDX_END__\n")
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                    continuation.finish()
                }
            }
            """#
        let lines = try NetworkStreamGateRuntimeTests.run(
            prelude: NetworkStreamGateRuntimeTests.prelude.replacingOccurrences(of: original, with: frames),
            scenarios: #"""

                let monitor = NetworkMonitorService()
                let updates = await monitor.updates()
                await monitor.startMonitoring(
                    host: HostConfig(), client: HostKeyGatedSSHClient(base: SSHClient())) { _ in }
                for await rates in updates {
                    guard let rate = rates["eth0"] else { continue }
                    print("clamped=\(rate.rx == Int64.max && rate.tx == Int64.max)")
                    break
                }
                await monitor.stopMonitoring()
                """#)
        #expect(lines.contains("clamped=true"), "\(lines)")
    }

    private static func code(_ path: String) throws -> String {
        DestructiveActionConfirmationSourceTests.stripCommentsAndStrings(
            try SourceHarness.text(path))
    }

    @Test func alertsCheckReadsTheServiceListBeforeTheJournal() throws {
        let body = DestructiveActionConfirmationSourceTests.functionBody(
            try Self.code("Nodex/App/AppViewModel+Services.swift"), "refreshAlertsNow")
        let list = try #require(body.range(of: "switch await refreshServices()"))
        let journal = try #require(body.range(of: "fetchRecentLogs("))
        #expect(list.lowerBound < journal.lowerBound)
        // Without a list the journal is still read, no service is judged, and the check stays a failed one.
        #expect(!body[list.lowerBound..<journal.lowerBound].contains("return .failure"))
        #expect(body.contains(".filter { hasListing || $0.serviceName == nil }"))
        #expect(body.contains("if hasListing { alert.currentServiceState = serviceState(for: serviceName) }"))
        let failed = try #require(body.range(of: "return .failure(listingFailure)"))
        let checked = try #require(body.range(of: "alertsCheck.failure = nil"))
        #expect(journal.lowerBound < failed.lowerBound && failed.lowerBound < checked.lowerBound)
    }

    /// The journal sudo password goes only to the server its prompt was opened for.
    @Test func journalSudoPasswordIsBoundToTheCapturedServer() throws {
        let body = DestructiveActionConfirmationSourceTests.functionBody(
            try Self.code("Nodex/App/AppViewModel+Services.swift"), "enableJournalRoot")
        let guardCall = try #require(
            body.range(of: "PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id)"))
        let target = try #require(body.range(of: "let server = hostConfig"))
        let prime = try #require(body.range(of: "primeSudoTicket("))
        #expect(guardCall.lowerBound < target.lowerBound && target.lowerBound < prime.lowerBound)
        #expect(!body[guardCall.upperBound..<target.lowerBound].contains("await"))

        let view = try Self.code("Nodex/UI/Common/AlertsView.swift")
        #expect(view.components(separatedBy: "enableJournalRoot(").count - 1 == 2)
        #expect(view.components(separatedBy: "expectedServerID: prompt.id").count - 1 == 2)
        #expect(view.range(
            of: #"onChange\(of: viewModel\.selectedServerID\)[^}]*rootPrompt = nil"#, options: .regularExpression) != nil)
    }

    /// Runs the view's own empty-state text: a retry reads as a running check, not as the failure before it.
    @Test func theEmptyAlertsListSaysWhenACheckIsRunning() throws {
        let path = "Nodex/UI/Common/AlertsView.swift"
        let filter = try ConnectionLifecycleRuntimeTests.declaration("private enum AlertFilter:", in: path)
        let members = try [
            "private var alertsCheckIsCurrent: Bool {", "private var emptyAlertsTitle: String {",
            "private var emptyAlertsSubtitle: String {",
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0, in: path) }
        let program = "import Foundation\nimport NodexCore\n" + filter + #"""

            struct ViewModel { let alertsCheck: AlertsCheckStatus }
            private struct EmptyState {
                let viewModel: ViewModel
                let alertFilter = AlertFilter.all
                func show(_ label: String) { print("\(label): \(emptyAlertsTitle) | \(emptyAlertsSubtitle)") }

            """# + members.joined(separator: "\n") + #"""

            }
            func show(_ label: String, _ status: AlertsCheckStatus) {
                EmptyState(viewModel: ViewModel(alertsCheck: status)).show(label)
            }
            let earlier = Date()
            show("unchecked", AlertsCheckStatus())
            show("first", AlertsCheckStatus(isChecking: true))
            show("failed", AlertsCheckStatus(lastSuccess: earlier, windowMinutes: 60, failure: "Timed out"))
            show("retry", AlertsCheckStatus(lastSuccess: earlier, windowMinutes: 60, failure: "Timed out", isChecking: true))
            show("clear", AlertsCheckStatus(lastSuccess: earlier, windowMinutes: 60))
            show("refresh", AlertsCheckStatus(lastSuccess: earlier, windowMinutes: 60, isChecking: true))
            """#
        let lines = try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
            .split(whereSeparator: \.isNewline).map(String.init)
        for expected in [
            "unchecked: Not Checked | Alerts have not been checked yet.",
            "first: Checking… | Checking the server journal…",
            "failed: Not Checked | Alerts could not be checked: Timed out",
            "retry: Checking… | Checking the server journal…",
            "clear: No Active Alerts | Nothing found in the checked window.",
            "refresh: No Active Alerts | Nothing found in the checked window.",
        ] {
            #expect(lines.contains(expected), "missing \(expected) in \(lines)")
        }
        #expect(try Self.code(path).contains("Text(emptyAlertsTitle)"))
    }

    @Test func theFullAlertsListIsReachableWithFewAlerts() throws {
        let path = "Nodex/UI/Common/AlertsExpandableSection.swift"
        let list = try ConnectionLifecycleRuntimeTests.declaration("private var alertsList: some View {", in: path)
        let states = try ConnectionLifecycleRuntimeTests.declaration("switch summary {\n        case .unchecked:\n            Label(", in: path)
        #expect(list.contains("AlertsView()"))
        #expect(!states.contains("AlertsView()"), "the link must not depend on the check state")
        #expect(!(try ConnectionLifecycleRuntimeTests.declaration("private var alertRows: some View {", in: path)).contains("AlertsView()"))
    }
}
