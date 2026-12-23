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
/// Nothing here names a server; only counts and times.
private struct Presentation {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    /// Circular family text: a bare count for a finding, else a short label.
    let compact: String
    /// Inline family text. Never repeats the title.
    let inlineText: String
    /// Partial, unchecked or out-of-date rows sit alongside what is shown (compact families mark it).
    let incomplete: Bool
    /// When the newest stored check ran, for families with room for an age.
    let lastChecked: Date?

    init(_ content: HealthWidgetContent) {
        let schedule = "iOS decides when checks run."
        switch content {
        case .unavailable:
            self = Self(
                symbol: "questionmark.circle", tint: .secondary, title: "No health data",
                detail: "Open Nodex and turn on background alerts for a server.", compact: "No data",
                inlineText: "No health data")
        case .empty:
            self = Self(
                symbol: "server.rack", tint: .secondary, title: "No servers checked",
                detail: "Turn on background alerts for a server in Nodex.", compact: "None",
                inlineText: "No servers checked")
        case .unchecked(let n):
            self = Self(
                symbol: "hourglass", tint: .secondary, title: "Not checked yet",
                detail: "\(servers(n)) waiting for a first check. \(schedule)", compact: "\(n)",
                inlineText: "\(n) not checked", incomplete: true)
        case .allClear(let n, let last):
            self = Self(
                symbol: HealthWidgetStatus.clear.symbol, tint: HealthWidgetStatus.clear.tint,
                title: "All clear", detail: "\(servers(n)) checked, no findings.", compact: "Clear",
                inlineText: "All clear", lastChecked: last)
        case .stale(let n, let partial, let unchecked, let last):
            let notes = [
                partial > 0 ? "\(partial) partial" : nil,
                unchecked > 0 ? "\(unchecked) unchecked" : nil,
            ].compactMap { $0 }.joined(separator: ", ")
            self = Self(
                symbol: "clock.badge.exclamationmark", tint: .orange, title: "Out of date",
                detail: "\(servers(n)) not checked for over an hour.\(notes.isEmpty ? "" : " \(notes).") \(schedule)",
                compact: "Old", inlineText: "Out of date", incomplete: !notes.isEmpty, lastChecked: last)
        case .attention(let a):
            let incomplete = [
                a.partialCount > 0 ? "\(a.partialCount) partial" : nil,
                a.staleCount > 0 ? "\(a.staleCount) out of date" : nil,
                a.uncheckedCount > 0 ? "\(a.uncheckedCount) unchecked" : nil,
                a.coverageUnknown ? "coverage unknown" : nil,
            ].compactMap { $0 }.joined(separator: ", ")
            let breakdown = HealthWidgetStatus.allCases.reversed().compactMap { status -> String? in
                guard status != .clear, let n = a.fresh[status] else { return nil }
                return "\(n) \(status.title.lowercased())"
            }.joined(separator: ", ")
            if a.worst == .clear {
                self = Self(
                    symbol: "checkmark.circle", tint: .green, title: "Clear, incomplete",
                    detail: incomplete, compact: "Part", inlineText: "Clear, incomplete",
                    incomplete: true, lastChecked: a.lastChecked)
            } else {
                // The worst fresh condition and its count; lesser findings stay in the detail.
                let worstCount = a.fresh[a.worst] ?? 0
                self = Self(
                    symbol: a.worst.symbol, tint: a.worst.tint, title: a.worst.title,
                    detail: incomplete.isEmpty ? breakdown : "\(breakdown); \(incomplete)",
                    compact: "\(worstCount)", inlineText: "\(worstCount) \(a.worst.title.lowercased())",
                    incomplete: !incomplete.isEmpty, lastChecked: a.lastChecked)
            }
        }
    }

    private init(
        symbol: String, tint: Color, title: String, detail: String, compact: String, inlineText: String,
        incomplete: Bool = false, lastChecked: Date? = nil
    ) {
        self.symbol = symbol
        self.tint = tint
        self.title = title
        self.detail = detail
        self.compact = compact
        self.inlineText = inlineText
        self.incomplete = incomplete
        self.lastChecked = lastChecked
    }

    /// The inline line, with a trailing marker when coverage is incomplete.
    var inline: String {
        incomplete && !inlineText.localizedCaseInsensitiveContains("incomplete")
            && !inlineText.localizedCaseInsensitiveContains("not checked") ? "\(inlineText) +" : inlineText
    }

    var spoken: String { detail.isEmpty ? title : "\(title). \(detail)" }
}

/// "Checked 5 min ago", updating itself; nothing when no check time is known.
private struct CheckedAge: View {
    let date: Date?
    var body: some View {
        if let date {
            Text("Checked \(date, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))")
        }
    }
}

struct HealthWidgetEntryView: View {
    let entry: HealthWidgetEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let p = Presentation(entry.content)
        Group {
            switch family {
            case .accessoryInline:
                Label(p.inline, systemImage: p.symbol)
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 1) {
                        Image(systemName: p.symbol).font(.title3).widgetAccentable()
                        Text(p.compact).font(.system(size: 9, weight: .semibold)).minimumScaleFactor(0.5)
                            .lineLimit(2).multilineTextAlignment(.center)
                    }.padding(4)
                    if p.incomplete {
                        Image(systemName: "ellipsis.circle.fill").font(.system(size: 10))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(3).widgetAccentable()
                    }
                }
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Label(p.title, systemImage: p.symbol).font(.headline).widgetAccentable()
                    if !p.detail.isEmpty {
                        Text(p.detail).font(.caption2).lineLimit(2)
                    }
                    CheckedAge(date: p.lastChecked).font(.caption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .systemMedium:
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: p.symbol).font(.system(size: 40)).foregroundStyle(p.tint)
                        .widgetAccentable()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(p.title).font(.title3.bold())
                        if !p.detail.isEmpty { Text(p.detail).font(.subheadline) }
                        CheckedAge(date: p.lastChecked).font(.caption).foregroundStyle(.secondary)
                        Text("Server Health").font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
            default:
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: p.symbol).font(.title).foregroundStyle(p.tint).widgetAccentable()
                    Text(p.title).font(.headline)
                    if !p.detail.isEmpty { Text(p.detail).font(.caption).lineLimit(4) }
                    CheckedAge(date: p.lastChecked).font(.caption2).foregroundStyle(.secondary)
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
    HealthWidgetEntry(date: .now, content: .allClear(servers: 3, lastChecked: nil))
}
