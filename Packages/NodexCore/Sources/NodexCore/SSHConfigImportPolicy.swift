import Foundation

public struct SSHConfigForwardRule: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(bindHost ?? ""):\(bindPort)->\(targetHost):\(targetPort)" }
    public var bindHost: String?
    public var bindPort: Int
    public var targetHost: String
    public var targetPort: Int

    public init(bindHost: String? = nil, bindPort: Int, targetHost: String, targetPort: Int) {
        self.bindHost = bindHost
        self.bindPort = bindPort
        self.targetHost = targetHost
        self.targetPort = targetPort
    }
}

/// Why a host from the text cannot be added as it stands.
public enum SSHConfigHostIssue: String, CaseIterable, Sendable {
    case unreadableSetting
    case needsProxy
    case missingUser
}

public struct SSHConfigHostCandidate: Codable, Equatable, Identifiable, Sendable {
    public var id: String { alias }
    public var alias: String
    public var hostname: String
    public var username: String?
    public var port: Int
    /// A path on the computer the text came from. Nothing is at that path on this device.
    public var identityFile: String?
    public var proxyJump: String?
    public var usesProxyCommand: Bool
    public var localForwards: [SSHConfigForwardRule]
    /// The HostName, User or Port line whose value could not be read. The matching field then holds a
    /// stand-in, not what the text says.
    public var unreadableSetting: String?

    public init(
        alias: String,
        hostname: String,
        username: String? = nil,
        port: Int = 22,
        identityFile: String? = nil,
        proxyJump: String? = nil,
        usesProxyCommand: Bool = false,
        localForwards: [SSHConfigForwardRule] = [],
        unreadableSetting: String? = nil
    ) {
        self.alias = alias
        self.hostname = hostname
        self.username = username
        self.port = port
        self.identityFile = identityFile
        self.proxyJump = proxyJump
        self.usesProxyCommand = usesProxyCommand
        self.localForwards = localForwards
        self.unreadableSetting = unreadableSetting
    }

    /// What keeps this host from being added; nil when it can be.
    public var issue: SSHConfigHostIssue? {
        func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if unreadableSetting != nil || isBlank(hostname) { return .unreadableSetting }
        if proxyJump != nil || usesProxyCommand { return .needsProxy }
        if isBlank(username ?? "") { return .missingUser }
        return nil
    }

    /// The preview's line for this host: what will be saved and what is left out, or why it is not added.
    public var previewText: String {
        switch issue {
        case .unreadableSetting:
            return "Cannot be added: its \(unreadableSetting ?? "HostName") could not be read."
        case .needsProxy:
            let proxy = proxyJump.map { "ProxyJump \($0)" } ?? "ProxyCommand"
            return "Cannot be added: it needs \(proxy), which Nodex does not support."
        case .missingUser:
            return "Cannot be added: it has no user name. Add a User line and parse again."
        case nil:
            var parts = ["\(username ?? "")@\(hostname):\(port)"]
            if let identityFile { parts.append("key file \(identityFile) not imported") }
            if !localForwards.isEmpty {
                parts.append("\(localForwards.count) local forward\(localForwards.count == 1 ? "" : "s") not imported")
            }
            return parts.joined(separator: " · ")
        }
    }
}

/// What a text holds: its named hosts, and the parts that were not applied to them.
public struct SSHConfigContents: Equatable, Sendable {
    public var hosts: [SSHConfigHostCandidate] = []
    public var ignoredMatchBlocks = 0
    public var unreadableHostLines = 0
    public var hasIncludes = false

    public init() {}

    /// Says which parts were left out, because they can change a host's settings; nil when none was.
    public var notice: String? {
        var parts: [String] = []
        if ignoredMatchBlocks > 0 {
            parts.append("\(ignoredMatchBlocks) Match block\(ignoredMatchBlocks == 1 ? " was" : "s were") not applied.")
        }
        if hasIncludes {
            parts.append("Include files were not read.")
        }
        if unreadableHostLines > 0 {
            parts.append("\(unreadableHostLines) Host line\(unreadableHostLines == 1 ? "" : "s") could not be read.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// Reads ssh_config text the way OpenSSH does: every block that matches a host applies to it, in the order
/// of the text, and the first value found for a setting wins.
public enum SSHConfigImportPolicy {
    public static func parse(_ raw: String) -> [SSHConfigHostCandidate] {
        read(raw).hosts
    }

    public static func read(_ raw: String) -> SSHConfigContents {
        var contents = SSHConfigContents()
        // Settings above the first Host line apply to every host.
        var blocks = [Block(scope: .everyHost)]
        var aliases: [String] = []

        for line in raw.split(whereSeparator: \.isNewline) {
            guard let setting = parsedSetting(line) else { continue }
            switch setting.keyword {
            case "host":
                guard !setting.words.isEmpty else {
                    contents.unreadableHostLines += 1
                    blocks.append(Block(scope: .noHost))
                    continue
                }
                blocks.append(Block(scope: .hosts(setting.words.map(HostPattern.init))))
                aliases.append(contentsOf: setting.words.filter(isImportableAlias))
            case "match":
                if setting.words.map({ $0.lowercased() }) == ["all"] {
                    blocks.append(Block(scope: .everyHost))
                } else {
                    contents.ignoredMatchBlocks += 1
                    blocks.append(Block(scope: .noHost))
                }
            case "include":
                contents.hasIncludes = true
            case "hostname", "user", "port", "identityfile", "proxyjump", "proxycommand", "localforward":
                blocks[blocks.count - 1].settings.append(setting)
            default:
                continue
            }
        }

        var seen: Set<String> = []
        contents.hosts = aliases.filter { seen.insert($0).inserted }.map { candidate(for: $0, in: blocks) }
        return contents
    }

    private struct Setting {
        /// In lower case.
        let keyword: String
        /// Empty when the line has no value or a quote is not closed.
        let words: [String]

        var text: String? { words.first.flatMap { $0.isEmpty ? nil : $0 } }
    }

    private struct Block {
        enum Scope {
            case everyHost
            case noHost
            case hosts([HostPattern])
        }

        let scope: Scope
        var settings: [Setting] = []

        func applies(to host: [UInt8]) -> Bool {
            switch scope {
            case .everyHost: return true
            case .noHost: return false
            case .hosts(let patterns):
                let matching = patterns.filter { $0.matches(host) }
                return !matching.isEmpty && !matching.contains { $0.isNegated }
            }
        }
    }

    private struct HostPattern {
        let isNegated: Bool
        private let text: [UInt8]

        init(_ word: String) {
            let negated = word.hasPrefix("!")
            isNegated = negated
            text = Array(negated ? word.utf8.dropFirst() : word.utf8[...])
        }

        /// `*` stands for any text and `?` for one character. Goes back only to the last `*`, so a pattern
        /// with many of them stays cheap.
        func matches(_ host: [UInt8]) -> Bool {
            let star = UInt8(ascii: "*")
            let anyOne = UInt8(ascii: "?")
            var position = 0
            var hostPosition = 0
            var lastStar: Int?
            var retry = 0
            while hostPosition < host.count {
                if position < text.count, text[position] == star {
                    lastStar = position
                    retry = hostPosition
                    position += 1
                } else if position < text.count, text[position] == anyOne || text[position] == host[hostPosition] {
                    position += 1
                    hostPosition += 1
                } else if let lastStar {
                    retry += 1
                    hostPosition = retry
                    position = lastStar + 1
                } else {
                    return false
                }
            }
            return text[position...].allSatisfy { $0 == star }
        }
    }

    private static func candidate(for alias: String, in blocks: [Block]) -> SSHConfigHostCandidate {
        let name = Array(alias.utf8)
        var first: [String: Setting] = [:]
        var forwards: [SSHConfigForwardRule] = []
        for block in blocks where block.applies(to: name) {
            for setting in block.settings {
                if setting.keyword == "localforward" {
                    if let forward = parseLocalForward(setting.words) { forwards.append(forward) }
                    continue
                }
                // ProxyJump and ProxyCommand exclude each other: whichever comes first counts.
                let slot = setting.keyword == "proxycommand" ? "proxyjump" : setting.keyword
                if first[slot] == nil { first[slot] = setting }
            }
        }

        var host = SSHConfigHostCandidate(alias: alias, hostname: alias, localForwards: forwards)
        // A default in place of a value that cannot be read would name another endpoint or account.
        var unreadable: [String] = []
        if let setting = first["hostname"] {
            if let expanded = setting.text.flatMap({ expandHostName($0, alias: alias) }) {
                host.hostname = expanded
            } else {
                unreadable.append("HostName")
            }
        }
        if host.hostname.contains(where: \.isWhitespace) { unreadable.append("HostName") }
        if let setting = first["port"] {
            if let port = setting.text.flatMap({ Int($0) }), (1...65_535).contains(port) {
                host.port = port
            } else {
                unreadable.append("Port")
            }
        }
        if let setting = first["user"] {
            host.username = setting.text
            if setting.text == nil { unreadable.append("User") }
        }
        host.unreadableSetting = unreadable.first

        if let key = first["identityfile"]?.text, key.lowercased() != "none" { host.identityFile = key }
        if let proxy = first["proxyjump"], proxy.text?.lowercased() != "none" {
            if proxy.keyword == "proxyjump" {
                host.proxyJump = proxy.text ?? "unknown"
            } else {
                host.usesProxyCommand = true
            }
        }
        return host
    }

    private static func isImportableAlias(_ alias: String) -> Bool {
        !alias.isEmpty && !alias.contains("*") && !alias.contains("?") && !alias.hasPrefix("!")
    }

    /// `%h` stands for the alias and `%%` for a percent sign. OpenSSH accepts no other token here.
    private static func expandHostName(_ value: String, alias: String) -> String? {
        var result = ""
        var characters = value.makeIterator()
        while let character = characters.next() {
            guard character == "%" else {
                result.append(character)
                continue
            }
            switch characters.next() {
            case "h": result.append(alias)
            case "%": result.append("%")
            default: return nil
            }
        }
        return result
    }

    /// The keyword ends at white space or at one `=`; the rest of the line is its value.
    private static func parsedSetting(_ line: Substring) -> Setting? {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
        let keywordEnd = line.firstIndex { $0.isWhitespace || $0 == "=" } ?? line.endIndex
        var value = line[keywordEnd...].drop(while: \.isWhitespace)
        if value.first == "=" { value = value.dropFirst() }
        return Setting(keyword: line[..<keywordEnd].lowercased(), words: words(in: value) ?? [])
    }

    /// Splits a value into words as OpenSSH does: single or double quotes, `\` before a quote, a backslash
    /// or a space, and a comment only where a word would start. Nil when a quote is not closed.
    private static func words(in value: Substring) -> [String]? {
        let characters = Array(value)
        var words: [String] = []
        var index = 0
        while index < characters.count {
            if characters[index].isWhitespace {
                index += 1
                continue
            }
            if characters[index] == "#" { break }
            var word = ""
            var quote: Character?
            while index < characters.count {
                let character = characters[index]
                let next: Character? = index + 1 < characters.count ? characters[index + 1] : nil
                if character == "\\", let next,
                    next == "\"" || next == "'" || next == "\\" || (quote == nil && next == " ")
                {
                    word.append(next)
                    index += 1
                } else if quote == nil, character.isWhitespace {
                    break
                } else if quote == nil, character == "\"" || character == "'" {
                    quote = character
                } else if character == quote {
                    quote = nil
                } else {
                    word.append(character)
                }
                index += 1
            }
            if quote != nil { return nil }
            words.append(word)
        }
        return words
    }

    private static func parseLocalForward(_ parts: [String]) -> SSHConfigForwardRule? {
        guard parts.count >= 2 else { return nil }
        guard let bind = parseEndpoint(parts[0], defaultHost: nil),
              let target = parseEndpoint(parts[1], defaultHost: "127.0.0.1")
        else { return nil }
        return SSHConfigForwardRule(
            bindHost: bind.host,
            bindPort: bind.port,
            targetHost: target.host ?? "127.0.0.1",
            targetPort: target.port
        )
    }

    private static func parseEndpoint(_ value: String, defaultHost: String?) -> (host: String?, port: Int)? {
        let components = value.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if components.count == 1 {
            guard let port = Int(components[0]), (1...65_535).contains(port) else { return nil }
            return (defaultHost, port)
        }
        guard let portPart = components.last,
              let port = Int(portPart),
              (1...65_535).contains(port)
        else { return nil }
        let host = components.dropLast().joined(separator: ":")
        return (host.isEmpty ? defaultHost : host, port)
    }
}
