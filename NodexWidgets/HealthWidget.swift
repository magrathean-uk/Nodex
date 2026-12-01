import NodexCore
import SwiftUI
import WidgetKit

/// What a widget entry may show. Built from NodexCore's `HealthWidgetSummary`; no
/// aggregation or staleness rule lives here. The `locked` and `unavailable` cases carry
/// nothing, so a locked or unavailable entry cannot render counts, a worst status or a
/// server count (F1 review medium 2, D105).
enum HealthWidgetContent: Equatable, Sendable {
    struct Attention: Equatable, Sendable {
        let worst: HealthWidgetStatus
        /// Fresh servers per status, non-zero entries only.
        let fresh: [HealthWidgetStatus: Int]
        let staleCount: Int
        let partialCount: Int
    }

    case locked
    case unavailable
    case empty
    case allClear(servers: Int)
    case stale(servers: Int, partial: Int)
    case attention(Attention)

    init(_ summary: HealthWidgetSummary) {
        switch summary.display {
        case .locked:
            self = .locked
        case .unavailable:
            self = .unavailable
        case .empty:
            self = .empty
        case .allClear:
            self = .allClear(servers: summary.freshCount(.clear))
        case .stale:
            self = .stale(servers: summary.staleCount, partial: summary.partialCount)
        case .attention(let worst):
            var fresh: [HealthWidgetStatus: Int] = [:]
            for status in HealthWidgetStatus.allCases where summary.freshCount(status) > 0 {
                fresh[status] = summary.freshCount(status)
            }
            self = .attention(
                Attention(
                    worst: worst, fresh: fresh,
                    staleCount: summary.staleCount, partialCount: summary.partialCount))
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
            .init(worst: .warning, fresh: [.clear: 3, .warning: 1], staleCount: 0, partialCount: 0)))
}

struct HealthWidgetProvider: TimelineProvider {
    /// Upper bound on entries per timeline; the policy asks for a fresh one after the last.
    static let maxEntries = 60
    /// Safety refresh when no boundary remains (locked, unavailable, all stale, lifetime).
    static let idleRefresh: TimeInterval = 60 * 60

    func placeholder(in context: Context) -> HealthWidgetEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (HealthWidgetEntry) -> Void) {
        if context.isPreview {
            completion(.sample)
            return
        }
        let now = Date()
        completion(Self.entries(snapshot: HealthWidgetCache().load(), now: now).entries[0])
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HealthWidgetEntry>) -> Void) {
        let built = Self.entries(snapshot: HealthWidgetCache().load(), now: Date())
        completion(Timeline(entries: built.entries, policy: built.policy))
    }

    /// One entry now, then one at each instant NodexCore says the display can change
    /// (a row turning stale after 60 minutes, access ending). Pure over its inputs.
    static func entries(
        snapshot: HealthWidgetSnapshot?, now: Date, limit: Int = maxEntries
    ) -> (entries: [HealthWidgetEntry], policy: TimelineReloadPolicy) {
        // NodexCore plans the dates (expiry always keeps its locked entry, whatever the cap)
        // and the reload at the first boundary left without an entry.
        let plan = HealthWidgetTimelinePlan.make(snapshot: snapshot, now: now, limit: limit)
        let result = plan.dates.map { date in
            HealthWidgetEntry(
                date: date, content: HealthWidgetContent(HealthWidgetSummary(snapshot: snapshot, now: date)))
        }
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
        .description("See at a glance whether your servers' last background checks found problems. Needs Full Access.")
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
