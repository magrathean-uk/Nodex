import Foundation
import NodexCore
import SwiftUI

/// What the background checks last found on every server, named. The widget shows only counts and opens this list.
struct BackgroundChecksView: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var reports: [BackgroundCheckReport] = []

    var body: some View {
        ScreenScaffold(
            title: "Background Checks",
            subtitle: "What Nodex last found while it was closed."
        ) {
            if watchedServers.isEmpty {
                EmptyStateCard(
                    icon: "bell.slash",
                    title: "No servers to check",
                    subtitle: "Add a server first. Background alerts aren't available for the demo server."
                )
            }
            ForEach(reports) { report in
                serverCard(report)
            }
        }
        .task(id: watchedServers.map(\.id)) { reload() }
        // Checks run while the app is closed, so the stored results can be newer on return.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reload() }
        }
    }

    private var watchedServers: [HostConfig] {
        viewModel.servers.filter { $0.id != AppViewModel.demoServerConfig.id }
    }

    private func reload() {
        let state = BackgroundAlertStore.loadState()
        let rows = HealthWidgetCache().load()?.rows ?? []
        let now = Date()
        reports = BackgroundCheckReport.ordered(
            watchedServers.map { server in
                BackgroundCheckReport.make(
                    serverID: server.id, serverName: server.displayName,
                    isEnabled: BackgroundAlertStore.isEnabled(serverID: server.id), state: state,
                    row: rows.first { $0.serverID == server.id }, now: now)
            })
    }

    private func serverCard(_ report: BackgroundCheckReport) -> some View {
        Card(title: report.serverName) {
            if report.status != .off {
                statusRow(report)
                ForEach(report.findings, id: \.id) { finding in
                    CardRow(
                        title: finding.title,
                        value: finding.severity.rawValue.capitalized,
                        leadingIcon: "exclamationmark.triangle",
                        leadingIconColor: color(for: finding.severity)
                    )
                }
                CardRow(
                    title: "Open Server",
                    leadingIcon: "gauge.with.dots.needle.33percent",
                    leadingIconColor: DS.accentPrimary,
                    action: {
                        NodexIntentRouteStore.queue(.overview(of: report.id))
                        // Pushed from Overview this list would stay on top of the server it opened.
                        dismiss()
                    }
                )
            }
            BackgroundAlertsToggle(serverID: report.id, onChange: { _ in reload() })
        }
    }

    private func statusRow(_ report: BackgroundCheckReport) -> some View {
        let look = appearance(of: report)
        return CardRow(
            title: look.title,
            subtitle: [look.detail, checkedText(report)].compactMap { $0 }.joined(separator: " "),
            leadingIcon: look.icon,
            leadingIconColor: look.color
        )
    }

    private func checkedText(_ report: BackgroundCheckReport) -> String? {
        report.lastChecked.map { "Last checked \($0.formatted(.relative(presentation: .named)))." }
    }

    private struct Appearance {
        let title: String
        var detail: String?
        let icon: String
        let color: Color
    }

    private func appearance(of report: BackgroundCheckReport) -> Appearance {
        switch report.status {
        case .off:
            return Appearance(title: "Alerts are off", icon: "bell.slash", color: DS.textSecondary)
        case .waiting:
            return Appearance(
                title: "Not checked yet", detail: "iOS decides when checks run.", icon: "hourglass",
                color: DS.textSecondary)
        case .findings(let severity):
            let count = report.findings.count
            return Appearance(
                title: count == 1 ? "1 active finding" : "\(count) active findings", icon: "bell.badge.fill",
                color: color(for: severity))
        case .outOfDate:
            return Appearance(
                title: "Out of date",
                detail: report.lastChecked == nil
                    ? "No finding is stored, but the clock of this device was wrong during the last check."
                    : "No finding is stored, but the last check is over an hour old.",
                icon: "clock.badge.exclamationmark", color: DS.warning)
        case .snoozed:
            return Appearance(
                title: "Snoozed", detail: "Findings of a snoozed rule are not listed.", icon: "zzz",
                color: DS.textSecondary)
        case .changedSince:
            return Appearance(
                title: "Changed since the last check",
                detail: "That check found a problem. It recovered since, or its rule was changed.",
                icon: "arrow.triangle.2.circlepath", color: DS.textSecondary)
        case .incomplete:
            return Appearance(
                title: "No findings among the checks that ran",
                detail: "Some rules are not checked yet, for example because they are new or the device was locked.",
                icon: "circle.dashed", color: DS.textSecondary)
        case .clear:
            return Appearance(title: "All clear", icon: "checkmark.circle.fill", color: DS.success)
        }
    }

    private func color(for severity: HealthRuleSeverity) -> Color {
        switch severity {
        case .info: return DS.textSecondary
        case .warning: return DS.warning
        case .critical: return DS.destructive
        }
    }
}

extension FiringAlert {
    /// A rule can fire for several services, so the rule alone does not identify a row.
    fileprivate var id: String { "\(ruleID.uuidString)|\(title)" }
}

extension NodexIntentRoute {
    /// Where a tap on the widget leads. The route waits for the App Lock like every other one.
    static var backgroundChecks: NodexIntentRoute {
        route(tab: "settings", serverID: nil, tool: SettingsToolRouteKind.backgroundChecks.rawValue)
    }

    static func overview(of serverID: UUID) -> NodexIntentRoute {
        route(tab: "overview", serverID: serverID, tool: nil)
    }

    private static func route(tab: String, serverID: UUID?, tool: String?) -> NodexIntentRoute {
        NodexIntentRoute(
            tabIdentifier: tab,
            serverID: serverID,
            serviceID: nil,
            containerID: nil,
            serviceActionIdentifier: nil,
            containerActionIdentifier: nil,
            shouldConnect: false,
            shouldRefresh: false,
            settingsToolIdentifier: tool,
            settingsToolAutoRun: false,
            includeDockerInSupportBundle: true
        )
    }
}
