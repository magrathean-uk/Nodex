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

public struct AutoDiscoveryReport: Equatable, Sendable {
    public var workloads: [DiscoveredWorkload]
    /// The sources that could not be read, so an empty list is not taken for an idle server.
    public var notChecked: [LinuxMonitorFinding]
}

public enum AutoDiscoveryPolicy {
    /// The running units and the names of the running programs. Each section ends in its ProbeState.
    public static var hostCommand: String {
        """
        set +e
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin
        printf '[SERVICES]\\n'; _nx_st=no-tool; _nx_out=
        if command -v systemctl >/dev/null 2>&1; then
          _nx_out=$(systemctl list-units --type=service --state=running --plain --full --no-legend --no-pager 2>/dev/null </dev/null) && _nx_st=ok || _nx_st=failed
        fi
        [ -n "$_nx_out" ] && printf '%s\\n' "$_nx_out"
        printf 'NODEX:%s\\n' "$_nx_st"
        printf '\\n[PROCESSES]\\n'; _nx_st=failed
        _nx_out=$(ps -eo comm= 2>/dev/null </dev/null | sort -u)
        [ -n "$_nx_out" ] && printf '%s\\n' "$_nx_out" && _nx_st=ok
        printf 'NODEX:%s\\n' "$_nx_st"
        """
    }

    /// The running containers. It stands alone, because on some servers only this part needs more rights.
    public static var containersCommand: String {
        """
        set +e
        export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin:/snap/bin
        printf '\\n[CONTAINERS]\\n'; _nx_st=absent; _nx_rt=
        if command -v docker >/dev/null 2>&1; then _nx_rt=docker
        elif command -v podman >/dev/null 2>&1; then _nx_rt=podman
        elif [ -x /usr/local/bin/docker ]; then _nx_rt=/usr/local/bin/docker; fi
        if [ -n "$_nx_rt" ]; then
          _nx_out=$(timeout 10 "$_nx_rt" ps --format '{{json .}}' 2>/dev/null </dev/null) && _nx_st=ok || _nx_st=failed
          if [ "$_nx_st" = ok ]; then [ -n "$_nx_out" ] && printf '%s\\n' "$_nx_out"
          elif timeout 10 "$_nx_rt" ps 2>&1 </dev/null | grep -qi 'permission denied'; then _nx_st=denied; fi
        fi
        printf 'NODEX:%s\\n' "$_nx_st"
        """
    }

    /// Stands in for the output of `containersCommand` when the server refused to run it with more rights.
    public static let containersRefused = "\n[CONTAINERS]\n\(ProbeState.prefix)\(ProbeState.denied.rawValue)\n"

    /// The exact names under which a workload runs: its unit, its program or its image. A part of a name is not
    /// enough: "org.apache.catalina" is no web server and "postgres_exporter" no database.
    private static let known: [(kind: DiscoveredWorkloadKind, name: String, aliases: Set<String>)] = [
        (.web, "nginx", ["nginx"]),
        (.web, "apache", ["apache", "apache2", "httpd"]),
        (.database, "postgresql", ["postgres", "postgresql", "postmaster"]),
        (.database, "mysql", ["mysql", "mysqld", "mysql-server"]),
        (.database, "mariadb", ["mariadb", "mariadbd", "mariadb-server"]),
        (.cache, "redis", ["redis", "redis-server"]),
        (.queue, "rabbitmq", ["rabbitmq", "rabbitmq-server"])
    ]

    public static func discover(from raw: String) -> AutoDiscoveryReport {
        let sections = splitSections(raw)
        var workloads: [DiscoveredWorkload] = []
        func add(_ kind: DiscoveredWorkloadKind, _ name: String, _ detail: String = "") {
            let item = DiscoveredWorkload(kind: kind, name: name, detail: detail)
            if !workloads.contains(where: { $0.id == item.id }) { workloads.append(item) }
        }

        let containers = DockerOutputParser.containers(raw: sections["CONTAINERS"] ?? "")
        var running = Set(lines(sections["SERVICES"]).map(unitName))
        running.formUnion(lines(sections["PROCESSES"]).map { $0.lowercased() })
        running.formUnion(containers.map { repositoryName($0.image) })
        for workload in known where !workload.aliases.isDisjoint(with: running) {
            add(workload.kind, workload.name)
        }

        for container in containers {
            if let project = container.composeProject, let service = container.composeService {
                add(.container, "\(project)/\(service)", "Compose")
            } else {
                add(.container, container.name.isEmpty ? String(container.id.prefix(12)) : container.name)
            }
        }
        return AutoDiscoveryReport(workloads: workloads.sorted { $0.name < $1.name }, notChecked: unread(sections))
    }

    private static func lines(_ section: String?) -> [String] {
        (section ?? "").split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix(ProbeState.prefix) }
    }

    /// "postgresql@16-main.service loaded active running ..." and "postgresql-16.service ..." are "postgresql".
    private static func unitName(_ line: String) -> String {
        var name = String(line.prefix { !$0.isWhitespace }).lowercased()
        if name.hasSuffix(".service") { name.removeLast(".service".count) }
        name = String(name.prefix { $0 != "@" })
        return name.replacingOccurrences(of: #"-[0-9.]+$"#, with: "", options: .regularExpression)
    }

    /// "registry.example.com:5000/library/nginx:1.27@sha256:..." is "nginx".
    private static func repositoryName(_ image: String) -> String {
        let path = image.prefix { $0 != "@" }
        let last = path.split(separator: "/").last ?? path
        return last.prefix { $0 != ":" }.lowercased()
    }

    private static func unread(_ sections: [String: String]) -> [LinuxMonitorFinding] {
        var findings: [LinuxMonitorFinding] = []
        switch probeState(sections["SERVICES"] ?? "") {
        case .ok: break
        case .noTool: findings.append(notChecked("Services", "the server has no systemd."))
        default: findings.append(notChecked("Services", "systemd gave no list."))
        }
        if probeState(sections["PROCESSES"] ?? "") != .ok {
            findings.append(notChecked("Processes", "ps gave no list."))
        }
        switch probeState(sections["CONTAINERS"] ?? "") {
        case .ok, .absent: break
        case .denied: findings.append(notChecked("Containers", "this login may not use the container runtime, and Nodex has no sudo access for it."))
        default: findings.append(notChecked("Containers", "the container runtime gave no list."))
        }
        return findings
    }
}
