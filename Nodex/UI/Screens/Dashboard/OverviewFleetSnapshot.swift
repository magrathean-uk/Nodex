//
//  OverviewFleetSnapshot.swift
//  Nodex

import NodexCore
import SwiftUI

typealias FleetSnapshotFilter = FleetFilter

extension FleetFilter {
    var label: String {
        switch self {
        case .all: return "All"
        case .favorites: return "Favorites"
        case .noGroup: return "No group"
        case .group(let name): return name
        case .tag(let tag): return "#\(tag)"
        }
    }

    var icon: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .favorites: return "star.fill"
        case .noGroup, .group: return "folder.fill"
        case .tag: return "tag.fill"
        }
    }

    var summaryTitle: String {
        switch self {
        case .all: return "Fleet Snapshot"
        case .favorites: return "Favorites Snapshot"
        case .noGroup: return "No group Snapshot"
        case .group(let name): return "\(name) Snapshot"
        case .tag(let tag): return "#\(tag) Snapshot"
        }
    }
}

extension OverviewView {
    /// The fleet board is its own view so it reads only server metadata and the latest-reading index;
    /// unrelated live properties of the polling view do not rebuild it.
    @ViewBuilder
    var fleetSnapshotSection: some View {
        FleetBoardSection()
    }
}

// MARK: - Fleet Board

private struct FleetBoardSection: View {
    @Environment(AppViewModel.self) private var viewModel
    @State private var metricsStore = MetricsStore.shared
    @State private var filterSelection: FleetFilter = .all
    @State private var index = FleetSummaryIndex()

    var body: some View {
        if viewModel.servers.count > 1 {
            board
        }
    }

    private var members: [FleetMember] {
        viewModel.serversSortedForSwitcher.map {
            FleetMember(
                id: $0.id, name: $0.displayName, groupName: $0.groupName, tags: $0.tags,
                isFavorite: viewModel.isFavoriteServer($0.id))
        }
    }

    private var filterOptions: [FleetFilter] {
        var options: [FleetFilter] = [.all]
        if !viewModel.favoriteServerIDs.isEmpty { options.append(.favorites) }
        let names = Set(viewModel.servers.compactMap(\.groupName))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        options.append(contentsOf: names.map(FleetFilter.group))
        if !names.isEmpty, viewModel.servers.contains(where: { $0.groupName == nil }) {
            options.append(.noGroup)
        }
        let tags = Set(viewModel.servers.flatMap(\.tags))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        options.append(contentsOf: tags.map(FleetFilter.tag))
        return options
    }

    @ViewBuilder
    private var board: some View {
        let options = filterOptions
        let filter = options.contains(filterSelection) ? filterSelection : .all
        let _ = syncIndex()
        let board = index.board(
            filter: filter, now: .now, pollInterval: viewModel.configuredPollInterval)

        summaryCard(filter: filter, options: options, board: board)
            .task(id: viewModel.servers.map(\.id)) {
                metricsStore.loadLatestReadings(for: viewModel.servers.map(\.id))
            }
            .onChange(of: options) { _, new in
                // A removed group, tag or favourite resets the selection, not just the displayed counts.
                if !new.contains(filterSelection) { filterSelection = .all }
            }
        // One group already is the summary above; repeating it adds nothing.
        if board.groups.count > 1 {
            ForEach(board.groups) { group in
                groupCard(group)
            }
        }
    }

    /// Pushes metadata and the latest readings into the index; unchanged values are no-ops there.
    private func syncIndex() {
        index.updateMembers(members)
        for member in index.members {
            index.setReadings(metricsStore.latestReadings[member.id], for: member.id)
        }
    }

    private func summaryCard(filter: FleetFilter, options: [FleetFilter], board: FleetBoard) -> some View {
        let summary = board.total
        return Card(
            title: "Fleet Board",
            footer: summary.serverCount == 0 ? nil
                : "Averages use current readings only: n of N servers, and the age of the oldest reading."
        ) {
            if options.count > 1 {
                Picker(selection: Binding(
                    get: { filter },
                    set: { option in withAnimation(DS.springSnappy) { filterSelection = option } }
                )) {
                    ForEach(options, id: \.self) { option in
                        Label(option.label, systemImage: option.icon).tag(option)
                    }
                } label: {
                    Label("Show", systemImage: "line.3.horizontal.decrease.circle")
                }
                .pickerStyle(.menu)
            }
            if summary.serverCount == 0 {
                CardRow(
                    title: "No matching servers",
                    subtitle: "Nothing matches this filter.",
                    leadingIcon: "line.3.horizontal.decrease.circle",
                    leadingIconColor: DS.textSecondary
                )
                CardRow(title: "Show All Servers", leadingIcon: "arrow.counterclockwise", leadingIconColor: DS.accentPrimary) {
                    withAnimation(DS.springSnappy) { filterSelection = .all }
                }
            } else {
                CardRow(
                    title: filter.summaryTitle,
                    subtitle: coverageText(summary.coverage),
                    leadingIcon: summary.coverage.hasFullCurrentCoverage ? "server.rack" : "exclamationmark.triangle",
                    leadingIconColor: summary.coverage.hasFullCurrentCoverage ? DS.accentPrimary : DS.warning
                )
                if let oldest = summary.coverage.oldestSampleAt, summary.coverage.current < summary.serverCount {
                    CardRow(
                        title: "Latest evidence",
                        subtitle: "Oldest stored reading",
                        value: oldest.formatted(.relative(presentation: .named)),
                        leadingIcon: "clock",
                        leadingIconColor: DS.textSecondary
                    )
                }
                ForEach(summary.exceptions.prefix(5)) { exception in
                    exceptionRow(exception)
                }
                if summary.exceptions.count > 5 {
                    Text("\(summary.exceptions.count - 5) more exceptions in this view")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                }
                chips(summary)
            }
        }
    }

    private func coverageText(_ c: FleetCoverage) -> String {
        var parts = ["\(c.fresh) of \(c.total) reporting now"]
        if c.delayed > 0 { parts.append("\(c.delayed) delayed") }
        if c.stale > 0 { parts.append("\(c.stale) stale") }
        if c.unavailable > 0 { parts.append("\(c.unavailable) unavailable") }
        if c.neverObserved > 0 { parts.append("\(c.neverObserved) never observed") }
        return parts.joined(separator: ", ")
    }

    private func exceptionRow(_ exception: FleetException) -> some View {
        let critical = exception.severity == .critical
        let color = critical ? DS.destructive : DS.warning
        switch exception.kind {
        case .notReporting:
            return CardRow(
                title: exception.serverName,
                subtitle: "Not reporting",
                value: exception.observedAt.map { "last \($0.formatted(.relative(presentation: .named)))" },
                leadingIcon: "wifi.slash",
                leadingIconColor: color
            )
        case .disk, .memory, .cpu:
            let name = exception.kind == .disk ? "Disk" : exception.kind == .memory ? "Memory" : "CPU"
            return CardRow(
                title: exception.serverName,
                subtitle: "\(critical ? "Critical" : "High") \(name.lowercased())",
                value: exception.value.map { String(format: "%.0f%%", $0) },
                leadingIcon: critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill",
                leadingIconColor: color,
                isMonospaced: true
            )
        }
    }

    /// Each average says how many servers it covers and how old its oldest reading is.
    private func chips(_ summary: FleetSummary) -> some View {
        HStack(spacing: AppSpacing.s) {
            FleetMetricChip(title: "CPU", average: summary.cpu, total: summary.serverCount)
            FleetMetricChip(title: "Memory", average: summary.memory, total: summary.serverCount)
            FleetMetricChip(title: "Disk", average: summary.disk, total: summary.serverCount)
        }
    }

    private func groupCard(_ group: FleetGroupSummary) -> some View {
        let summary = group.summary
        return Card {
            CardRow(
                title: group.title,
                subtitle: coverageText(summary.coverage),
                leadingIcon: "folder.fill",
                leadingIconColor: DS.textSecondary
            )
            if let top = summary.exceptions.first {
                exceptionRow(top)
            }
            if summary.coverage.current > 0 {
                chips(summary)
            }
        }
    }
}

// MARK: - Fleet Metric Chip

private struct FleetMetricChip: View {
    let title: String
    let average: FleetAverage
    let total: Int

    private var tint: Color {
        switch average.value ?? 0 {
        case ..<60: return average.value == nil ? DS.textSecondary : DS.success
        case ..<85: return DS.warning
        default: return DS.destructive
        }
    }

    var body: some View {
        let value = average.value.map { String(format: "%.0f%%", $0) } ?? "–"
        VStack(spacing: AppSpacing.xxs) {
            Text(title)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
            Text(value)
                .font(DS.metricValueFont)
                .foregroundStyle(tint)
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: value)
            if let oldest = average.oldestObservedAt {
                Text("\(average.contributing) of \(total), \(oldest.formatted(.relative(presentation: .numeric, unitsStyle: .narrow)))")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppSpacing.s)
    }
}
