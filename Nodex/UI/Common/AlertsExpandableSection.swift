//
//  AlertsExpandableSection.swift
//  Nodex

import SwiftUI

struct AlertsExpandableSection: View {
    @Environment(AppViewModel.self) private var viewModel
    @State private var isExpanded: Bool = false
    @State private var expandedAlertID: UUID? = nil

    private var alerts: [AlertItem] { viewModel.alerts }
    private var criticalCount: Int { alerts.filter { $0.severity == .critical }.count }
    private var badgeColor: Color {
        if criticalCount > 0 { return DS.destructive }
        if !alerts.isEmpty { return DS.warning }
        return DS.textSecondary
    }

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: $isExpanded) {
                alertsList
            } label: {
                LabeledContent {
                    Text(alerts.isEmpty ? "None" : "\(alerts.count)")
                        .monospacedDigit()
                        .foregroundStyle(alerts.isEmpty ? DS.textSecondary : badgeColor)
                        .contentTransition(.numericText())
                        .animation(DS.valueChange, value: alerts.count)
                } label: {
                    Label {
                        Text("Alerts")
                    } icon: {
                        Image(systemName: alerts.isEmpty ? "bell" : "bell.badge.fill")
                            .foregroundStyle(alerts.isEmpty ? DS.textSecondary : badgeColor)
                    }
                }
            }
        }
        .onChange(of: isExpanded) { _, expanded in
            viewModel.alertsExpanded = expanded
        }
    }

    @ViewBuilder
    private var alertsList: some View {
        if alerts.isEmpty {
            CardRow(
                title: "No alerts",
                subtitle: "System looks healthy.",
                leadingIcon: "checkmark.circle.fill",
                leadingIconColor: DS.success
            )
        } else {
            ForEach(alerts.prefix(20)) { alert in
                alertRow(alert: alert)
            }
            if alerts.count > 20 {
                CardRow(
                    title: "See all \(alerts.count) alerts",
                    leadingIcon: "arrow.right.circle",
                    leadingIconColor: DS.textSecondary
                )
            }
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
                    Text(alert.timestamp.formatted(.relative(presentation: .named)))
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
