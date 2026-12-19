import Foundation

/// How a metric row shows its value: counters may roll, technical identifiers keep their order and wrap,
/// plain status text just changes.
public enum ValueRowKind: Equatable, Sendable {
    case number
    case technical
    case text
}

public enum ValueRowPolicy {
    /// Addresses, paths, unit names and hostnames are technical; short figures with an optional unit
    /// ("42%", "1.2 MB/s", "14:30") are numbers; anything else is plain text.
    public static func classify(_ value: String) -> ValueRowKind {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .text }
        let tokens = trimmed.split(separator: " ")
        let singleToken = tokens.count == 1
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") || trimmed.contains(where: { "@_\\".contains($0) }) {
            return .technical
        }
        // One unbroken token with two or more dots (IPv4, hostname, kernel version) or colons (IPv6, MAC).
        if singleToken, trimmed.filter({ $0 == "." }).count >= 2 || trimmed.filter({ $0 == ":" }).count >= 2 {
            return .technical
        }
        if tokens.count <= 2, let first = tokens.first?.first, first.isNumber || first == "-" || first == "+",
            trimmed.contains(where: \.isNumber)
        {
            return .number
        }
        return .text
    }

    /// Only a changing figure should roll like a counter.
    public static func usesNumericTransition(_ value: String) -> Bool {
        classify(value) == .number
    }

    /// Fleet wording shared by the board: one label for favourites everywhere (UK spelling).
    public static let favouritesLabel = "Favourites"

    public static func moreExceptions(_ count: Int, locale: Locale = .current) -> String {
        let n = count.formatted(.number.locale(locale))
        return count == 1 ? "\(n) more exception in this view" : "\(n) more exceptions in this view"
    }

    /// "3 of 10 reporting now, 2 delayed, ..." with localised numbers.
    public static func coverageSummary(
        fresh: Int, total: Int, delayed: Int, stale: Int, unavailable: Int, neverObserved: Int,
        locale: Locale = .current
    ) -> String {
        func f(_ n: Int) -> String { n.formatted(.number.locale(locale)) }
        var parts = ["\(f(fresh)) of \(f(total)) reporting now"]
        if delayed > 0 { parts.append("\(f(delayed)) delayed") }
        if stale > 0 { parts.append("\(f(stale)) stale") }
        if unavailable > 0 { parts.append("\(f(unavailable)) unavailable") }
        if neverObserved > 0 { parts.append("\(f(neverObserved)) never observed") }
        return parts.joined(separator: ", ")
    }
}
