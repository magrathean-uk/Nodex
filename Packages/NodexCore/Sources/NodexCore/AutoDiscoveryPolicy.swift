import Foundation

public enum DiscoveredWorkloadKind: String, Codable, Equatable, Sendable {
    case web
    case database
    case cache
    case container
    case service
    case queue
}

public struct DiscoveredWorkload: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(kind.rawValue)|\(name)" }
    public var kind: DiscoveredWorkloadKind
    public var name: String
    public var detail: String

    public init(kind: DiscoveredWorkloadKind, name: String, detail: String = "") {
        self.kind = kind
        self.name = name
        self.detail = detail
    }
}

public enum AutoDiscoveryPolicy {
    public static var command: String {
        """
        set +e
        printf '[SERVICES]\\n'; systemctl list-units --type=service --state=running --no-legend --no-pager 2>/dev/null || true
        printf '\\n[CONTAINERS]\\n'
        if command -v docker >/dev/null 2>&1; then docker ps --format '{{json .}}' 2>/dev/null
        elif command -v podman >/dev/null 2>&1; then podman ps --format '{{json .}}' 2>/dev/null
        fi
        printf '\\n[PORTS]\\n'; if command -v ss >/dev/null 2>&1; then ss -H -ltn 2>/dev/null | awk '{print $4}'; fi
        printf '\\n[PROCESSES]\\n'; ps -eo pid,comm,args --no-headers 2>/dev/null | head -n 300 || true
        """
    }

    public static func discover(from raw: String) -> [DiscoveredWorkload] {
        let sections = splitSections(raw)
        var result: [DiscoveredWorkload] = []
        func add(_ kind: DiscoveredWorkloadKind, _ name: String, _ detail: String = "") {
            let item = DiscoveredWorkload(kind: kind, name: name, detail: detail)
            if !result.contains(where: { $0.id == item.id }) { result.append(item) }
        }

        let joined = sections.values.joined(separator: "\n").lowercased()
        for (needle, kind, name) in [
            ("nginx", DiscoveredWorkloadKind.web, "nginx"),
            ("apache", .web, "apache"),
            ("postgres", .database, "postgresql"),
            ("mysql", .database, "mysql"),
            ("mariadb", .database, "mariadb"),
            ("redis", .cache, "redis"),
            ("rabbitmq", .queue, "rabbitmq")
        ] where joined.contains(needle) {
            add(kind, name)
        }

        for line in (sections["CONTAINERS"] ?? "").split(separator: "\n") {
            let text = String(line)
            if let project = label("com.docker.compose.project", in: text),
               let service = label("com.docker.compose.service", in: text) {
                add(.container, "\(project)/\(service)", "Compose")
            } else if let name = jsonString("Names", in: text) {
                add(.container, name.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            }
        }
        return result.sorted { $0.name < $1.name }
    }
}
