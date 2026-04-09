import Foundation

public enum SubscriptionProductIDParser {
    public static func parse(_ raw: String) -> [String] {
        raw
            .split(whereSeparator: { $0 == "," || $0.isWhitespace || $0 == ";" })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
