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
        jsonObjects(raw).map { json in
            let labels = json["Labels"] as? String ?? ""
            var composeProject: String?
            var composeService: String?
            var podName = (json["PodName"] as? String ?? json["Pod"] as? String)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            for pair in labels.components(separatedBy: ",") {
                let kv = pair.components(separatedBy: "=")
                guard kv.count >= 2 else { continue }
                let k = kv[0].trimmingCharacters(in: .whitespaces)
                let v = kv[1...].joined(separator: "=").trimmingCharacters(in: .whitespaces)
                if ["com.docker.compose.project", "io.podman.compose.project"].contains(k) { composeProject = v }
                if ["com.docker.compose.service", "io.podman.compose.service"].contains(k) { composeService = v }
                if ["io.podman.pod.name", "podman.pod.name"].contains(k), !v.isEmpty { podName = v }
            }
            let portsRaw = json["Ports"] as? String ?? ""
            return ParsedContainer(
                id: json["ID"] as? String ?? "",
                name: (json["Names"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                image: json["Image"] as? String ?? "",
                imageID: json["ImageID"] as? String ?? "",
                state: (json["State"] as? String ?? "").lowercased(),
                statusString: json["Status"] as? String ?? "",
                ports: portsRaw.isEmpty ? [] : portsRaw
                    .components(separatedBy: ", ")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty },
                command: json["Command"] as? String ?? "",
                createdAt: json["CreatedAt"] as? String ?? "",
                composeProject: composeProject,
                composeService: composeService,
                podName: podName
            )
        }
    }

    public static func stats(raw: String) -> [ParsedContainerStats] {
        jsonObjects(raw).map { json in
            func parsePercent(_ s: String) -> Double {
                Double(s.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)) ?? 0
            }
            func splitIO(_ s: String) -> (Int64, Int64) {
                let parts = s.components(separatedBy: " / ")
                return (bytes(fromSize: parts.first ?? ""), bytes(fromSize: parts.last ?? ""))
            }
            let (memUsed, memLimit) = splitIO(json["MemUsage"] as? String ?? "0B / 0B")
            let (netRx, netTx) = splitIO(json["NetIO"] as? String ?? "0B / 0B")
            let (blockR, blockW) = splitIO(json["BlockIO"] as? String ?? "0B / 0B")
            return ParsedContainerStats(
                id: json["ID"] as? String ?? json["Container"] as? String ?? "",
                name: (json["Name"] as? String ?? json["Container"] as? String ?? "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                cpuPercent: parsePercent(json["CPUPerc"] as? String ?? "0%"),
                memUsageBytes: memUsed,
                memLimitBytes: memLimit,
                memPercent: parsePercent(json["MemPerc"] as? String ?? "0%"),
                netRxBytes: netRx,
                netTxBytes: netTx,
                blockReadBytes: blockR,
                blockWriteBytes: blockW,
                pids: Int(json["PIDs"] as? String ?? "0") ?? 0
            )
        }
    }

    public static func bytes(fromSize s: String) -> Int64 {
        let parts = s.trimmingCharacters(in: .whitespaces).components(separatedBy: " ")
        guard let num = Double(parts.first ?? "") else { return 0 }
        let unit = parts.last?.lowercased() ?? ""
        switch unit {
        case "b": return Int64(num)
        case "kb", "kib": return Int64(num * 1024)
        case "mb", "mib": return Int64(num * 1024 * 1024)
        case "gb", "gib": return Int64(num * 1024 * 1024 * 1024)
        case "tb", "tib": return Int64(num * 1024 * 1024 * 1024 * 1024)
        default: return Int64(num)
        }
    }

    private static func jsonObjects(_ raw: String) -> [[String: Any]] {
        raw.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let trimmed = String(line).trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
    }
}
