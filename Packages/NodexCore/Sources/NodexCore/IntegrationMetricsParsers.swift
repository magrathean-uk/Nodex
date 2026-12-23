import Foundation

public enum PrometheusTextParser {
    public static func parse(_ raw: String) -> [String: Double] {
        var result: [String: Double] = [:]
        for line in raw.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let parts = trimmed.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2, let value = Double(parts[1]) else { continue }
            let key = parts[0].split(separator: "{", maxSplits: 1).first.map(String.init) ?? String(parts[0])
            result[key] = value
        }
        return result
    }
}

public enum GlancesJSONParser {
    public static func parse(_ raw: String) -> [String: Double] {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        var result: [String: Double] = [:]
        flatten(object, prefix: "", into: &result)
        return result
    }

    private static func flatten(_ object: [String: Any], prefix: String, into result: inout [String: Double]) {
        for (key, value) in object {
            let path = prefix.isEmpty ? key : "\(prefix).\(key)"
            if let number = value as? NSNumber {
                result[path] = number.doubleValue
            } else if let nested = value as? [String: Any] {
                flatten(nested, prefix: path, into: &result)
            }
        }
    }
}
