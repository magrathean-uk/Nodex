import Foundation

/// A container row parsed from `<docker|podman> ps -a --format '{{json .}}'`.
public struct ParsedContainer: Equatable, Sendable {
    public var id: String
    public var name: String
    public var image: String
    public var imageID: String
    public var state: String
    public var statusString: String
    public var ports: [String]
    public var command: String
    public var createdAt: String
    public var composeProject: String?
    public var composeService: String?
    public var podName: String?
    /// Nil when the container has no health check.
    public var health: ContainerHealthCheck?
}

/// A stats row parsed from `<docker|podman> stats --no-stream --format '{{json .}}'`. Docker prints "--" for a
/// value it could not read; such a value is nil here, never 0.
public struct ParsedContainerStats: Equatable, Sendable {
    public var id: String
    public var name: String
    public var cpuPercent: Double?
    public var memUsageBytes: Int64?
    public var memLimitBytes: Int64?
    public var memPercent: Double?
    public var netRxBytes: Int64?
    public var netTxBytes: Int64?
    public var blockReadBytes: Int64?
    public var blockWriteBytes: Int64?
    public var pids: Int?
}

/// A row parsed from `<docker|podman> events --format '{{json .}}'`.
public struct ParsedContainerEvent: Equatable, Sendable {
    public var id: String
    public var timestamp: Date
    public var action: String
    public var actorName: String
    public var detail: String
}

/// Pure parsers for container runtime output, kept here so `swift test` covers them.
public enum DockerOutputParser {
    public static func containers(raw: String) -> [ParsedContainer] {
        // Every list, lookup and action is keyed by the ID, so a row without one or a repeat cannot be used.
        var knownIDs: Set<String> = []
        return jsonObjects(raw).map { json -> ParsedContainer in
            // Docker: "ID", "Names" and "Labels" are strings. Podman: "Id", "Names" is an
            // array, "Labels" a map, "Command" an array, and "Created" replaces "CreatedAt".
            let labels = labelPairs(json["Labels"])
            // The original parser walked Docker's sorted label string and the last match won, so
            // io.podman.* beat com.docker.*; a label with an empty value never counts for pods.
            func label(_ keys: [String], allowEmpty: Bool = true) -> String? {
                labels.last { keys.contains($0.key) && (allowEmpty || !$0.value.isEmpty) }?.value
            }
            let podName = [label(["io.podman.pod.name", "podman.pod.name"], allowEmpty: false),
                           json["PodName"] as? String, json["Pod"] as? String]
                .compactMap { $0?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
                .first { !$0.isEmpty }
            let names = json["Names"] as? [String] ?? [json["Names"] as? String ?? ""]
            let command = json["Command"] as? [String] ?? [json["Command"] as? String ?? ""]
            let created = json["CreatedAt"] as? String ?? ""
            let state = (json["State"] as? String ?? "").lowercased()
            let status = json["Status"] as? String ?? ""
            return ParsedContainer(
                id: json["ID"] as? String ?? json["Id"] as? String ?? "",
                name: (names.first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                image: json["Image"] as? String ?? "",
                imageID: json["ImageID"] as? String ?? "",
                state: state,
                statusString: status.isEmpty ? state : status,
                ports: publishedPorts(json["Ports"]),
                command: command.joined(separator: " "),
                createdAt: created.isEmpty ? json["Created"] as? String ?? "" : created,
                composeProject: label(["com.docker.compose.project", "io.podman.compose.project"]),
                composeService: label(["com.docker.compose.service", "io.podman.compose.service"]),
                podName: podName,
                health: healthCheck(field: json["HealthStatus"] as? String, status: status)
            )
        }
        .filter { !$0.id.isEmpty && knownIDs.insert($0.id).inserted }
    }

    /// Docker prints one string, "0.0.0.0:8080->80/tcp, 443/tcp". Podman prints an array of mappings, written
    /// here the way Docker writes them.
    private static func publishedPorts(_ value: Any?) -> [String] {
        if let mappings = value as? [[String: Any]] {
            return mappings.compactMap(publishedPort)
        }
        return (value as? String ?? "").components(separatedBy: ", ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Podman 4 and 5 use host_ip, host_port and container_port; Podman 3 hostIP, hostPort and containerPort.
    private static func publishedPort(_ mapping: [String: Any]) -> String? {
        func port(_ keys: [String]) -> Int? {
            keys.lazy.compactMap { count(mapping[$0]) }.first { (1...65_535).contains($0) }
        }
        guard let container = port(["container_port", "containerPort"]) else { return nil }
        let length = min(max(count(mapping["range"]) ?? 1, 1), 65_535)
        func span(_ first: Int) -> String {
            length == 1 ? "\(first)" : "\(first)-\(min(first + length - 1, 65_535))"
        }
        let transport = mapping["protocol"] as? String ?? ""
        let target = "\(span(container))/\(transport.isEmpty ? "tcp" : transport)"
        guard let host = port(["host_port", "hostPort"]) else { return target }
        let ip = mapping["host_ip"] as? String ?? mapping["hostIP"] as? String ?? ""
        let address = ip.isEmpty ? "0.0.0.0" : (ip.contains(":") ? "[\(ip)]" : ip)
        return "\(address):\(span(host))->\(target)"
    }

    /// Newer Docker prints HealthStatus; older Docker adds it to Status, "Up 2 hours (unhealthy)". Podman's JSON
    /// has only the health word in Status.
    private static func healthCheck(field: String?, status: String) -> ContainerHealthCheck? {
        let status = status.lowercased()
        for word in [field?.lowercased(), status] {
            if let word, let health = ContainerHealthCheck(rawValue: word) { return health }
        }
        if status.contains("(unhealthy)") { return .unhealthy }
        if status.contains("(healthy)") { return .healthy }
        if status.contains("(health: starting)") || status.contains("(starting)") { return .starting }
        return nil
    }

    /// Labels in reading order: Podman's map sorted by key (as Docker sorts its string), or
    /// Docker's "k=v,k=v" string as printed.
    private static func labelPairs(_ value: Any?) -> [(key: String, value: String)] {
        if let map = value as? [String: Any] {
            return map.compactMapValues { $0 as? String }.sorted { $0.key < $1.key }
                .map { (key: $0.key, value: $0.value) }
        }
        return (value as? String ?? "").components(separatedBy: ",").compactMap { pair in
            let kv = pair.components(separatedBy: "=")
            guard kv.count >= 2 else { return nil }
            return (key: kv[0].trimmingCharacters(in: .whitespaces),
                    value: kv[1...].joined(separator: "=").trimmingCharacters(in: .whitespaces))
        }
    }

    public static func stats(raw: String) -> [ParsedContainerStats] {
        jsonObjects(raw).map { json in
            // Docker prints strings ("1.7MiB / 3.8GiB"); Podman prints raw numbers
            // (MemUsage, MemLimit, BlockInput, BlockOutput in bytes, Network per interface).
            let (memUsed, memLimit) = json["MemUsage"] is String
                ? splitIO(json["MemUsage"] as? String)
                : (bytes(json["MemUsage"]), bytes(json["MemLimit"]))
            let netIO = splitIO(json["NetIO"] as? String)
            // Podman 4.x: NetInput/NetOutput numbers; 5+: Network map per interface.
            var received = [netIO.0, bytes(json["NetInput"])]
            var sent = [netIO.1, bytes(json["NetOutput"])]
            if let nets = json["Network"] as? [String: Any] {
                for case let iface as [String: Any] in nets.values {
                    received.append(bytes(iface["RxBytes"]))
                    sent.append(bytes(iface["TxBytes"]))
                }
            }
            let (blockR, blockW) = json["BlockIO"] is String
                ? splitIO(json["BlockIO"] as? String)
                : (bytes(json["BlockInput"]), bytes(json["BlockOutput"]))
            let id = json["ID"] as? String ?? json["ContainerID"] as? String ?? json["Container"] as? String ?? ""
            let name = json["Name"] as? String ?? json["Container"] as? String ?? ""
            return ParsedContainerStats(
                id: id,
                name: name.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                cpuPercent: percent(json["CPUPerc"] ?? json["CPU"]),
                memUsageBytes: memUsed,
                memLimitBytes: memLimit,
                memPercent: percent(json["MemPerc"]),
                netRxBytes: total(received),
                netTxBytes: total(sent),
                blockReadBytes: blockR,
                blockWriteBytes: blockW,
                pids: count(json["PIDs"])
            )
        }
    }

    /// Newest first. Docker prints Action, Actor.Attributes and a numeric time. Podman prints Status, Name, ID,
    /// Image and top-level Attributes; its time is a number since Podman 5 and RFC 3339 text before.
    public static func events(raw: String) -> [ParsedContainerEvent] {
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime]
        return jsonObjects(raw).compactMap { json -> ParsedContainerEvent? in
            func text(_ keys: String...) -> String? {
                keys.lazy
                    .compactMap { (json[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty }
            }
            // An event without a readable time has no place in a dated period, least of all "now".
            guard let timestamp = eventTime(json, dates: dates) else { return nil }
            let actor = json["Actor"] as? [String: Any]
            let attributes = actor?["Attributes"] as? [String: Any] ?? json["Attributes"] as? [String: Any]
            let action = text("Action", "status", "Status") ?? "event"
            let id = text("id", "ID") ?? actor?["ID"] as? String
            let shortID = id.map { String($0.prefix(12)) } ?? "container"
            let name = (attributes?["name"] as? String ?? text("Name") ?? shortID)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

            var details = ["exitCode", "signal", "health_status", "image"].compactMap { key -> String? in
                guard let value = attributes?[key] as? String, !value.isEmpty else { return nil }
                return "\(key)=\(value)"
            }
            if !details.contains(where: { $0.hasPrefix("exitCode=") }), let code = count(json["ContainerExitCode"]) {
                details.insert("exitCode=\(code)", at: 0)
            }
            if !details.contains(where: { $0.hasPrefix("image=") }), let image = text("from", "Image") {
                details.append("image=\(image)")
            }
            return ParsedContainerEvent(
                id: "\(id ?? name)|\(action)|\(timestamp.timeIntervalSince1970)",
                timestamp: timestamp,
                action: action,
                actorName: name,
                detail: details.joined(separator: " • ")
            )
        }
        .sorted { $0.timestamp > $1.timestamp }
    }

    private static func eventTime(_ json: [String: Any], dates: ISO8601DateFormatter) -> Date? {
        for key in ["timeNano", "TimeNano", "time", "Time"] {
            if let number = (json[key] as? NSNumber)?.doubleValue, number.isFinite, number > 0 {
                // Seconds have ten digits until the year 2286; anything longer is nanoseconds.
                return Date(timeIntervalSince1970: number > 9_999_999_999 ? number / 1_000_000_000 : number)
            }
            if let text = json[key] as? String, let date = date(fromRFC3339: text, dates: dates) { return date }
        }
        return nil
    }

    /// The formatter takes three fraction digits at most; Podman prints up to nine.
    private static func date(fromRFC3339 text: String, dates: ISO8601DateFormatter) -> Date? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let dot = text.firstIndex(of: ".") else { return dates.date(from: text) }
        let digits = text[text.index(after: dot)...].prefix { $0.isASCII && $0.isNumber }
        guard let fraction = Double("0.\(digits)"),
              let whole = dates.date(from: String(text[..<dot]) + String(text[digits.endIndex...]))
        else { return nil }
        return whole.addingTimeInterval(fraction)
    }

    /// Parses Docker's human sizes ("4.926MiB", "1.2kB", "0B", "4.9 MiB"): kB/MB/GB/TB are
    /// powers of 1000, KiB/MiB/GiB/TiB powers of 1024. Anything else ("--", "", junk) is no reading.
    public static func bytes(fromSize text: String) -> Int64? {
        let s = text.trimmingCharacters(in: .whitespaces)
        var number = s.prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
        // Docker prints 999,500..999,999 bytes as "1e+03kB": keep a complete exponent.
        let rest = s.dropFirst(number.count)
        if rest.first == "e" || rest.first == "E" {
            let digits = rest.dropFirst().drop { $0 == "+" || $0 == "-" }
            if let first = digits.first, first.isASCII, first.isNumber {
                let exponent = digits.prefix { $0.isASCII && $0.isNumber }
                number = s.prefix(number.count + (rest.count - digits.count) + exponent.count)
            }
        }
        guard let value = Double(number), !value.isNaN else { return nil }
        let unit = s.dropFirst(number.count).trimmingCharacters(in: .whitespaces).lowercased()
        let factor: Double
        switch unit {
        case "", "b": factor = 1
        case "kb": factor = 1e3
        case "mb": factor = 1e6
        case "gb": factor = 1e9
        case "tb": factor = 1e12
        case "pb": factor = 1e15
        case "kib": factor = 1024
        case "mib": factor = 1024 * 1024
        case "gib": factor = 1024 * 1024 * 1024
        case "tib": factor = 1024 * 1024 * 1024 * 1024
        case "pib": factor = 1024 * 1024 * 1024 * 1024 * 1024
        default: return nil
        }
        return clampedInt64((value * factor).rounded())
    }

    /// Non-trapping Double to Int64: anything at or beyond Int64.max saturates; NaN and negatives are 0.
    private static func clampedInt64(_ d: Double) -> Int64 {
        if d.isNaN || d <= 0 { return 0 }
        return d < 9.2e18 ? Int64(d) : Int64.max
    }

    /// The sum of the values that were read; nil when none was.
    private static func total(_ values: [Int64?]) -> Int64? {
        let read = values.compactMap { $0 }
        guard !read.isEmpty else { return nil }
        var sum: Int64 = 0
        for value in read {
            let (next, overflow) = sum.addingReportingOverflow(value)
            sum = overflow ? Int64.max : next
        }
        return sum
    }

    private static func splitIO(_ s: String?) -> (Int64?, Int64?) {
        let parts = (s ?? "").components(separatedBy: "/")
        guard parts.count == 2 else { return (nil, nil) }
        return (bytes(fromSize: parts[0]), bytes(fromSize: parts[1]))
    }

    private static func bytes(_ value: Any?) -> Int64? {
        if let s = value as? String { return bytes(fromSize: s) }
        return number(value).map(clampedInt64)
    }

    private static func percent(_ value: Any?) -> Double? { number(value) }

    private static func count(_ value: Any?) -> Int? { number(value).map { Int(clampedInt64($0)) } }

    /// A finite number that is not negative, printed as a JSON number or as text with an optional "%".
    private static func number(_ value: Any?) -> Double? {
        let number: Double?
        if let json = value as? NSNumber {
            number = json.doubleValue
        } else {
            let text = (value as? String ?? "").replacingOccurrences(of: "%", with: "")
            number = Double(text.trimmingCharacters(in: .whitespaces))
        }
        guard let number, number.isFinite, number >= 0 else { return nil }
        return number
    }

    private static func jsonObjects(_ raw: String) -> [[String: Any]] {
        // A pty adds ESC[2J ESC[1;1H (no newline) before the first row and CRLF line ends.
        let cleaned = raw.replacingOccurrences(
            of: "\u{1B}(\\[[0-?]*[ -/]*[@-~]|[@-Z\\\\-_])", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r", with: "")
        return cleaned.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let trimmed = String(line).trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
    }
}
