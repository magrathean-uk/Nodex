//
//  OverviewFleetSnapshot.swift
//  Nodex

import NodexCore
import SwiftUI

extension FleetFilter {
    var label: String {
        switch self {
        case .all: return "All"
        case .favorites: return ValueRowPolicy.favouritesLabel
        case .noGroup: return FleetGroupID.none.title
        case .group(let name): return FleetGroupID.named(name).title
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
        case .favorites: return "\(ValueRowPolicy.favouritesLabel) Snapshot"
        case .noGroup: return "\(FleetGroupID.none.title) Snapshot"
        case .group(let name): return "\(FleetGroupID.named(name).title) Snapshot"
        case .tag(let tag): return "#\(tag) Snapshot"
        }
    }
}

// MARK: - Fleet Board

/// The fleet board is its own view so it reads only server metadata and the latest-reading index;
/// unrelated live properties of the polling view do not rebuild it.
struct FleetBoardSection: View {
    @Environment(AppViewModel.self) private var viewModel
    /// Selects the server of the tapped row and shows its readings.
    let openServer: (UUID) -> Void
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
        // Read here so that a new selection or interval redraws every card at once. The clocks read the interval
        // again, because Low Power Mode and heat change it without a redraw.
        let polled = polledServerIDs
        let _ = viewModel.configuredPollInterval
        let groupIDs = index.groupIDs(filter: filter)

        // A failed poll changes nothing the board reads, so a clock ages the readings. FleetSummaryIndex sums a
        // group up again once one of them passed a freshness limit. One clock per card keeps each a list section.
        TimelineView(.periodic(from: .now, by: 15)) { context in
            summaryCard(
                filter: filter, options: options,
                board: index.board(
                    filter: filter, now: context.date, pollInterval: viewModel.configuredPollInterval,
                    polledServerIDs: polled),
                now: context.date)
        }
            .task(id: viewModel.servers.map(\.id)) {
                metricsStore.loadLatestReadings(for: viewModel.servers.map(\.id))
            }
            .onChange(of: options) { _, new in
                // A removed group, tag or favourite resets the selection, not just the displayed counts.
                if !new.contains(filterSelection) { filterSelection = .all }
            }
        // One group already is the summary above; repeating it adds nothing.
        if groupIDs.count > 1 {
            ForEach(groupIDs, id: \.self) { id in
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    // Only this group: a whole board per card made every tick cost groups times groups.
                    if let group = index.group(
                        id, filter: filter, now: context.date, pollInterval: viewModel.configuredPollInterval,
                        polledServerIDs: polled) {
                        groupCard(group, now: context.date)
                    }
                }
            }
        }
    }

    /// Only the selected server is ever polled, and not while the app is disconnected from it.
    private var polledServerIDs: Set<UUID> {
        guard viewModel.connectionState != .disconnected, let id = viewModel.selectedServerID else { return [] }
        return [id]
    }

    /// Pushes metadata and the latest readings into the index; unchanged values are no-ops there.
    private func syncIndex() {
        index.updateMembers(members)
        for member in index.members {
            index.setReadings(metricsStore.latestReadings[member.id], for: member.id)
        }
    }

    private func summaryCard(filter: FleetFilter, options: [FleetFilter], board: FleetBoard, now: Date) -> some View {
        let summary = board.total
        return Card(
            title: "Fleet Board",
            footer: summary.serverCount == 0 ? nil
                : "Averages use current readings only. Each one shows how many servers it covers and how old its oldest reading is."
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
                    leadingIcon: summary.coverage.isMissingPolledReading ? "exclamationmark.triangle" : "server.rack",
                    leadingIconColor: summary.coverage.isMissingPolledReading ? DS.warning : DS.accentPrimary,
                    accessory: {
                        if viewModel.fleetCheck.isRunning { ProgressView().controlSize(.small) }
                    }
                )
                if let oldest = summary.coverage.oldestSampleAt, summary.coverage.current < summary.serverCount {
                    CardRow(
                        title: "Latest evidence",
                        subtitle: "Oldest reading",
                        value: fleetAge(oldest, now: now),
                        leadingIcon: "clock",
                        leadingIconColor: DS.textSecondary
                    )
                }
                ForEach(summary.exceptions.prefix(5)) { exception in
                    exceptionRow(exception, now: now)
                }
                if summary.exceptions.count > 5 {
                    Text(ValueRowPolicy.moreExceptions(summary.exceptions.count - 5))
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                }
                ForEach(viewModel.fleetCheck.failuresFirst(summary.notConnected, now: now).prefix(5)) { server in
                    unpolledRow(server, now: now)
                }
                if summary.notConnected.count > 5 {
                    Text("\((summary.notConnected.count - 5).formatted()) more not connected")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                }
                chips(summary, now: now)
            }
        }
    }

    private func coverageText(_ c: FleetCoverage) -> String {
        let polled = ValueRowPolicy.coverageSummary(
            fresh: c.fresh, total: c.total, delayed: c.delayed, stale: c.stale,
            unavailable: c.unavailable, neverObserved: c.neverObserved)
        return c.notConnected > 0 ? "\(polled), \(c.notConnected.formatted()) not connected" : polled
    }

    /// A server the app is not connected to: what its last short reading said, or why that brought nothing.
    private func unpolledRow(_ server: FleetUnpolledServer, now: Date) -> some View {
        let failure = viewModel.fleetCheck.failure(of: server.id, lastSampleAt: server.lastSampleAt, now: now)
        let lastRead = server.lastSampleAt.map {
            ClockPolicy.isAhead($0, of: now) ? "last read at an unknown time" : "last read \(fleetAge($0, now: now))"
        } ?? "never read"
        return CardRow(
            title: server.name,
            subtitle: "\(failure?.message ?? "Not connected"), \(lastRead)",
            value: server.worst.map { "\(readingName($0.kind)) \(MetricFormatPolicy.compactPercent($0.value))" },
            leadingIcon: failure == nil ? "server.rack" : "questionmark.circle",
            leadingIconColor: DS.textSecondary,
            action: { openServer(server.id) },
            accessory: { RowChevron() }
        )
    }

    private func readingName(_ kind: FleetException.Kind) -> String {
        switch kind {
        case .disk: return "Disk"
        case .memory: return "Memory"
        case .cpu: return "CPU"
        case .notReporting: return "Not reporting"
        }
    }

    private func exceptionRow(_ exception: FleetException, now: Date) -> some View {
        let critical = exception.severity == .critical
        let color = critical ? DS.destructive : DS.warning
        switch exception.kind {
        case .notReporting:
            return CardRow(
                title: exception.serverName,
                subtitle: "Not reporting",
                value: exception.observedAt.map { "last \(fleetAge($0, now: now))" },
                leadingIcon: "wifi.slash",
                leadingIconColor: color,
                action: { openServer(exception.serverID) },
                accessory: { RowChevron() }
            )
        case .disk, .memory, .cpu:
            // CPU keeps its capitals; the other names are ordinary words.
            let name = exception.kind == .cpu ? "CPU" : readingName(exception.kind).lowercased()
            return CardRow(
                title: exception.serverName,
                subtitle: "\(critical ? "Critical" : "High") \(name)",
                value: exception.value.map { String(format: "%.0f%%", $0) },
                leadingIcon: critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill",
                leadingIconColor: color,
                isMonospaced: true,
                action: { openServer(exception.serverID) },
                accessory: { RowChevron() }
            )
        }
    }

    /// Each average says how many servers it covers and how old its oldest reading is.
    private func chips(_ summary: FleetSummary, now: Date) -> some View {
        HStack(spacing: AppSpacing.s) {
            FleetMetricChip(title: "CPU", average: summary.cpu, total: summary.serverCount, now: now)
            FleetMetricChip(title: "Memory", average: summary.memory, total: summary.serverCount, now: now)
            FleetMetricChip(title: "Disk", average: summary.disk, total: summary.serverCount, now: now)
        }
    }

    private func groupCard(_ group: FleetGroupSummary, now: Date) -> some View {
        let summary = group.summary
        return Card {
            CardRow(
                title: group.title,
                subtitle: coverageText(summary.coverage),
                leadingIcon: "folder.fill",
                leadingIconColor: DS.textSecondary
            )
            if let top = summary.exceptions.first {
                exceptionRow(top, now: now)
            }
            if summary.coverage.current > 0 {
                chips(summary, now: now)
            }
        }
    }
}

/// An age measured against the clock the board was built for, so the two never disagree.
private func fleetAge(
    _ date: Date, now: Date, style: RelativeDateTimeFormatter.DateTimeStyle = .named,
    units: RelativeDateTimeFormatter.UnitsStyle = .full
) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.dateTimeStyle = style
    formatter.unitsStyle = units
    return formatter.localizedString(for: min(date, now), relativeTo: now)
}

// MARK: - Fleet Metric Chip

private struct FleetMetricChip: View {
    let title: String
    let average: FleetAverage
    let total: Int
    let now: Date

    private var tint: Color {
        guard let value = average.value else { return DS.textSecondary }
        return MetricSeverityPolicy.percent(value).color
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
                Text("\(average.contributing.formatted()) of \(total.formatted()), \(fleetAge(oldest, now: now, style: .numeric, units: .abbreviated))")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppSpacing.s)
    }
}
