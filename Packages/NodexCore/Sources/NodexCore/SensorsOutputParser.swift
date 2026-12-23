import Foundation

/// One temperature reading from lm-sensors output. The app maps it onto its own TemperatureReading.
public struct SensorReading: Equatable, Sendable {
    public let sensorName: String
    public let label: String
    public let currentCelsius: Double
    public let highCelsius: Double?
    public let criticalCelsius: Double?

    public init(
        sensorName: String, label: String, currentCelsius: Double,
        highCelsius: Double?, criticalCelsius: Double?
    ) {
        self.sensorName = sensorName
        self.label = label
        self.currentCelsius = currentCelsius
        self.highCelsius = highCelsius
        self.criticalCelsius = criticalCelsius
    }
}

/// Parses `sensors -j` JSON or the plain-text `sensors` format (the probe tries -j first, then plain).
public enum SensorsOutputParser {
    // A real host stays far below these; without them a hostile one decides how long the parse takes.
    private static let maxJSONBytes = 262_144
    private static let maxLineBytes = 512
    private static let maxReadings = 1_024

    public static func parse(_ raw: String) -> [SensorReading] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") { return parseJSON(trimmed) }
        return parseText(raw)
    }

    // MARK: - JSON

    /// chip -> { "Adapter": String, feature -> { "tempN_input": Double, "tempN_max": Double, "tempN_crit": Double } }.
    /// Only `tempN_input` features become readings; fans, voltages, power and non-finite values are skipped.
    private static func parseJSON(_ raw: String) -> [SensorReading] {
        guard raw.utf8.count <= maxJSONBytes, let data = raw.data(using: .utf8),
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return [] }

        var readings: [SensorReading] = []
        for chip in root.keys.sorted(by: naturalOrder) {
            guard let features = root[chip] as? [String: Any] else { continue }
            var found: [(index: Int, label: String, reading: SensorReading)] = []
            for (label, value) in features {
                guard let feature = value as? [String: Any] else { continue }
                for (key, raw) in feature {
                    guard let index = tempIndex(key, suffix: "_input"),
                        let current = finite(raw)
                    else { continue }
                    let reading = SensorReading(
                        sensorName: chip, label: label, currentCelsius: current,
                        highCelsius: finite(feature["temp\(index)_max"]),
                        criticalCelsius: finite(feature["temp\(index)_crit"]))
                    found.append((index, label, reading))
                }
            }
            found.sort { $0.index != $1.index ? $0.index < $1.index : naturalOrder($0.label, $1.label) }
            readings += found.map(\.reading)
            if readings.count >= maxReadings { break }
        }
        return Array(readings.prefix(maxReadings))
    }

    private static func naturalOrder(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }

    private static func tempIndex(_ key: String, suffix: String) -> Int? {
        guard key.hasPrefix("temp"), key.hasSuffix(suffix) else { return nil }
        return Int(key.dropFirst(4).dropLast(suffix.count))
    }

    private static func finite(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber else { return nil }
        #if canImport(Darwin)
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        #else
            // `is Bool` can also accept a bridged 0 or 1 here; JSON booleans are the two shared objects.
            guard number !== NSNumber(value: true), number !== NSNumber(value: false) else { return nil }
        #endif
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    // MARK: - Plain text

    private static func parseText(_ raw: String) -> [SensorReading] {
        var readings: [SensorReading] = []
        var currentSensor = ""

        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)

        // Parse patterns like "+45.0°C" or "45.0°C" or "(high = +85.0°C, crit = +100.0°C)". A match never
        // starts inside a number, so a long run of digits is read once, not once from every digit.
        let tempPattern = #"(?<![\d.])([+-]?\d+(?:\.\d+)?)\s*°?C"#
        guard let regex = try? NSRegularExpression(pattern: tempPattern) else { return [] }

        for line in lines {
            guard line.utf8.count <= maxLineBytes else { continue }
            guard readings.count < maxReadings else { break }
            let lineStr = String(line)

            // New sensor block (line without leading whitespace that's not empty)
            if !lineStr.isEmpty && !lineStr.hasPrefix(" ") && !lineStr.hasPrefix("\t")
                && !lineStr.contains(":")
            {
                currentSensor = lineStr.trimmingCharacters(in: .whitespaces)
                continue
            }

            // Temperature reading line (contains °C or +XX.X)
            guard lineStr.contains("°C") || lineStr.contains("+") && lineStr.contains(".") else {
                continue
            }

            let parts = lineStr.split(separator: ":")
            guard parts.count >= 2 else { continue }

            let label = String(parts[0]).trimmingCharacters(in: .whitespaces)
            let valuePart = String(parts[1])

            // Extract temperature value
            var current: Double?
            var high: Double?
            var critical: Double?

            let nsRange = NSRange(valuePart.startIndex..., in: valuePart)
            let matches = regex.matches(in: valuePart, range: nsRange)

            for (index, match) in matches.enumerated() {
                if let range = Range(match.range(at: 1), in: valuePart) {
                    // A few hundred digits read as infinity, which is no temperature; the JSON path skips it too.
                    let tempValue = Double(valuePart[range]).flatMap { $0.isFinite ? $0 : nil }
                    if index == 0 {
                        current = tempValue
                    } else if valuePart.lowercased().contains("high") && index == 1 {
                        high = tempValue
                    } else if valuePart.lowercased().contains("crit") {
                        critical = tempValue
                    }
                }
            }

            guard let currentTemp = current else { continue }

            readings.append(
                SensorReading(
                    sensorName: currentSensor, label: label, currentCelsius: currentTemp,
                    highCelsius: high, criticalCelsius: critical))
        }

        return readings
    }
}
