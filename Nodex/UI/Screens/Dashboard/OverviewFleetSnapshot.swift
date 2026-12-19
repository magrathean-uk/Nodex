//
//  OverviewFleetSnapshot.swift
//  Nodex

import NodexCore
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

    private var fleetFilterPicker: some View {
        Picker(selection: Binding(
            get: { activeFleetFilter },
            set: { option in
                withAnimation(DS.springSnappy) {
                    fleetFilterSelection = option
                }
            }
        )) {
            ForEach(fleetFilterOptions, id: \.self) { option in
                Label(option.label, systemImage: option.icon).tag(option)
            }
        } label: {
            Label("Show", systemImage: "line.3.horizontal.decrease.circle")
        }
        .pickerStyle(.menu)
    }

    @ViewBuilder
    private func fleetSummaryCard(
        filter: FleetSnapshotFilter,
        servers: [HostConfig],
        records: [MetricRecord]
    ) -> some View {
        Card(title: "Fleet Board") {
            if fleetFilterOptions.count > 1 {
                fleetFilterPicker
            }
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
                CardRow(
                    title: fleetSummaryTitle(for: filter),
                    subtitle: "\(records.count) of \(servers.count) reporting",
                    leadingIcon: "server.rack",
                    leadingIconColor: DS.accentPrimary
                )
                fleetMetricChips(serverIDs: servers.map(\.id))
                if let hottest = metricsStore.latestValues(for: servers.map(\.id), { $0.cpuUsage }).max(by: { $0.value < $1.value }) {
                    CardRow(
                        title: "Highest CPU",
                        subtitle: viewModel.servers.first(where: { $0.id == hottest.serverId })?.displayName
                            ?? "Unknown Server",
                        value: String(format: "%.0f%%", hottest.value),
                        leadingIcon: "flame.fill",
                        leadingIconColor: DS.warning,
                        isMonospaced: true
                    )
                }
            }
        }
    }

    /// Fleet chips average the newest measured value per server; a metric nobody has measured shows a dash.
    private func fleetMetricChips(serverIDs: [UUID]) -> some View {
        let cpu = MetricReadingPolicy.mean(metricsStore.latestValues(for: serverIDs) { $0.cpuUsage }.map { Optional($0.value) })
        let memory = MetricReadingPolicy.mean(metricsStore.latestValues(for: serverIDs) { $0.memoryUsage }.map { Optional($0.value) })
        let disk = MetricReadingPolicy.mean(metricsStore.latestValues(for: serverIDs) { $0.diskUsage }.map { Optional($0.value) })
        return HStack(spacing: AppSpacing.s) {
            FleetMetricChip(
                title: "CPU", value: cpu.map { String(format: "%.0f%%", $0) } ?? "–",
                tint: cpu.map(cpuTint) ?? DS.textSecondary)
            FleetMetricChip(
                title: "Memory", value: memory.map { String(format: "%.0f%%", $0) } ?? "–",
                tint: memory.map(tint(for:)) ?? DS.textSecondary)
            FleetMetricChip(
                title: "Disk", value: disk.map { String(format: "%.0f%%", $0) } ?? "–",
                tint: disk.map(tint(for:)) ?? DS.textSecondary)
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
                CardRow(
                    title: group.title,
                    subtitle: "\(group.records.count) of \(group.servers.count) reporting",
                    leadingIcon: "folder.fill",
                    leadingIconColor: DS.textSecondary
                )
                fleetMetricChips(serverIDs: group.servers.map(\.id))
                if let hottest = metricsStore.latestValues(for: group.servers.map(\.id), { $0.cpuUsage }).max(by: { $0.value < $1.value }) {
                    CardRow(
                        title: "Highest CPU in \(group.title)",
                        subtitle: viewModel.servers.first(where: { $0.id == hottest.serverId })?.displayName
                            ?? "Unknown Server",
                        value: String(format: "%.0f%%", hottest.value),
                        leadingIcon: "bolt.fill",
                        leadingIconColor: cpuTint(hottest.value),
                        isMonospaced: true
                    )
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
    }
}
