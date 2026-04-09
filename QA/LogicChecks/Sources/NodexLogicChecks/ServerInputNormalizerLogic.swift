import Foundation

public enum ServerInputNormalizerLogic {
    private static let whitespace = CharacterSet.whitespacesAndNewlines

    public static func host(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: whitespace)
        if value.lowercased().hasPrefix("ssh://") {
            value = String(value.dropFirst("ssh://".count))
        }
        if let slashIndex = value.firstIndex(of: "/") {
            value = String(value[..<slashIndex])
        }
        return value.trimmingCharacters(in: whitespace)
    }

    public static func username(_ raw: String) -> String {
        raw.trimmingCharacters(in: whitespace)
    }

    public static func displayName(_ raw: String, fallbackHost: String) -> String {
        let trimmed = raw.trimmingCharacters(in: whitespace)
        return trimmed.isEmpty ? fallbackHost : trimmed
    }

    public static func clampedPort(_ value: Int) -> Int {
        min(max(value, 1), 65_535)
    }

    public static func sanitizedPort(from raw: String, fallback: Int = 22) -> (port: Int, text: String) {
        let digits = raw.filter(\.isNumber)
        guard !digits.isEmpty else {
            return (clampedPort(fallback), "")
        }
        let port = clampedPort(Int(digits) ?? fallback)
        return (port, "\(port)")
    }
}
