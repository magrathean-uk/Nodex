import Foundation
import Testing

/// Runs the chip rules that a row shares with its detail page, cut from the views, and checks that both use them.
struct StatusChipRuntimeTests {
    private static let alertsPath = "Nodex/UI/Common/AlertsView.swift"
    private static let journalPath = "Nodex/UI/Common/ServiceJournalView.swift"

    static let output: Result<[String], any Error> = Result {
        let models = try [
            "enum AlertSeverity:", "enum AlertCategory:", "struct AlertItem:", "struct AlertLocalState:",
            "enum ServiceState:", "struct ServiceInfo:",
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0, in: "Nodex/Models/Models.swift") }
        let style = try ConnectionLifecycleRuntimeTests.declaration(
            "enum DSChipStyle {", in: "Nodex/Core/DesignSystem/Components.swift")
        let alert = try ConnectionLifecycleRuntimeTests.declaration("extension AlertItem {", in: alertsPath)
        let journal = try ConnectionLifecycleRuntimeTests.declaration("extension ServiceInfo {", in: journalPath)
        let program = (["import NodexCore"] + models + [style, alert, journal, scenarios]).joined(separator: "\n\n")
        return try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    static let scenarios = #"""
        let states: [(String, ServiceState)] = [
            ("failed", .failed), ("running", .running), ("stopped", .stopped),
            ("open", .other("activating")), ("closed", .other("exited")),
        ]
        let past = Date(timeIntervalSinceNow: -60), future = Date(timeIntervalSinceNow: 3600)
        let overrides: [(String, AlertLocalState?)] = [
            ("none", nil), ("acknowledged", .init(acknowledgedAt: past)), ("snoozed", .init(snoozedUntil: future)),
            ("both", .init(acknowledgedAt: past, snoozedUntil: future)), ("expired", .init(snoozedUntil: past)),
            ("acknowledged-expired", .init(acknowledgedAt: past, snoozedUntil: past)),
        ]
        for (stateName, state) in states {
            for (overrideName, override) in overrides {
                let alert = AlertItem(
                    id: UUID(), title: "", serviceName: nil, severity: .info, category: .service, timestamp: past,
                    message: "", rawLog: "", currentServiceState: state, firstSeen: past, lastSeen: past,
                    occurrenceCount: 1, relatedLogs: [], localState: override)
                print("alert \(stateName) \(overrideName): \(alert.statusLabel) \(alert.statusChipStyle)")
            }
        }
        for state in states.map(\.1) + [.other("auto-restart"), .other("")] {
            let service = ServiceInfo(
                id: "", name: "", description: "", loadState: "", activeState: "", subState: "", state: state)
            print("journal \(state): \(service.journalStatusLabel) \(service.journalChipStyle)")
        }
        """#

    @Test(arguments: [
        ("failed", "Failed statusDanger", true), ("open", "Active statusWarning", true),
        ("running", "Resolved statusSuccess", false), ("stopped", "Resolved statusNeutral", false),
        ("closed", "Resolved statusNeutral", false),
    ])
    func anAlertChipFollowsSnoozeThenAcknowledgementThenState(state: String, plain: String, isOpen: Bool) throws {
        let lines = try Self.output.get()
        let acknowledged = isOpen ? "Acknowledged statusWarning" : plain
        let snoozed = isOpen ? "Snoozed statusNeutral" : plain
        for (override, chip) in [
            ("none", plain), ("acknowledged", acknowledged), ("snoozed", snoozed), ("both", snoozed),
            ("expired", plain), ("acknowledged-expired", acknowledged),
        ] {
            let line = "alert \(state) \(override): \(chip)"
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    /// Unlike an alert, a service in another state is neutral here, and its own word is shown.
    @Test func aJournalChipShowsTheServiceState() throws {
        let lines = try Self.output.get().filter { $0.hasPrefix("journal ") }
        #expect(lines == [
            "journal failed: Failed statusDanger",
            "journal running: Running statusSuccess",
            "journal stopped: Stopped statusNeutral",
            #"journal other("activating"): Activating statusNeutral"#,
            #"journal other("exited"): Exited statusNeutral"#,
            #"journal other("auto-restart"): Auto-Restart statusNeutral"#,
            #"journal other(""):  statusNeutral"#,
        ])
    }

    @Test func rowAndDetailShowTheSameChip() throws {
        for (path, chip, views) in [
            (Self.alertsPath, "DSChip(text: alert.statusLabel, style: alert.statusChipStyle)",
             ["private struct AlertCard:", "private struct AlertDetailView:"]),
            (Self.journalPath, "DSChip(text: service.journalStatusLabel, style: service.journalChipStyle)",
             ["struct ServiceJournalRow:", "struct ServiceJournalView:"]),
        ] {
            for view in views {
                let code = try SourceScan.stripComments(ConnectionLifecycleRuntimeTests.declaration(view, in: path))
                #expect(code.contains(chip), "\(view) no longer shows the shared chip")
            }
        }
    }
}
