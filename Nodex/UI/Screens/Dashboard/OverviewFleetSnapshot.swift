//
//  OverviewFleetSnapshot.swift
//  Nodex

import SwiftUI

enum FleetSnapshotFilter: Hashable, Sendable {
    case all
    case favorites
    case group(String)
    case tag(String)

    var label: String {
        switch self {
        case .all:
            return "All"
        case .favorites:
            return "Favorites"
        case .group(let name):
            return name
        case .tag(let tag):
            return "#\(tag)"
        }
    }

    var icon: String {
        switch self {
        case .all:
            return "square.grid.2x2"
        case .favorites:
            return "star.fill"
        case .group:
            return "folder.fill"
        case .tag:
            return "tag.fill"
        }
    }
}

private struct FleetSnapshotGroup: Identifiable {
    let title: String
    let servers: [HostConfig]
    let records: [MetricRecord]

    var id: String { title }
}

// MARK: - Fleet Snapshot

extension OverviewView {
    @ViewBuilder
    var fleetSnapshotSection: some View {
        if viewModel.servers.count > 1 {
            let filter = activeFleetFilter
            let scopedServers = fleetScopedServers(for: filter)
            let records = metricsStore.latestRecords(for: scopedServers.map(\.id))
            let groups = fleetSnapshotGroups(servers: scopedServers, records: records)

            VStack(alignment: .leading, spacing: AppSpacing.s) {
                DSSectionHeader(title: "Fleet Board")

                if fleetFilterOptions.count > 1 {
                    fleetFilterBar
                }

                fleetSummaryCard(
                    filter: filter,
                    servers: scopedServers,
                    records: records
                )

                ForEach(groups) { group in
                    fleetGroupCard(group)
                }
            }
        }
    }

    private var fleetFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppSpacing.xs) {
                ForEach(fleetFilterOptions, id: \.self) { option in
                    Button {
                        withAnimation(DS.springSnappy) {
                            fleetFilterSelection = option
                        }
                    } label: {
                        DSChip(
                            text: option.label,
                            style: activeFleetFilter == option ? .tagAccent : .tagSecondary,
                            icon: option.icon
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, AppSpacing.xxs)
        }
    }

    @ViewBuilder
    private func fleetSummaryCard(
        filter: FleetSnapshotFilter,
        servers: [HostConfig],
        records: [MetricRecord]
    ) -> some View {
        Card {
            if servers.isEmpty {
                CardRow(
                    title: "No matching servers",
                    subtitle: "Change filter to see another slice.",
                    leadingIcon: "line.3.horizontal.decrease.circle",
                    leadingIconColor: DS.textSecondary
                )
            } else if records.isEmpty {
                CardRow(
                    title: fleetSummaryTitle(for: filter),
                    subtitle: "Switch to each server once to populate snapshot metrics.",
                    leadingIcon: "clock.badge.questionmark",
                    leadingIconColor: DS.textSecondary
                )
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    CardRow(
                        title: fleetSummaryTitle(for: filter),
                        subtitle: "\(records.count) of \(servers.count) reporting",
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

    private func fleetGroupCard(_ group: FleetSnapshotGroup) -> some View {
        Card {
            if group.records.isEmpty {
                CardRow(
                    title: group.title,
                    subtitle: "No history yet for \(group.servers.count) server(s).",
                    leadingIcon: "tray",
                    leadingIconColor: DS.textSecondary
                )
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    CardRow(
                        title: group.title,
                        subtitle: "\(group.records.count) of \(group.servers.count) reporting",
                        leadingIcon: "folder.fill",
                        leadingIconColor: DS.textSecondary
                    )
                    CardDivider()
                    HStack(spacing: AppSpacing.s) {
                        FleetMetricChip(
                            title: "CPU",
                            value: String(format: "%.0f%%", average(group.records.map(\.cpuUsage))),
                            tint: cpuTint(average(group.records.map(\.cpuUsage)))
                        )
                        FleetMetricChip(
                            title: "Memory",
                            value: String(format: "%.0f%%", average(group.records.map(\.memoryUsage))),
                            tint: tint(for: average(group.records.map(\.memoryUsage)))
                        )
                        FleetMetricChip(
                            title: "Disk",
                            value: String(format: "%.0f%%", average(group.records.map(\.diskUsage))),
                            tint: tint(for: average(group.records.map(\.diskUsage)))
                        )
                    }
                    .padding(.horizontal, DS.cardPadding)
                    .padding(.vertical, AppSpacing.m)
                    if let hottest = group.records.max(by: { $0.cpuUsage < $1.cpuUsage }) {
                        CardDivider()
                        CardRow(
                            title: "Highest CPU in \(group.title)",
                            subtitle: viewModel.servers.first(where: { $0.id == hottest.serverId })?.displayName
                                ?? "Unknown Server",
                            value: String(format: "%.0f%%", hottest.cpuUsage),
                            leadingIcon: "bolt.fill",
                            leadingIconColor: cpuTint(hottest.cpuUsage),
                            isMonospaced: true
                        )
                    }
                }
            }
        }
    }

    private var fleetFilterOptions: [FleetSnapshotFilter] {
        var options: [FleetSnapshotFilter] = [.all]

        if !viewModel.favoriteServerIDs.isEmpty {
            options.append(.favorites)
        }

        let groups = Set(viewModel.servers.compactMap(\.groupName))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        options.append(contentsOf: groups.map(FleetSnapshotFilter.group))

        let tags = Set(viewModel.servers.flatMap(\.tags))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        options.append(contentsOf: tags.map(FleetSnapshotFilter.tag))

        return options
    }

    private var activeFleetFilter: FleetSnapshotFilter {
        fleetFilterOptions.contains(fleetFilterSelection) ? fleetFilterSelection : .all
    }

    private func fleetScopedServers(for filter: FleetSnapshotFilter) -> [HostConfig] {
        switch filter {
        case .all:
            return viewModel.serversSortedForSwitcher
        case .favorites:
            return viewModel.serversSortedForSwitcher.filter { viewModel.isFavoriteServer($0.id) }
        case .group(let groupName):
            return viewModel.serversSortedForSwitcher.filter { $0.groupName == groupName }
        case .tag(let tag):
            return viewModel.serversSortedForSwitcher.filter { $0.tags.contains(tag) }
        }
    }

    private func fleetSnapshotGroups(
        servers: [HostConfig],
        records: [MetricRecord]
    ) -> [FleetSnapshotGroup] {
        let groupedServers = Dictionary(grouping: servers) { $0.groupName ?? "Ungrouped" }
        return groupedServers.keys.sorted { lhs, rhs in
            if lhs == "Ungrouped" { return false }
            if rhs == "Ungrouped" { return true }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
        .map { title in
            let groupServers = groupedServers[title] ?? []
            let ids = Set(groupServers.map(\.id))
            let groupRecords = records.filter { ids.contains($0.serverId) }
            return FleetSnapshotGroup(title: title, servers: groupServers, records: groupRecords)
        }
    }

    private func fleetSummaryTitle(for filter: FleetSnapshotFilter) -> String {
        switch filter {
        case .all:
            return "Fleet Snapshot"
        case .favorites:
            return "Favorites Snapshot"
        case .group(let groupName):
            return "\(groupName) Snapshot"
        case .tag(let tag):
            return "#\(tag) Snapshot"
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
