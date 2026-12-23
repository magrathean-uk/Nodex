import Foundation

public struct ServerInputConnectionComponentsLogic: Equatable, Sendable {
    public let host: String
    public let username: String?
    public let port: Int?

    public init(host: String, username: String?, port: Int?) {
        self.host = host
        self.username = username
        self.port = port
    }

    public static let empty = ServerInputConnectionComponentsLogic(host: "", username: nil, port: nil)
}

public enum ServerInputNormalizerLogic {
    private static let whitespace = CharacterSet.whitespacesAndNewlines
    private static let urlTerminators = CharacterSet(charactersIn: "/?#")

    public static func host(_ raw: String) -> String {
        connectionComponents(from: raw).host
    }

    public static func username(_ raw: String) -> String {
        raw.trimmingCharacters(in: whitespace)
    }

    public static func displayName(_ raw: String, fallbackHost: String) -> String {
        let trimmed = raw.trimmingCharacters(in: whitespace)
        return trimmed.isEmpty ? fallbackHost : trimmed
    }

    public static func clampedPort(_ value: Int) -> Int {
        min(max(value, 1), 65_535)
    }

    public static func sanitizedPort(from raw: String, fallback: Int = 22) -> (port: Int, text: String) {
        let digits = raw.filter(\.isNumber)
        guard !digits.isEmpty else {
            return (clampedPort(fallback), "")
        }
        let port = clampedPort(Int(digits) ?? fallback)
        return (port, "\(port)")
    }

    public static func connectionComponents(from raw: String) -> ServerInputConnectionComponentsLogic {
        var value = raw.trimmingCharacters(in: whitespace)
        guard !value.isEmpty else { return .empty }

        if value.lowercased().hasPrefix("ssh://") {
            value = String(value.dropFirst("ssh://".count))
        }

        if let terminatorIndex = value.unicodeScalars.firstIndex(where: { urlTerminators.contains($0) }) {
            value = String(value[..<terminatorIndex])
        }

        var extractedUsername: String?
        if let atIndex = value.lastIndex(of: "@") {
            // "user:password@host" in a link: the password is not part of the name, and no Linux name has a colon.
            let candidate = value[..<atIndex].prefix(while: { $0 != ":" }).trimmingCharacters(in: whitespace)
            if !candidate.isEmpty {
                extractedUsername = candidate
            }
            value = String(value[value.index(after: atIndex)...])
        }

        let parsedEndpoint = parseHostAndPort(value)
        return ServerInputConnectionComponentsLogic(
            host: parsedEndpoint.host,
            username: extractedUsername,
            port: parsedEndpoint.port
        )
    }

    private static func parseHostAndPort(_ raw: String) -> (host: String, port: Int?) {
        var value = raw.trimmingCharacters(in: whitespace)
        guard !value.isEmpty else { return ("", nil) }

        var parsedPort: Int?

        if value.hasPrefix("[") {
            if let closeBracket = value.firstIndex(of: "]") {
                let hostStart = value.index(after: value.startIndex)
                let hostSlice = value[hostStart..<closeBracket]
                let remainder = value[value.index(after: closeBracket)...]
                value = String(hostSlice)
                if remainder.first == ":" {
                    parsedPort = parsePort(String(remainder.dropFirst()))
                }
            } else {
                value = String(value.dropFirst())
            }
        } else {
            let colonCount = value.reduce(into: 0) { partialResult, character in
                if character == ":" {
                    partialResult += 1
                }
            }

            if colonCount == 1,
               let separator = value.lastIndex(of: ":"),
               let candidatePort = parsePort(String(value[value.index(after: separator)...])) {
                parsedPort = candidatePort
                value = String(value[..<separator])
            }
        }

        value = value
            .trimmingCharacters(in: whitespace)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        // "example.com:" with no port yet. An IPv6 address may end in "::".
        if value.hasSuffix(":"), value.firstIndex(of: ":") == value.lastIndex(of: ":") {
            value.removeLast()
        }

        return (value, parsedPort)
    }

    private static func parsePort(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: whitespace)
        guard !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber) else { return nil }
        return clampedPort(Int(trimmed) ?? 22)
    }
}
