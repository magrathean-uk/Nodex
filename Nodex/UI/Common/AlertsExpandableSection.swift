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
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            headerRow
            if isExpanded {
                alertsList
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(DS.springSnappy, value: isExpanded)
        .onChange(of: isExpanded) { _, expanded in
            viewModel.alertsExpanded = expanded
        }
    }

    private var headerRow: some View {
        Button {
            withAnimation(DS.springSnappy) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: AppSpacing.m) {
                Image(systemName: alerts.isEmpty ? "bell" : "bell.badge.fill")
                    .font(.system(size: DS.leadingIconSize, weight: .semibold))
                    .foregroundStyle(alerts.isEmpty ? DS.textSecondary : badgeColor)

                Text("Alerts")
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.textPrimary)

                Spacer()

                if !alerts.isEmpty {
                    Chip(text: "\(alerts.count)", color: badgeColor)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    Text("None")
                        .font(DS.captionFont)
                        .foregroundStyle(DS.textTertiary)
                }

                Image(systemName: "chevron.down")
                    .font(.system(size: DS.trailingIconSize, weight: .semibold))
                    .foregroundStyle(DS.textSecondary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .animation(DS.springSnappy, value: isExpanded)
            }
            .padding(.horizontal, AppSpacing.l)
            .padding(.vertical, AppSpacing.l - 2)
            .frame(minHeight: AppLayout.rowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            DS.cardFill,
            in: RoundedRectangle(cornerRadius: AppCornerRadius.card, style: .continuous)
        )
        .animation(DS.valueChange, value: alerts.count)
    }

    @ViewBuilder
    private var alertsList: some View {
        if alerts.isEmpty {
            Card {
                CardRow(
                    title: "No alerts",
                    subtitle: "System looks healthy.",
                    leadingIcon: "checkmark.circle.fill",
                    leadingIconColor: DS.success
                )
            }
        } else {
            Card {
                VStack(spacing: 0) {
                    ForEach(Array(alerts.prefix(20).enumerated()), id: \.element.id) { index, alert in
                        alertRow(alert: alert, index: index)
                        if index < min(alerts.count, 20) - 1 {
                            CardDivider()
                        }
                    }
                    if alerts.count > 20 {
                        CardDivider()
                        CardRow(
                            title: "See all \(alerts.count) alerts",
                            leadingIcon: "arrow.right.circle",
                            leadingIconColor: DS.textSecondary
                        )
                    }
                }
            }
        }
    }

    private func alertRow(alert: AlertItem, index: Int) -> some View {
        let isThisExpanded = expandedAlertID == alert.id
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(DS.springSnappy) {
                    expandedAlertID = isThisExpanded ? nil : alert.id
                }
            } label: {
                HStack(spacing: AppSpacing.m) {
                    Image(systemName: severityIcon(alert.severity))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(severityColor(alert.severity))
                        .frame(width: 20)

                    VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                        Text(alert.title)
                            .font(DS.rowTitleFont)
                            .foregroundStyle(DS.textPrimary)
                            .lineLimit(1)
                        Text(alert.timestamp.formatted(.relative(presentation: .named)))
                            .font(DS.captionFont)
                            .foregroundStyle(DS.textTertiary)
                    }

                    Spacer()

                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.textSecondary)
                        .rotationEffect(.degrees(isThisExpanded ? 180 : 0))
                        .animation(DS.springSnappy, value: isThisExpanded)
                }
                .padding(.horizontal, AppSpacing.l)
                .padding(.vertical, AppSpacing.m)
                .frame(minHeight: AppLayout.rowMinHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isThisExpanded {
                VStack(alignment: .leading, spacing: AppSpacing.s) {
                    Text(alert.message)
                        .font(DS.codeFont)
                        .foregroundStyle(DS.textSecondary)
                        .textSelection(.enabled)
                        .lineLimit(nil)
                    if let service = alert.serviceName {
                        HStack(spacing: AppSpacing.xs + 2) {
                            Image(systemName: "gearshape")
                                .font(DS.captionFont)
                            Text(service)
                                .font(DS.captionFont)
                        }
                        .foregroundStyle(DS.textTertiary)
                    }
                }
                .padding(.horizontal, AppSpacing.l)
                .padding(.bottom, AppSpacing.l)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(DS.springSnappy, value: isThisExpanded)
        .staggeredReveal(index: index, trigger: alerts.count)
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
