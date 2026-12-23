import Foundation

/// The distribution families Nodex knows. The raw values are those of the app's stored `DistroFamily`.
public enum LinuxDistroFamily: String, CaseIterable, Sendable {
    case debian, fedora, rhel, suse, opensuse, arch
}

/// What a server's /etc/os-release says about its distribution. An unlisted one is not an error: monitoring
/// reads /proc and probes each tool by itself.
public struct LinuxDistroDetection: Equatable, Sendable {
    /// Nil when the distribution is not one of the known families, or the file says nothing usable.
    public let family: LinuxDistroFamily?
    /// The name the server gives, short enough to show; nil when it gives none.
    public let name: String?

    /// Compares whole identifiers (ID, then the ID_LIKE list from the closest relative on). A search of the
    /// whole text would find "arch" in a "search" link.
    public static func detect(osRelease: String) -> LinuxDistroDetection {
        var values: [String: String] = [:]
        for line in osRelease.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            values[key] = parts[1].trimmingCharacters(in: valueDelimiters)
        }
        let identifiers = [values["ID"] ?? ""]
            + (values["ID_LIKE"] ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        return LinuxDistroDetection(
            family: identifiers.lazy.compactMap { family(of: $0.lowercased()) }.first,
            name: displayName(values["NAME"]) ?? displayName(values["ID"])
        )
    }

    private static let valueDelimiters = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'"))
    private static let maxNameLength = 40

    private static func family(of identifier: String) -> LinuxDistroFamily? {
        switch identifier {
        case "debian", "ubuntu", "linuxmint", "mint", "pop", "elementary": return .debian
        case "fedora": return .fedora
        case "rhel", "centos", "almalinux", "rocky": return .rhel
        case "suse", "sles", "sled": return .suse
        case "arch", "manjaro": return .arch
        // openSUSE names each edition: opensuse-leap, opensuse-tumbleweed.
        case _ where identifier.hasPrefix("opensuse"): return .opensuse
        default: return nil
        }
    }

    private static func displayName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var printable = ""
        for scalar in raw.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: continue
            default: printable.unicodeScalars.append(scalar)
            }
        }
        let name = String(printable.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}
