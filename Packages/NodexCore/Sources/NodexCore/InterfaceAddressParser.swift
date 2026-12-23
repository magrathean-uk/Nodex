import Foundation

/// Reads `ip -o addr show`, which prints one line per address, and picks the address a person would use for
/// each interface: the first global one. Link-local, temporary and secondary addresses stand in only when the
/// interface has nothing better.
public enum InterfaceAddressParser {
    public struct Addresses: Equatable, Sendable {
        public var ipv4: String?
        public var ipv6: String?

        public init(ipv4: String? = nil, ipv6: String? = nil) {
            self.ipv4 = ipv4
            self.ipv6 = ipv6
        }
    }

    public static func primaryAddresses(_ raw: String) -> [String: Addresses] {
        var result: [String: Addresses] = [:]
        var bestRanks: [String: Int] = [:]
        for line in raw.split(whereSeparator: \.isNewline) {
            // 2: eth0    inet6 2001:db8::5/64 scope global dynamic mngtmpaddr \       valid_lft ...
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 4, parts[0].hasSuffix(":"), parts[0].dropLast().allSatisfy(\.isNumber),
                parts[2] == "inet" || parts[2] == "inet6",
                let address = parts[3].split(separator: "/").first
            else { continue }
            let name = String(parts[1])
            let isIPv4 = parts[2] == "inet"
            let rank = Self.rank(of: parts.dropFirst(4))
            let key = "\(parts[2]) \(name)"
            if let best = bestRanks[key], best <= rank { continue }
            bestRanks[key] = rank
            if isIPv4 {
                result[name, default: Addresses()].ipv4 = String(address)
            } else {
                result[name, default: Addresses()].ipv6 = String(address)
            }
        }
        return result
    }

    /// Lower is better; the first address of the lowest rank wins.
    private static func rank(of attributes: ArraySlice<Substring>) -> Int {
        if let scope = attributes.firstIndex(of: "scope"), attributes.index(after: scope) < attributes.endIndex,
            attributes[attributes.index(after: scope)] == "link"
        {
            return 3
        }
        if attributes.contains(where: { $0 == "deprecated" || $0 == "tentative" || $0 == "dadfailed" }) { return 2 }
        return attributes.contains(where: { $0 == "secondary" || $0 == "temporary" }) ? 1 : 0
    }
}
