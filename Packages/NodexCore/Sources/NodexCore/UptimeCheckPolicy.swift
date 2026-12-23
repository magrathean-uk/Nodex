import Foundation

public enum UptimeCheck: Codable, Equatable, Identifiable, Sendable {
    case http(id: UUID, name: String, url: String, expectedStatus: Int, enabled: Bool)
    case tcp(id: UUID, name: String, host: String, port: Int, enabled: Bool)
    case dns(id: UUID, name: String, host: String, resolver: String?, enabled: Bool)
    case ping(id: UUID, name: String, host: String, enabled: Bool)

    public var id: UUID {
        switch self {
        case .http(let id, _, _, _, _),
             .tcp(let id, _, _, _, _),
             .dns(let id, _, _, _, _),
             .ping(let id, _, _, _):
            return id
        }
    }

    var enabled: Bool {
        switch self {
        case .http(_, _, _, _, let enabled),
             .tcp(_, _, _, _, let enabled),
             .dns(_, _, _, _, let enabled),
             .ping(_, _, _, let enabled):
            return enabled
        }
    }
}

public struct UptimeCheckResult: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(kind)|\(name)" }
    public var kind: String
    public var name: String
    public var isUp: Bool
    public var detail: String
}

public enum UptimeCheckPolicy {
    public static func command(for checks: [UptimeCheck]) -> String {
        var http = ""
        var tcp = ""
        var dns = ""
        var ping = ""

        for check in checks where check.enabled {
            switch check {
            case .http(_, let name, let url, let expected, _):
                http += """
                code=$(curl -k -L -s -o /dev/null -w '%{http_code}' --connect-timeout 3 --max-time 8 \(shellQuoteLossy(url)) 2>/dev/null || printf 000)
                [ "$code" = "\(max(100, min(expected, 599)))" ] && state=ok || state=fail
                printf '%s\\t%s\\t%s\\n' \(shellQuoteLossy(name)) "$code" "$state"

                """
            case .tcp(_, let name, let host, let port, _):
                let clamped = max(1, min(port, 65_535))
                tcp += """
                if command -v nc >/dev/null 2>&1; then
                  nc -z -w 3 \(shellQuoteLossy(host)) \(clamped) >/dev/null 2>&1 && state=ok || state=fail
                else
                  timeout 3 bash -c ': >/dev/tcp/$1/$2' -- \(shellQuoteLossy(host)) \(clamped) >/dev/null 2>&1 && state=ok || state=fail
                fi
                printf '%s\\t%s\\n' \(shellQuoteLossy(name)) "$state"

                """
            case .dns(_, let name, let host, let resolver, _):
                let resolverPart = resolver.map { $0.isEmpty ? "" : " \(shellQuoteLossy("@\($0)"))" } ?? ""
                // dig prints its failures (";; connection timed out") on standard output, so its exit status
                // decides, and only a line that is not a comment is an answer.
                dns += """
                if command -v dig >/dev/null 2>&1; then
                  answer=$(dig +short +time=3 +tries=1 \(shellQuoteLossy(host))\(resolverPart) 2>/dev/null) && printf '%s\\n' "$answer" | grep -q '^[^;]' && state=ok || state=fail
                else
                  timeout 5 getent hosts \(shellQuoteLossy(host)) >/dev/null 2>&1 && state=ok || state=fail
                fi
                printf '%s\\t%s\\n' \(shellQuoteLossy(name)) "$state"

                """
            case .ping(_, let name, let host, _):
                ping += """
                ping -c 1 -W 3 \(shellQuoteLossy(host)) >/dev/null 2>&1 && state=ok || state=fail
                printf '%s\\t%s\\n' \(shellQuoteLossy(name)) "$state"

                """
            }
        }

        return """
        set +e
        printf '[HTTP]\\n'
        \(http.isEmpty ? "true" : http)
        printf '[TCP]\\n'
        \(tcp.isEmpty ? "true" : tcp)
        printf '[DNS]\\n'
        \(dns.isEmpty ? "true" : dns)
        printf '[PING]\\n'
        \(ping.isEmpty ? "true" : ping)
        """
    }

    public static func parse(_ raw: String) -> [UptimeCheckResult] {
        let sections = splitSections(raw)
        var results: [UptimeCheckResult] = []
        for (section, kind) in [("HTTP", "http"), ("TCP", "tcp"), ("DNS", "dns"), ("PING", "ping")] {
            for line in (sections[section] ?? "").split(separator: "\n") {
                let parts = line.split(separator: "\t").map(String.init)
                guard parts.count >= 2 else { continue }
                if section == "HTTP", parts.count >= 3 {
                    results.append(.init(kind: kind, name: parts[0], isUp: parts[2] == "ok", detail: parts[1]))
                } else {
                    results.append(.init(kind: kind, name: parts[0], isUp: parts[1] == "ok", detail: parts[1]))
                }
            }
        }
        return results
    }
}
