import AppIntents
import NodexCore
import SwiftUI
import WidgetKit

struct NodexStatusEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshotEntry?
    let requestedServerName: String?
}

struct WidgetServerCatalogEntry: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var displayName: String
    var groupName: String?
    var hostname: String
    var tags: [String]
    var hasDocker: Bool
    var isFavorite: Bool
}

enum WidgetServerCatalogStore {
    static func loadServers() -> [WidgetServerCatalogEntry] {
        guard
            let data = NodexSystemSurfaceStorage.defaults.data(forKey: NodexSystemSurfaceStorage.serversKey),
            let servers = try? JSONDecoder().decode([WidgetServerCatalogEntry].self, from: data)
        else {
            return []
        }
        return servers
    }
}

struct WidgetServerEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Server"
    static let defaultQuery = WidgetServerQuery()

    var id: UUID
    var displayName: String
    var groupName: String?
    var hostname: String
    var hasDocker: Bool

    var displayRepresentation: DisplayRepresentation {
        let subtitle = [groupName, hostname]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

        return DisplayRepresentation(
            title: "\(displayName)",
            subtitle: subtitle.isEmpty ? nil : "\(subtitle)",
            image: .init(systemName: hasDocker ? "shippingbox.fill" : "server.rack")
        )
    }

    init(entry: WidgetServerCatalogEntry) {
        self.id = entry.id
        self.displayName = entry.displayName
        self.groupName = entry.groupName
        self.hostname = entry.hostname
        self.hasDocker = entry.hasDocker
    }
}

struct WidgetServerQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [WidgetServerEntity] {
        let servers = WidgetServerCatalogStore.loadServers()
        return identifiers.compactMap { identifier in
            servers.first(where: { $0.id == identifier }).map(WidgetServerEntity.init(entry:))
        }
    }

    func entities(matching string: String) async throws -> [WidgetServerEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return try await suggestedEntities() }
        return WidgetServerCatalogStore.loadServers()
            .filter { server in
                server.displayName.lowercased().contains(query)
                    || server.hostname.lowercased().contains(query)
                    || (server.groupName?.lowercased().contains(query) == true)
                    || server.tags.contains(where: { $0.lowercased().contains(query) })
            }
            .sorted(by: catalogSort)
            .map(WidgetServerEntity.init(entry:))
    }

    func suggestedEntities() async throws -> [WidgetServerEntity] {
        WidgetServerCatalogStore.loadServers()
            .sorted(by: catalogSort)
            .map(WidgetServerEntity.init(entry:))
    }

    func defaultResult() async -> WidgetServerEntity? {
        let servers = WidgetServerCatalogStore.loadServers()
        if let selectedServerID = NodexWidgetSnapshotStore.selectedServerID(),
           let selected = servers.first(where: { $0.id == selectedServerID }) {
            return WidgetServerEntity(entry: selected)
        }
        return servers.sorted(by: catalogSort).first.map(WidgetServerEntity.init(entry:))
    }

    private func catalogSort(_ lhs: WidgetServerCatalogEntry, _ rhs: WidgetServerCatalogEntry) -> Bool {
        if lhs.isFavorite != rhs.isFavorite {
            return lhs.isFavorite && !rhs.isFavorite
        }
        if lhs.displayName != rhs.displayName {
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
        return lhs.hostname.localizedCaseInsensitiveCompare(rhs.hostname) == .orderedAscending
    }
}

struct NodexWidgetConfigurationIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Server Snapshot"
    static let description = IntentDescription("Choose which Nodex server this widget should show.")

    @Parameter(title: "Server")
    var server: WidgetServerEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Show \(\.$server)")
    }
}

struct NodexStatusProvider: AppIntentTimelineProvider {
    typealias Intent = NodexWidgetConfigurationIntent

    func placeholder(in context: Context) -> NodexStatusEntry {
        NodexStatusEntry(date: .now, snapshot: sampleSnapshot, requestedServerName: sampleSnapshot.serverName)
    }

    func snapshot(for configuration: NodexWidgetConfigurationIntent, in context: Context) async -> NodexStatusEntry {
        makeEntry(configuration: configuration, now: .now, fallbackToSample: context.isPreview)
    }

    func timeline(for configuration: NodexWidgetConfigurationIntent, in context: Context) async -> Timeline<NodexStatusEntry> {
        let now = Date()
        let entry = makeEntry(configuration: configuration, now: now, fallbackToSample: context.isPreview)
        return Timeline(
            entries: [entry],
            policy: .after(now.addingTimeInterval(60))
        )
    }

    private func makeEntry(
        configuration: NodexWidgetConfigurationIntent,
        now: Date,
        fallbackToSample: Bool
    ) -> NodexStatusEntry {
        let requestedServer = configuration.server
        let snapshot: WidgetSnapshotEntry?
        if let serverID = requestedServer?.id {
            snapshot = NodexWidgetSnapshotStore.loadSnapshot(for: serverID)
        } else {
            snapshot = NodexWidgetSnapshotStore.loadSelectedSnapshot()
        }

        return NodexStatusEntry(
            date: now,
            snapshot: snapshot ?? (fallbackToSample ? sampleSnapshot : nil),
            requestedServerName: requestedServer?.displayName
        )
    }

    private var sampleSnapshot: WidgetSnapshotEntry {
        WidgetSnapshotEntry(
            serverID: UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID(),
            serverName: "Nodex Demo",
            cpu: 23,
            memory: 58,
            disk: 41,
            alerts: 1,
            updatedAt: .now,
            freshnessState: "live",
            freshnessTitle: "Live",
            freshnessDetail: "Updated just now"
        )
    }
}

struct NodexStatusWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "NodexStatusWidget",
            intent: NodexWidgetConfigurationIntent.self,
            provider: NodexStatusProvider()
        ) { entry in
            NodexStatusWidgetView(entry: entry)
        }
        .configurationDisplayName("Server Snapshot")
        .description("Shows a chosen Nodex server with freshness and alert state.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct NodexStatusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NodexStatusEntry

    var body: some View {
        Group {
            if let snapshot = entry.snapshot {
                content(snapshot: snapshot)
            } else {
                emptyState
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private func content(snapshot: WidgetSnapshotEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(snapshot.serverName)
                        .font(.headline)
                        .lineLimit(1)
                    Text(snapshot.freshnessDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(snapshot.freshnessTitle)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        statusColor(for: snapshot).opacity(0.18),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .foregroundStyle(statusColor(for: snapshot))
            }

            if family == .systemMedium {
                HStack(spacing: 10) {
                    metric(title: "CPU", value: snapshot.cpu)
                    metric(title: "Mem", value: snapshot.memory)
                    metric(title: "Disk", value: snapshot.disk)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    metricRow(title: "CPU", value: snapshot.cpu)
                    metricRow(title: "Mem", value: snapshot.memory)
                    metricRow(title: "Disk", value: snapshot.disk)
                }
            }

            HStack(spacing: 8) {
                Image(systemName: snapshot.alerts > 0 ? "bell.badge.fill" : "checkmark.circle.fill")
                    .foregroundStyle(snapshot.alerts > 0 ? Color.orange : Color.green)
                Text(snapshot.alerts == 1 ? "1 alert" : "\(snapshot.alerts) alerts")
                    .font(.caption.weight(.medium))
                Spacer()
                Text(snapshot.freshnessTitle == "Stale" ? "Open app" : "SSH truth")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "server.rack")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text("No widget snapshot yet")
                .font(.headline)
            Text(emptyStateDetail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(14)
    }

    private func metric(title: String, value: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(percentString(value))
                .font(.title3.weight(.semibold))
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.secondary.opacity(0.15))
                .frame(height: 6)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(barColor(value))
                        .frame(width: max(8, min(100, value)))
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metricRow(title: String, value: Double) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 30, alignment: .leading)
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.secondary.opacity(0.15))
                .frame(height: 6)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(barColor(value))
                        .frame(width: max(8, min(90, value)))
                }
            Text(percentString(value))
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .frame(width: 40, alignment: .trailing)
        }
    }

    private func percentString(_ value: Double) -> String {
        "\(Int(value.rounded()))%"
    }

    private func statusColor(for snapshot: WidgetSnapshotEntry) -> Color {
        switch snapshot.freshnessTitle {
        case "Live":
            return .green
        case "Delayed":
            return .orange
        case "Stale":
            return .red
        default:
            return .gray
        }
    }

    private func barColor(_ value: Double) -> Color {
        if value >= 90 { return .red }
        if value >= 75 { return .orange }
        return .green
    }

    private var emptyStateDetail: String {
        if let requestedServerName = entry.requestedServerName,
           !requestedServerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Open Nodex and refresh \(requestedServerName)."
        }
        return "Open Nodex and refresh a server."
    }
}
