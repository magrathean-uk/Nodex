//
//  OverviewFleetSnapshot.swift
//  Nodex

import SwiftUI

// MARK: - Fleet Snapshot

extension OverviewView {
    @ViewBuilder
    var fleetSnapshotSection: some View {
        if viewModel.servers.count > 1 {
            let groupedServers: [HostConfig] =
                viewModel.favoriteServerIDs.isEmpty
                ? viewModel.servers
                : viewModel.servers.filter { viewModel.favoriteServerIDs.contains($0.id) }
            let records = metricsStore.latestRecords(for: groupedServers.map(\.id))
            let totalServers = groupedServers.count
            let reportingCount = records.count

            VStack(alignment: .leading, spacing: AppSpacing.s) {
                DSSectionHeader(
                    title: viewModel.favoriteServerIDs.isEmpty ? "Fleet Snapshot" : "Favorites Snapshot"
                )
                Card {
                    if records.isEmpty {
                        CardRow(
                            title: "No history yet",
                            subtitle: "Switch to each server once to populate snapshot metrics.",
                            leadingIcon: "clock.badge.questionmark",
                            leadingIconColor: DS.textSecondary
                        )
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            CardRow(
                                title: "Servers reporting",
                                subtitle: "\(reportingCount) of \(totalServers)",
                                leadingIcon: "server.rack",
                                leadingIconColor: DS.accentPrimary
                            )
                            CardDivider()
                            HStack(spacing: AppSpacing.s) {
                                FleetMetricChip(
                                    title: "CPU",
                                    value: String(format: "%.0f%%", average(records.map(\.cpuUsage))),
                                    tint: cpuTint(average(records.map(\.cpuUsage)))
                                )
                                FleetMetricChip(
                                    title: "Memory",
                                    value: String(format: "%.0f%%", average(records.map(\.memoryUsage))),
                                    tint: tint(for: average(records.map(\.memoryUsage)))
                                )
                                FleetMetricChip(
                                    title: "Disk",
                                    value: String(format: "%.0f%%", average(records.map(\.diskUsage))),
                                    tint: tint(for: average(records.map(\.diskUsage)))
                                )
                            }
                            .padding(.horizontal, DS.cardPadding)
                            .padding(.vertical, AppSpacing.m)
                            if let hottest = records.max(by: { $0.cpuUsage < $1.cpuUsage }) {
                                CardDivider()
                                CardRow(
                                    title: "Highest CPU",
                                    subtitle: viewModel.servers.first(where: { $0.id == hottest.serverId })?.displayName
                                        ?? "Unknown Server",
                                    value: String(format: "%.0f%%", hottest.cpuUsage),
                                    leadingIcon: "flame.fill",
                                    leadingIconColor: DS.warning,
                                    isMonospaced: true
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Fleet Metric Chip

private struct FleetMetricChip: View {
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(spacing: AppSpacing.xxs) {
            Text(title)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
            Text(value)
                .font(DS.metricValueFont)
                .foregroundStyle(tint)
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: value)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppSpacing.s)
        .padding(.horizontal, AppSpacing.xs + 2)
        .background(DS.cardFillElevated, in: RoundedRectangle(cornerRadius: AppCornerRadius.small, style: .continuous))
    }
}
