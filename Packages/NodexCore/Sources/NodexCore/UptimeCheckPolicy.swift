import Foundation

public enum UptimeCheckKind: String, Codable, CaseIterable, Sendable {
    case http
    case tcp
    case dns
    case ping

    public var title: String {
        switch self {
        case .http: return "HTTP"
        case .tcp: return "TCP"
        case .dns: return "DNS"
        case .ping: return "Ping"
        }
    }
}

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

    public var kind: UptimeCheckKind {
        switch self {
        case .http: return .http
        case .tcp: return .tcp
        case .dns: return .dns
        case .ping: return .ping
        }
    }

    public var name: String {
        switch self {
        case .http(_, let name, _, _, _),
             .tcp(_, let name, _, _, _),
             .dns(_, let name, _, _, _),
             .ping(_, let name, _, _):
            return name
        }
    }

    /// What the server contacts for this check.
    public var target: String {
        switch self {
        case .http(_, _, let url, _, _):
            return url
        case .tcp(_, _, let host, let port, _):
            return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
        case .dns(_, _, let host, _, _),
             .ping(_, _, let host, _):
            return host
        }
    }

    /// The type of the check in a list, with the status that an HTTP check expects: two checks of one address can
    /// differ in nothing else.
    public var typeSummary: String {
        guard case .http(_, _, _, let expectedStatus, _) = self else { return kind.title }
        return "\(kind.title), expects \(expectedStatus)"
    }

    /// The name in a result: it always holds the target.
    var label: String {
        name == target ? name : "\(name) (\(target))"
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

public enum UptimeCheckState: String, Codable, Equatable, Sendable {
    case up
    case down
    /// The site answered with a certificate that a browser would refuse as well.
    case certificateRejected
    /// The server could not run the check, which says nothing about the target.
    case notChecked
}

public struct UptimeCheckResult: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(kind.rawValue)|\(name)" }
    public var kind: UptimeCheckKind
    public var name: String
    public var state: UptimeCheckState
    /// The HTTP status or a reason; empty when the state says it all.
    public var detail: String

    public var isUp: Bool { state == .up }

    public var line: String {
        let outcome: String
        switch state {
        case .up: outcome = "up"
        case .down: outcome = "down"
        case .certificateRejected: outcome = "certificate not accepted"
        case .notChecked: outcome = "not checked"
        }
        return "\(kind.title) \(name): \(outcome)" + (detail.isEmpty ? "" : " (\(detail))")
    }
}

public enum UptimeCheckInputError: Error, Equatable, LocalizedError, Sendable {
    case host
    case url
    case credentialsInURL
    case port
    case status

    public var errorDescription: String? {
        switch self {
        case .host: return "Enter a host name or an IP address."
        case .url: return "Enter a web address that starts with http:// or https://."
        case .credentialsInURL: return "Leave the user name and password out of the address."
        case .port: return "Enter a port from 1 to 65535."
        case .status: return "Enter a status from 100 to 599."
        }
    }
}

public enum UptimeCheckPolicy {
    /// The checks run one after the other in one command, so their number bounds how long that takes.
    public static let maxChecks = 8

    /// The checks of a server without saved ones: its own SSH port, and no host outside the server.
    public static func defaultChecks(sshPort: Int) -> [UptimeCheck] {
        [.tcp(id: UUID(), name: "SSH", host: "127.0.0.1", port: sshPort, enabled: true)]
    }

    public static func timeout(for checks: [UptimeCheck]) -> TimeInterval {
        TimeInterval(30 + 10 * checks.count)
    }

    /// A check from what the user typed. `number` is the port of a TCP check, or the status an HTTP check
    /// expects, 200 when it is empty.
    public static func makeCheck(kind: UptimeCheckKind, target: String, number: String) throws -> UptimeCheck {
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = number.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .http:
            let url = try normalizedURL(target)
            guard let status = number.isEmpty ? 200 : Int(number), (100...599).contains(status) else {
                throw UptimeCheckInputError.status
            }
            return .http(id: UUID(), name: url, url: url, expectedStatus: status, enabled: true)
        case .tcp:
            let host = try normalizedHost(target)
            guard let port = Int(number), (1...65_535).contains(port) else { throw UptimeCheckInputError.port }
            let name = host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
            return .tcp(id: UUID(), name: name, host: host, port: port, enabled: true)
        case .dns:
            let host = try normalizedHost(target)
            return .dns(id: UUID(), name: host, host: host, resolver: nil, enabled: true)
        case .ping:
            let host = try normalizedHost(target)
            return .ping(id: UUID(), name: host, host: host, enabled: true)
        }
    }

    private static func normalizedURL(_ raw: String) throws -> String {
        let text = raw.contains("://") ? raw : "https://" + raw
        guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
            scheme == "http" || scheme == "https", let host = parts.host, !host.isEmpty,
            let url = parts.url?.absoluteString, url.count <= 1_000,
            url.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) })
        else { throw UptimeCheckInputError.url }
        // The address is part of a command and of the saved checks, where a password has no place.
        guard parts.user == nil, parts.password == nil else { throw UptimeCheckInputError.credentialsInURL }
        return url
    }

    private static let hostCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.:%")

    private static func normalizedHost(_ raw: String) throws -> String {
        let host = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        // One colon is a host with a port; an IPv6 address has at least two.
        guard !host.isEmpty, host.count <= 253, !host.hasPrefix("-"),
            host.unicodeScalars.allSatisfy({ hostCharacters.contains($0) }),
            host.filter({ $0 == ":" }).count != 1
        else { throw UptimeCheckInputError.host }
        return host
    }

    public static func command(for checks: [UptimeCheck]) -> String {
        var http = ""
        var tcp = ""
        var dns = ""
        var ping = ""

        for check in checks where check.enabled {
            let label = shellQuoteLossy(check.label)
            switch check {
            case .http(_, _, let url, let expected, _):
                // 51 and 60: the certificate was refused. 77: the server has no certificates to check it with.
                // 126 and 127 come from the shell: curl is there, but it did not start.
                http += """
                if command -v curl >/dev/null 2>&1; then
                  code=$(curl -g -L -s -o /dev/null -w '%{http_code}' --connect-timeout 3 --max-time 8 \(shellQuoteLossy(url)) 2>/dev/null)
                  case $? in
                    51|60) state=certificate ;;
                    77) state=no-ca ;;
                    126|127) state=not-run ;;
                    *) [ "$code" = "\(max(100, min(expected, 599)))" ] && state=ok || state=fail ;;
                  esac
                else
                  code=-; state=no-tool
                fi
                printf '%s\\t%s\\t%s\\n' \(label) "$code" "$state"

                """
            case .tcp(_, _, let host, let port, _):
                let clamped = max(1, min(port, 65_535))
                tcp += """
                if command -v nc >/dev/null 2>&1; then
                  nc -z -w 3 \(shellQuoteLossy(host)) \(clamped) >/dev/null 2>&1 && state=ok || state=fail
                elif command -v bash >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1; then
                  timeout 3 bash -c ': >/dev/tcp/$1/$2' -- \(shellQuoteLossy(host)) \(clamped) >/dev/null 2>&1 && state=ok || state=fail
                else
                  state=no-tool
                fi
                printf '%s\\t%s\\n' \(label) "$state"

                """
            case .dns(_, _, let host, let resolver, _):
                let resolverPart = resolver.map { $0.isEmpty ? "" : " \(shellQuoteLossy("@\($0)"))" } ?? ""
                // dig prints its failures (";; connection timed out") on standard output, so its exit status
                // decides, and only a line that is not a comment is an answer.
                dns += """
                if command -v dig >/dev/null 2>&1; then
                  answer=$(dig +short +time=3 +tries=1 \(shellQuoteLossy(host))\(resolverPart) 2>/dev/null) && printf '%s\\n' "$answer" | grep -q '^[^;]' && state=ok || state=fail
                elif command -v getent >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1; then
                  timeout 5 getent hosts \(shellQuoteLossy(host)) >/dev/null 2>&1 && state=ok || state=fail
                else
                  state=no-tool
                fi
                printf '%s\\t%s\\n' \(label) "$state"

                """
            case .ping(_, _, let host, _):
                // An account or container without the right to ping gets "Operation not permitted".
                ping += """
                if command -v ping >/dev/null 2>&1; then
                  answer=$(LC_ALL=C ping -c 1 -W 3 \(shellQuoteLossy(host)) 2>&1) && state=ok || state=fail
                  case "$state $answer" in
                    fail*'not permitted'*|fail*'ermission denied'*) state=denied ;;
                  esac
                else
                  state=no-tool
                fi
                printf '%s\\t%s\\n' \(label) "$state"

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
        for kind in UptimeCheckKind.allCases {
            for line in (sections[kind.rawValue.uppercased()] ?? "").split(separator: "\n") {
                let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 2 else { continue }
                let code = kind == .http && parts.count >= 3 ? parts[1] : nil
                results.append(result(kind: kind, name: parts[0], token: parts[parts.count - 1], code: code))
            }
        }
        return results
    }

    private static func result(kind: UptimeCheckKind, name: String, token: String, code: String?) -> UptimeCheckResult {
        let outcome: (state: UptimeCheckState, detail: String)
        switch token {
        case "ok":
            outcome = (.up, code ?? "")
        case "fail":
            // curl prints 000 when no server answered; that is not a status.
            let noAnswer = kind == .http && [nil, "", "000"].contains(code)
            outcome = (.down, noAnswer ? "no response" : code ?? "")
        case "certificate":
            outcome = (.certificateRejected, "")
        case "no-ca":
            outcome = (.notChecked, "curl has no list of trusted certificates on the server")
        case "not-run":
            outcome = (.notChecked, "curl did not start on the server")
        case "no-tool":
            outcome = (.notChecked, missingTool(kind))
        case "denied":
            outcome = (.notChecked, "this account may not send a ping")
        default:
            outcome = (.notChecked, "the server gave no result")
        }
        return UptimeCheckResult(kind: kind, name: name, state: outcome.state, detail: outcome.detail)
    }

    private static func missingTool(_ kind: UptimeCheckKind) -> String {
        switch kind {
        case .http: return "curl is not installed on the server"
        case .tcp: return "neither nc nor bash is installed on the server"
        case .dns: return "neither dig nor getent is installed on the server"
        case .ping: return "ping is not installed on the server"
        }
    }

    /// One line for every check, in the order of the results. A check the server said nothing about is listed too.
    /// Checks of one kind and target can share a label. Each answer counts for one of them, and no line says which.
    public static func report(_ results: [UptimeCheckResult], for checks: [UptimeCheck]) -> String {
        var unclaimed = results.reduce(into: [:]) { $0[$1.id, default: 0] += 1 }
        let missing = checks
            .filter { $0.enabled }
            .map { result(kind: $0.kind, name: $0.label, token: "", code: nil) }
            .filter { check in
                guard let count = unclaimed[check.id], count > 0 else { return true }
                unclaimed[check.id] = count - 1
                return false
            }
        return (results + missing).map(\.line).joined(separator: "\n")
    }

    /// Demo mode contacts nothing: every check of the list reads as up.
    public static func demoResults(for checks: [UptimeCheck]) -> [UptimeCheckResult] {
        checks.map { check in
            var code: String?
            if case .http(_, _, _, let expected, _) = check { code = String(expected) }
            return result(kind: check.kind, name: check.label, token: "ok", code: code)
        }
    }
}

/// The uptime checks on screen and the server they were read for. An edit keeps that server, so one that arrives
/// after a switch still names the list it was made in.
public struct UptimeCheckList: Equatable, Sendable {
    public let serverID: UUID
    public let checks: [UptimeCheck]

    public func adding(_ check: UptimeCheck) -> UptimeCheckList {
        UptimeCheckList(serverID: serverID, checks: checks + [check])
    }

    public func removing(_ check: UptimeCheck) -> UptimeCheckList {
        UptimeCheckList(serverID: serverID, checks: checks.filter { $0.id != check.id })
    }
}

/// The uptime checks saved per server. A server without saved checks gets the default ones, which follow its SSH
/// port until the user changes the list.
public enum UptimeCheckStore {
    public static let key = "com.nodex.uptimeChecksByServer"

    public static func load(
        for serverID: UUID, sshPort: Int, defaults: UserDefaults = .standard
    ) -> [UptimeCheck] {
        loadAll(defaults)[serverID] ?? UptimeCheckPolicy.defaultChecks(sshPort: sshPort)
    }

    public static func list(
        for serverID: UUID, sshPort: Int, defaults: UserDefaults = .standard
    ) -> UptimeCheckList {
        UptimeCheckList(serverID: serverID, checks: load(for: serverID, sshPort: sshPort, defaults: defaults))
    }

    /// Saves an edited list for its own server. False, with nothing written, once another server or none is selected.
    public static func save(
        _ list: UptimeCheckList, selectedServerID: UUID?, defaults: UserDefaults = .standard
    ) -> Bool {
        guard list.serverID == selectedServerID else { return false }
        save(list.checks, for: list.serverID, defaults: defaults)
        return true
    }

    public static func save(_ checks: [UptimeCheck], for serverID: UUID, defaults: UserDefaults = .standard) {
        var all = loadAll(defaults)
        all[serverID] = checks
        write(all, to: defaults)
    }

    /// A deleted server's checks go with it.
    public static func remove(_ serverID: UUID, defaults: UserDefaults = .standard) {
        var all = loadAll(defaults)
        guard all.removeValue(forKey: serverID) != nil else { return }
        write(all, to: defaults)
    }

    private static func loadAll(_ defaults: UserDefaults) -> [UUID: [UptimeCheck]] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([UUID: [UptimeCheck]].self, from: data)) ?? [:]
    }

    private static func write(_ all: [UUID: [UptimeCheck]], to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(all) else { return }
        defaults.set(data, forKey: key)
    }
}
