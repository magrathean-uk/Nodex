import NodexCore
//
//  AlertsExpandableSection.swift
//  Nodex

import SwiftUI

struct AlertsExpandableSection: View {
    @Environment(AppViewModel.self) private var viewModel
    @State private var isExpanded: Bool = false
    @State private var expandedAlertID: UUID? = nil

    /// One per view: with two windows, closing one must not stop the poll of the other.
    @State private var pollOwner = UUID().uuidString

    private var hasGaps: Bool { !viewModel.alertsCheck.gaps.isEmpty }

    var body: some View {
        // Read once per update, so that the label, the counts and the rows agree when a snooze ends meanwhile.
        let reading = viewModel.alertsBySnooze
        let alerts = reading.listed
        let snoozedCount = reading.snoozed.count
        let counts = AlertsDisclosurePolicy.counts(resolvedFlags: alerts.map(\.isResolved))
        let summary = viewModel.alertsCheck.summary(active: counts.active, resolved: counts.resolved)
        let labelColor = headerColor(summary, alerts: alerts)
        Section {
            DisclosureGroup(isExpanded: $isExpanded) {
                alertsList(alerts, summary: summary, snoozedCount: snoozedCount)
            } label: {
                LabeledContent {
                    Text(headerValue(summary, snoozedCount: snoozedCount))
                        .monospacedDigit()
                        .foregroundStyle(labelColor)
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: counts.active)
                } label: {
                    Label {
                        Text("Alerts")
                    } icon: {
                        Image(systemName: counts.active == 0 ? "bell" : "bell.badge.fill")
                            .foregroundStyle(labelColor)
                    }
                }
            }
        }
        .onChange(of: isExpanded) { _, expanded in
            if expanded {
                viewModel.requestAlertsPolling(owner: pollOwner)
                Task { await viewModel.refreshAlertsIfDue() }
            } else {
                viewModel.releaseAlertsPolling(owner: pollOwner)
            }
        }
        .onDisappear {
            if isExpanded { viewModel.releaseAlertsPolling(owner: pollOwner) }
        }
        .onAppear {
            if isExpanded {
                viewModel.requestAlertsPolling(owner: pollOwner)
                Task { await viewModel.refreshAlertsIfDue() }
            }
        }
        // The alerts above need the app open; this is where a new user finds the ones that do not.
        if !viewModel.isDemoMode {
            Section {
                BackgroundAlertsToggle(serverID: viewModel.selectedServerID)
                NavigationLink {
                    BackgroundChecksView()
                } label: {
                    Label("Background checks of all servers", systemImage: "checklist")
                }
            }
        }
    }

    private func headerValue(_ summary: AlertsCheckStatus.Summary, snoozedCount: Int) -> String {
        switch summary {
        case .unchecked: return "Not checked"
        case .checking: return "Checking…"
        case .failed(_, let lastChecked): return lastChecked == nil ? "Failed" : "Out of date"
        case .checked(_, _, let active, _, _):
            if active > 0 { return "\(active)" }
            if snoozedCount > 0 { return "\(snoozedCount) snoozed" }
            return hasGaps ? "Partly checked" : "None"
        }
    }

    private func headerColor(_ summary: AlertsCheckStatus.Summary, alerts: [AlertItem]) -> Color {
        switch summary {
        case .checked(_, _, let active, _, _):
            if active == 0 { return DS.textSecondary }
            return alerts.contains { $0.severity == .critical && !$0.isResolved } ? DS.destructive : DS.warning
        case .failed: return DS.warning
        default: return DS.textSecondary
        }
    }

    private func windowText(_ minutes: Int) -> String {
        if minutes >= 60, minutes % 60 == 0 {
            let hours = minutes / 60
            return hours == 1 ? "the last hour" : "the last \(hours) hours"
        }
        return "the last \(minutes) minutes"
    }

    @ViewBuilder
    private func alertsList(
        _ alerts: [AlertItem], summary: AlertsCheckStatus.Summary, snoozedCount: Int
    ) -> some View {
        switch summary {
        case .unchecked:
            Label(
                viewModel.connectionState == .connected
                    ? "Alerts have not been checked yet." : "Not connected. Connect to check alerts.",
                systemImage: "questionmark.circle"
            )
            .foregroundStyle(DS.textSecondary)
        case .checking:
            HStack {
                ProgressView().controlSize(.small)
                Text("Checking the server journal…").foregroundStyle(DS.textSecondary)
            }
        case .failed:
            AlertsCheckNotices()
            alertRows(alerts)
        case .checked(let at, let minutes, let active, let resolved, let isRefreshing):
            countsRow(minutes: minutes, active: active, resolved: resolved, snoozedCount: snoozedCount)
            AlertsCheckNotices()
            Text(
                (isRefreshing ? "Refreshing. " : "")
                    + "Checked \(at.formatted(date: .omitted, time: .shortened)) over \(windowText(minutes))."
            )
            .font(.footnote)
            .foregroundStyle(DS.textSecondary)
            alertRows(alerts)
        }
        // Always reachable: snooze, acknowledge, journal access and service journals live there.
        NavigationLink {
            AlertsView()
        } label: {
            Label(
                AlertsDisclosurePolicy.needsSeeAll(total: alerts.count)
                    ? "See all \(alerts.count) alerts" : "Alerts and journal",
                systemImage: "list.bullet"
            )
        }
    }

    /// Green only when nothing is open, nothing is snoozed and the check saw everything.
    @ViewBuilder
    private func countsRow(minutes: Int, active: Int, resolved: Int, snoozedCount: Int) -> some View {
        if active + resolved + snoozedCount > 0 {
            Text("\(active) active, \(resolved) resolved" + (snoozedCount > 0 ? ", \(snoozedCount) snoozed" : ""))
                .foregroundStyle(DS.textSecondary)
        } else if hasGaps {
            Label("No alerts found in \(windowText(minutes)).", systemImage: "questionmark.circle")
                .foregroundStyle(DS.textSecondary)
        } else {
            Label("No alerts in \(windowText(minutes)).", systemImage: "checkmark.circle.fill")
                .foregroundStyle(DS.success)
        }
    }

    private func alertRows(_ alerts: [AlertItem]) -> some View {
        ForEach(alerts.prefix(AlertsDisclosurePolicy.inlineLimit)) { alert in
            alertRow(alert: alert)
        }
    }

    private func alertRow(alert: AlertItem) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { expandedAlertID == alert.id },
            set: { expandedAlertID = $0 ? alert.id : nil }
        )) {
            Text(alert.message)
                .font(DS.codeFont)
                .foregroundStyle(DS.textSecondary)
                .textSelection(.enabled)
            if let service = alert.serviceName {
                Label(service, systemImage: "gearshape")
                    .font(.footnote)
                    .foregroundStyle(DS.textSecondary)
            }
        } label: {
            Label {
                VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                    Text(alert.title)
                        .foregroundStyle(DS.textPrimary)
                        .lineLimit(1)
                    Text((alert.isResolved ? "Resolved · " : "") + alert.timestamp.formatted(.relative(presentation: .named)))
                        .font(.footnote)
                        .foregroundStyle(DS.textSecondary)
                }
            } icon: {
                Image(systemName: severityIcon(alert.severity))
                    .foregroundStyle(severityColor(alert.severity))
            }
        }
    }

    private func severityIcon(_ severity: AlertSeverity) -> String {
        switch severity {
        case .critical: return "exclamationmark.octagon.fill"
        case .warning: return "exclamationmark.circle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private func severityColor(_ severity: AlertSeverity) -> Color {
        switch severity {
        case .critical: return DS.destructive
        case .warning: return DS.warning
        case .info: return DS.textSecondary
        }
    }
}

// MARK: - AlertsCheckNotices

/// Stands above the alerts wherever they are listed: the latest check failed and the rows are old, or it could not
/// see everything.
struct AlertsCheckNotices: View {
    @Environment(AppViewModel.self) private var viewModel

    var body: some View {
        if case .failed(let message, let lastChecked) = viewModel.alertsCheck.summary(active: 0, resolved: 0) {
            Label("Could not check alerts: \(message)", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(DS.warning)
            if let lastChecked {
                Text("Showing the reading from \(lastChecked.formatted(.relative(presentation: .named))).")
                    .font(.footnote)
                    .foregroundStyle(DS.textSecondary)
            }
            Button(viewModel.alertsCheck.isChecking ? "Checking…" : "Retry") {
                Task { await viewModel.refreshAlertsNow() }
            }
            .disabled(viewModel.alertsCheck.isChecking)
        } else {
            ForEach(viewModel.alertsCheck.gaps.notes, id: \.self) { note in
                Label(note, systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(DS.textSecondary)
            }
        }
    }
}
