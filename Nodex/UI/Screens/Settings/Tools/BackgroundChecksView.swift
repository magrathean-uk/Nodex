import Combine
import Foundation
import NodexCore
import SwiftUI

/// What the background checks last found on every server, named. The widget shows only counts and opens this list.
struct BackgroundChecksView: View {
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var shown = Shown()
    /// Raised when something other than time changes what the list has to say.
    @State private var revision = 0

    private struct Shown {
        var reports: [BackgroundCheckReport] = []
        /// The ages in the list are told from this moment.
        var date = Date()
    }

    /// The list is evaluated again as soon as one of these changes.
    private struct RefreshKey: Equatable {
        let servers: [UUID: String]
        let isVisible: Bool
        let revision: Int
    }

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
            ForEach(shown.reports) { report in
                serverCard(report)
            }
        }
        // Checks run while the app is closed, so the stored results can be newer on return. Reads only what is
        // stored on this device, and stops while the app or the list is hidden.
        .task(id: refreshKey) {
            guard refreshKey.isVisible else { return }
            await BackgroundCheckRefresh.run { reload(now: $0) }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .NSSystemClockDidChange).receive(on: DispatchQueue.main)
        ) { _ in
            revision += 1
        }
    }

    private var watchedServers: [HostConfig] {
        viewModel.servers.filter { $0.id != AppViewModel.demoServerConfig.id }
    }

    private var refreshKey: RefreshKey {
        RefreshKey(
            servers: Dictionary(
                watchedServers.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first }),
            isVisible: scenePhase != .background, revision: revision)
    }

    /// Returns when time alone next changes one of the reports.
    private func reload(now: Date) -> Date? {
        let state = BackgroundAlertStore.loadState()
        let rows = HealthWidgetCache().load()?.rows ?? []
        let enabled = Set(BackgroundAlertStore.loadConfig().serverIDs)
        let servers = watchedServers
        shown = Shown(
            reports: BackgroundCheckReport.ordered(
                servers.map { server in
                    BackgroundCheckReport.make(
                        serverID: server.id, serverName: server.displayName,
                        isEnabled: enabled.contains(server.id), state: state,
                        row: rows.first { $0.serverID == server.id }, now: now)
                }),
            date: now)
        return servers.compactMap {
            BackgroundCheckReport.nextChange(
                serverID: $0.id, isEnabled: enabled.contains($0.id), state: state, now: now)
        }.min()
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
            BackgroundAlertsToggle(serverID: report.id, onChange: { _ in revision += 1 })
        }
    }

    private func statusRow(_ report: BackgroundCheckReport) -> some View {
        let look = appearance(of: report)
        return CardRow(
            title: report.title,
            subtitle: [report.detail, checkedText(report)].compactMap { $0 }.joined(separator: " "),
            leadingIcon: look.icon,
            leadingIconColor: look.color
        )
    }

    private func checkedText(_ report: BackgroundCheckReport) -> String? {
        report.lastChecked.map {
            let age = shown.date.formatted(Date.AnchoredRelativeFormatStyle(anchor: $0, presentation: .named))
            return "Last checked \(age)."
        }
    }

    private func appearance(of report: BackgroundCheckReport) -> (icon: String, color: Color) {
        switch report.status {
        case .off: return ("bell.slash", DS.textSecondary)
        case .waiting: return ("hourglass", DS.textSecondary)
        case .findings(let severity): return ("bell.badge.fill", color(for: severity))
        case .outOfDate: return ("clock.badge.exclamationmark", DS.warning)
        case .snoozed: return ("zzz", DS.textSecondary)
        case .changedSince: return ("arrow.triangle.2.circlepath", DS.textSecondary)
        case .incomplete: return ("circle.dashed", DS.textSecondary)
        case .clear: return ("checkmark.circle.fill", DS.success)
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
