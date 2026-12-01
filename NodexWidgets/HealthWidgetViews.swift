import NodexCore
import SwiftUI
import WidgetKit

// Status is always carried by a symbol and words; colour only reinforces it.

extension HealthWidgetStatus {
    var title: String {
        switch self {
        case .clear: return "Clear"
        case .info: return "Info"
        case .warning: return "Warning"
        case .critical: return "Critical"
        case .unreachable: return "Unreachable"
        }
    }

    var symbol: String {
        switch self {
        case .clear: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .critical: return "exclamationmark.octagon.fill"
        case .unreachable: return "network.slash"
        }
    }

    var tint: Color {
        switch self {
        case .clear: return .green
        case .info: return .blue
        case .warning: return .orange
        case .critical, .unreachable: return .red
        }
    }
}

private func servers(_ n: Int) -> String { n == 1 ? "1 server" : "\(n) servers" }

/// Everything a family needs, derived from the content: one place for the wording.
private struct Presentation {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    /// Compact line for inline and circular families.
    let short: String

    init(_ content: HealthWidgetContent) {
        switch content {
        case .locked:
            self = Self(
                symbol: "lock.fill", tint: .secondary, title: "Full Access needed",
                detail: "Open Nodex to unlock server health.", short: "Locked")
        case .unavailable:
            self = Self(
                symbol: "questionmark.circle", tint: .secondary, title: "No health data",
                detail: "Open Nodex and let a background check finish.", short: "No data")
        case .empty:
            self = Self(
                symbol: "server.rack", tint: .secondary, title: "No servers checked",
                detail: "Turn on background alerts for a server in Nodex.", short: "None")
        case .allClear(let n):
            self = Self(
                symbol: HealthWidgetStatus.clear.symbol, tint: HealthWidgetStatus.clear.tint,
                title: "All clear", detail: "\(servers(n)) checked, no findings.", short: "All clear")
        case .stale(let n):
            self = Self(
                symbol: "clock.badge.exclamationmark", tint: .orange, title: "Out of date",
                detail: "\(servers(n)) not checked for over an hour. iOS decides when checks run; open Nodex to refresh.",
                short: "Out of date")
        case .attention(let a):
            let incomplete = [
                a.partialCount > 0 ? "\(a.partialCount) partial" : nil,
                a.staleCount > 0 ? "\(a.staleCount) out of date" : nil,
            ].compactMap { $0 }.joined(separator: ", ")
            let breakdown = HealthWidgetStatus.allCases.reversed().compactMap { status -> String? in
                guard status != .clear, let n = a.fresh[status] else { return nil }
                return "\(n) \(status.title.lowercased())"
            }.joined(separator: ", ")
            if a.worst == .clear {
                self = Self(
                    symbol: "checkmark.circle", tint: .green, title: "Clear, incomplete",
                    detail: incomplete, short: "Incomplete")
            } else {
                self = Self(
                    symbol: a.worst.symbol, tint: a.worst.tint, title: a.worst.title,
                    detail: incomplete.isEmpty ? breakdown : "\(breakdown); \(incomplete)",
                    short: breakdown)
            }
        }
    }

    private init(symbol: String, tint: Color, title: String, detail: String, short: String) {
        self.symbol = symbol
        self.tint = tint
        self.title = title
        self.detail = detail
        self.short = short
    }

    var spoken: String { detail.isEmpty ? title : "\(title). \(detail)" }
}

struct HealthWidgetEntryView: View {
    let entry: HealthWidgetEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let p = Presentation(entry.content)
        Group {
            switch family {
            case .accessoryInline:
                Label(p.short.isEmpty ? p.title : "\(p.title): \(p.short)", systemImage: p.symbol)
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 1) {
                        Image(systemName: p.symbol).font(.title3).widgetAccentable()
                        Text(p.short).font(.system(size: 9, weight: .semibold)).minimumScaleFactor(0.5)
                            .lineLimit(2).multilineTextAlignment(.center)
                    }.padding(4)
                }
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Label(p.title, systemImage: p.symbol).font(.headline).widgetAccentable()
                    if !p.detail.isEmpty {
                        Text(p.detail).font(.caption2).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .systemMedium:
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: p.symbol).font(.system(size: 40)).foregroundStyle(p.tint)
                        .widgetAccentable()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(p.title).font(.title3.bold())
                        if !p.detail.isEmpty { Text(p.detail).font(.subheadline) }
                        Text("Server Health").font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
            default:
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: p.symbol).font(.title).foregroundStyle(p.tint).widgetAccentable()
                    Text(p.title).font(.headline)
                    if !p.detail.isEmpty { Text(p.detail).font(.caption).lineLimit(4) }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Server health. \(p.spoken)")
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

#Preview("Small", as: .systemSmall) {
    HealthWidget()
} timeline: {
    HealthWidgetEntry.sample
    HealthWidgetEntry(date: .now, content: .allClear(servers: 3))
    HealthWidgetEntry(date: .now, content: .locked)
}
