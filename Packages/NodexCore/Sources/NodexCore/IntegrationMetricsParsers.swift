import Foundation

public enum PrometheusTextParser {
    /// The key keeps the label set, because each label set is a series of its own.
    public static func parse(_ raw: String) -> [String: Double] {
        var result: [String: Double] = [:]
        for line in raw.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), let keyEnd = seriesEnd(trimmed) else { continue }
            // "name{labels} value [timestamp]"
            guard let first = trimmed[keyEnd...].split(whereSeparator: \.isWhitespace).first,
                  let value = Double(first)
            else { continue }
            result[String(trimmed[..<keyEnd])] = value
        }
        return result
    }

    /// The end of the name and its labels. A quoted label value may hold spaces, braces and escaped quotes.
    private static func seriesEnd(_ line: String) -> String.Index? {
        guard let brace = line.firstIndex(of: "{") else {
            return line.firstIndex(where: \.isWhitespace)
        }
        var isQuoted = false
        var isEscaped = false
        for index in line[brace...].indices {
            let character = line[index]
            if isEscaped {
                isEscaped = false
            } else if isQuoted, character == "\\" {
                isEscaped = true
            } else if character == "\"" {
                isQuoted.toggle()
            } else if !isQuoted, character == "}" {
                return line.index(after: index)
            }
        }
        return nil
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

/// Netdata's /api/v1/data answer: "labels" names the columns and each row of "data" holds one point in time.
public enum NetdataJSONParser {
    public static func parse(_ raw: String, chart: String) -> [String: Double] {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let labels = object["labels"] as? [String],
              let row = (object["data"] as? [[Any]])?.first
        else { return [:] }
        var result: [String: Double] = [:]
        for (label, value) in zip(labels, row) where label != "time" {
            // A gap in the chart is null, which is no reading.
            guard let number = value as? NSNumber else { continue }
            result["netdata.\(chart).\(label)"] = number.doubleValue
        }
        return result
    }
}

public struct IntegrationMetricsReport: Equatable, Sendable {
    public struct Source: Equatable, Sendable {
        public var name: String
        public var metrics: [String: Double]
    }

    /// The tools that answered with metrics.
    public var sources: [Source]
    /// The tools that are there but could not be read. One that does not run is in neither list.
    public var notChecked: [LinuxMonitorFinding]

    /// Up to `limit` metrics of each tool, and how many more it has.
    public func metricLines(limit: Int) -> [String] {
        sources.flatMap { source in
            let shown = source.metrics.sorted { $0.key < $1.key }.prefix(max(0, limit))
            var lines = shown.map { "\($0.key) = \(String(format: "%.3f", $0.value))" }
            let hidden = source.metrics.count - shown.count
            if hidden > 0 { lines.append("... and \(hidden) more from \(source.name)") }
            return lines
        }
    }
}

public enum IntegrationMetricsPolicy {
    private static let netdataChart = "system.cpu"

    public static var command: String {
        """
        set +e
        \(probe("PROMETHEUS", "http://127.0.0.1:9100/metrics"))
        \(probe("GLANCES", "http://127.0.0.1:61208/api/4/all"))
        \(probe("NETDATA", "http://127.0.0.1:19999/api/v1/data?chart=\(netdataChart)&points=1"))
        """
    }

    /// curl exits 7 when nothing listens on the port. Any other failure comes from a tool that is there. An
    /// answer may lack its last line break, so the state brings its own.
    private static func probe(_ section: String, _ url: String) -> String {
        """
        printf '\\n[\(section)]\\n'
        if command -v curl >/dev/null 2>&1; then
          curl -fsS --connect-timeout 2 --max-time 4 '\(url)' 2>/dev/null </dev/null
          case $? in 0) printf '\\nNODEX:ok\\n' ;; 7) printf '\\nNODEX:absent\\n' ;; *) printf '\\nNODEX:failed\\n' ;; esac
        else printf 'NODEX:no-tool\\n'; fi
        """
    }

    public static func parse(_ raw: String) -> IntegrationMetricsReport {
        let sections = splitSections(raw)
        var report = IntegrationMetricsReport(sources: [], notChecked: [])
        var hasCurl = true

        func read(_ section: String, _ name: String, _ parse: (String) -> [String: Double]) {
            let text = sections[section] ?? ""
            switch probeState(text) {
            case .ok:
                let body = text.split(separator: "\n").filter { !$0.hasPrefix(ProbeState.prefix) }.joined(separator: "\n")
                let metrics = parse(body)
                if metrics.isEmpty {
                    report.notChecked.append(notChecked(name, "its answer holds no metrics that Nodex can read."))
                } else {
                    report.sources.append(.init(name: name, metrics: metrics))
                }
            case .absent:
                break
            case .noTool:
                hasCurl = false
            default:
                report.notChecked.append(notChecked(name, "it did not give a usable answer on localhost."))
            }
        }

        read("PROMETHEUS", "Prometheus node exporter", PrometheusTextParser.parse)
        read("GLANCES", "Glances", GlancesJSONParser.parse)
        read("NETDATA", "Netdata") { NetdataJSONParser.parse($0, chart: netdataChart) }
        if !hasCurl {
            report.notChecked.append(notChecked("Integrations", "curl is not installed on the server."))
        }
        return report
    }
}
