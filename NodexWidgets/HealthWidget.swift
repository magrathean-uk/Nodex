import NodexCore
import SwiftUI
import WidgetKit

/// What a widget entry may show. Built from NodexCore's `HealthWidgetSummary`; no
/// aggregation or staleness rule lives here.
enum HealthWidgetContent: Equatable, Sendable {
    struct Attention: Equatable, Sendable {
        let worst: HealthWidgetStatus
        /// Fresh servers per status, non-zero entries only.
        let fresh: [HealthWidgetStatus: Int]
        let staleCount: Int
        let partialCount: Int
        /// Opted-in servers never checked. Zero when coverage is unknown.
        let uncheckedCount: Int
        /// Coverage was not recorded (older snapshot), so clear cannot be called complete.
        let coverageUnknown: Bool
        let lastChecked: Date?
        /// The worst fault no fresh check has confirmed, how many servers have it, and since when.
        let unconfirmed: HealthWidgetStatus?
        let unconfirmedCount: Int
        let unconfirmedSince: Date?
    }

    case unavailable
    case empty
    case unchecked(servers: Int)
    case allClear(servers: Int, lastChecked: Date?)
    case stale(servers: Int, partial: Int, unchecked: Int, lastChecked: Date?)
    case attention(Attention)

    init(_ summary: HealthWidgetSummary) {
        switch summary.display {
        case .unavailable:
            self = .unavailable
        case .empty:
            self = .empty
        case .unchecked:
            self = .unchecked(servers: summary.uncheckedCount)
        case .allClear:
            self = .allClear(servers: summary.freshCount(.clear), lastChecked: summary.latestCheckedAt)
        case .stale where summary.worstUnconfirmedStatus != nil:
            // Every row is too old, but a fault one of them found is still known: keep showing it with
            // its own time. No row is fresh, so nothing fresh is counted.
            self = .attention(
                Attention(
                    worst: .clear, fresh: [:],
                    staleCount: summary.staleCount, partialCount: summary.partialCount,
                    uncheckedCount: summary.uncheckedCount, coverageUnknown: !summary.coverageKnown,
                    lastChecked: summary.latestCheckedAt, unconfirmed: summary.worstUnconfirmedStatus,
                    unconfirmedCount: summary.unconfirmedCount, unconfirmedSince: summary.unconfirmedSince))
        case .stale:
            self = .stale(
                servers: summary.staleCount, partial: summary.partialCount,
                unchecked: summary.uncheckedCount, lastChecked: summary.latestCheckedAt)
        case .attention(let worst):
            var fresh: [HealthWidgetStatus: Int] = [:]
            for status in HealthWidgetStatus.allCases where summary.freshCount(status) > 0 {
                fresh[status] = summary.freshCount(status)
            }
            self = .attention(
                Attention(
                    worst: worst, fresh: fresh,
                    staleCount: summary.staleCount, partialCount: summary.partialCount,
                    uncheckedCount: summary.uncheckedCount, coverageUnknown: !summary.coverageKnown,
                    lastChecked: summary.latestCheckedAt, unconfirmed: summary.worstUnconfirmedStatus,
                    unconfirmedCount: summary.unconfirmedCount, unconfirmedSince: summary.unconfirmedSince))
        }
    }
}

struct HealthWidgetEntry: TimelineEntry {
    let date: Date
    let content: HealthWidgetContent

    /// Fixed gallery and placeholder data: invented counts, no real server data.
    static let sample = HealthWidgetEntry(
        date: Date(timeIntervalSinceReferenceDate: 0),
        content: .attention(
            .init(worst: .warning, fresh: [.clear: 3, .warning: 1], staleCount: 0, partialCount: 0,
                uncheckedCount: 0, coverageUnknown: false, lastChecked: nil,
                unconfirmed: nil, unconfirmedCount: 0, unconfirmedSince: nil)))
}

struct HealthWidgetProvider: TimelineProvider {
    /// Upper bound on entries per timeline; the policy asks for a fresh one after the last.
    static let maxEntries = 60
    /// Safety refresh when no boundary remains (unavailable or all rows are stale).
    static let idleRefresh: TimeInterval = 60 * 60

    func placeholder(in context: Context) -> HealthWidgetEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (HealthWidgetEntry) -> Void) {
        if context.isPreview {
            completion(.sample)
            return
        }
        let now = Date()
        completion(Self.currentEntry(snapshot: HealthWidgetCache().load(), now: now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HealthWidgetEntry>) -> Void) {
        let built = Self.entries(snapshot: HealthWidgetCache().load(), now: Date())
        completion(Timeline(entries: built.entries, policy: built.policy))
    }

    /// Only the content for `now`: no expiry planning, one scan of the rows.
    static func currentEntry(snapshot: HealthWidgetSnapshot?, now: Date) -> HealthWidgetEntry {
        HealthWidgetEntry(date: now, content: HealthWidgetContent(HealthWidgetSummary(snapshot: snapshot, now: now)))
    }

    /// One entry now, then one at each instant NodexCore says a row turns stale.
    /// Pure over its inputs.
    static func entries(
        snapshot: HealthWidgetSnapshot?, now: Date, limit: Int = maxEntries
    ) -> (entries: [HealthWidgetEntry], policy: TimelineReloadPolicy) {
        // NodexCore plans the dates and reloads at the first freshness boundary left without an entry.
        let plan = HealthWidgetTimelinePlan.make(snapshot: snapshot, now: now, limit: min(limit, maxEntries))
        let result = plan.dates.map { currentEntry(snapshot: snapshot, now: $0) }
        return (result, .after(plan.reloadAfter ?? plan.dates[plan.dates.count - 1].addingTimeInterval(idleRefresh)))
    }
}

struct HealthWidget: Widget {
    static let kind = "NodexHealthWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: HealthWidgetProvider()) { entry in
            HealthWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Server Health")
        .description("See at a glance whether your servers' last background checks found problems.")
        .supportedFamilies([
            .systemSmall, .systemMedium, .accessoryInline, .accessoryCircular, .accessoryRectangular,
        ])
    }
}

@main
struct NodexWidgetBundle: WidgetBundle {
    var body: some Widget {
        HealthWidget()
    }
}
