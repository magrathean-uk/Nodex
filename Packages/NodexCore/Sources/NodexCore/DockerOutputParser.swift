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

/// A stats row parsed from `<docker|podman> stats --no-stream --format '{{json .}}'`.
public struct ParsedContainerStats: Equatable, Sendable {
    public var id: String
    public var name: String
    public var cpuPercent: Double
    public var memUsageBytes: Int64
    public var memLimitBytes: Int64
    public var memPercent: Double
    public var netRxBytes: Int64
    public var netTxBytes: Int64
    public var blockReadBytes: Int64
    public var blockWriteBytes: Int64
    public var pids: Int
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
            let portsRaw = json["Ports"] as? String ?? ""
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
                ports: portsRaw.isEmpty ? [] : portsRaw
                    .components(separatedBy: ", ")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty },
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
            let (memUsed, memLimit): (Int64, Int64) = json["MemUsage"] is String
                ? splitIO(json["MemUsage"] as? String)
                : (bytes(json["MemUsage"]), bytes(json["MemLimit"]))
            var (netRx, netTx) = splitIO(json["NetIO"] as? String)
            // Podman 4.x: NetInput/NetOutput numbers; 5+: Network map per interface.
            netRx = saturatingAdd(netRx, bytes(json["NetInput"]))
            netTx = saturatingAdd(netTx, bytes(json["NetOutput"]))
            if let nets = json["Network"] as? [String: Any] {
                for case let iface as [String: Any] in nets.values {
                    netRx = saturatingAdd(netRx, bytes(iface["RxBytes"]))
                    netTx = saturatingAdd(netTx, bytes(iface["TxBytes"]))
                }
            }
            let (blockR, blockW): (Int64, Int64) = json["BlockIO"] is String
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
                netRxBytes: netRx,
                netTxBytes: netTx,
                blockReadBytes: blockR,
                blockWriteBytes: blockW,
                pids: clampedInt(percent(json["PIDs"]))
            )
        }
    }

    /// Parses Docker's human sizes ("4.926MiB", "1.2kB", "0B", "4.9 MiB"): kB/MB/GB/TB are
    /// powers of 1000, KiB/MiB/GiB/TiB powers of 1024. Anything else ("--", "", junk) is 0.
    public static func bytes(fromSize text: String) -> Int64 {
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
        guard let value = Double(number), !value.isNaN else { return 0 }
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
        default: return 0
        }
        return clampedInt64((value * factor).rounded())
    }

    /// Non-trapping Double to Int64: NaN, infinities of either sign, and negatives are 0 except
    /// +infinity and anything at or beyond Int64.max, which saturate.
    private static func clampedInt64(_ d: Double) -> Int64 {
        if d.isNaN || d <= 0 { return 0 }
        return d < 9.2e18 ? Int64(d) : Int64.max
    }

    private static func clampedInt(_ d: Double) -> Int {
        d.isFinite ? Int(clampedInt64(d)) : 0
    }

    private static func saturatingAdd(_ a: Int64, _ b: Int64) -> Int64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? Int64.max : sum
    }

    private static func splitIO(_ s: String?) -> (Int64, Int64) {
        let parts = (s ?? "").components(separatedBy: "/")
        guard parts.count == 2 else { return (0, 0) }
        return (bytes(fromSize: parts[0]), bytes(fromSize: parts[1]))
    }

    private static func bytes(_ value: Any?) -> Int64 {
        if let s = value as? String { return bytes(fromSize: s) }
        guard let d = (value as? NSNumber)?.doubleValue else { return 0 }
        return clampedInt64(d)
    }

    private static func percent(_ value: Any?) -> Double {
        if let n = value as? NSNumber { return n.doubleValue }
        let s = (value as? String ?? "").replacingOccurrences(of: "%", with: "")
        return Double(s.trimmingCharacters(in: .whitespaces)) ?? 0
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
