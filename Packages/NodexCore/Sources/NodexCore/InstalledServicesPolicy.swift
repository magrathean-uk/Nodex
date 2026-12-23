import Foundation

/// A service that is installed on the server but that systemd does not hold in memory.
public struct InstalledServiceUnit: Equatable, Sendable {
    /// The load state shown for such a unit; `list-units` never prints it.
    public static let loadState = "not loaded"

    public let name: String
    public let isMasked: Bool

    public init(name: String, isMasked: Bool) {
        self.name = name
        self.isMasked = isMasked
    }
}

/// `systemctl list-units` prints only the units in memory. systemd drops a stopped unit that nothing refers to,
/// so without the installed unit files a service would leave the list as soon as it is stopped.
public enum InstalledServicesPolicy {
    /// The services of `systemctl list-unit-files` that `listed` does not hold.
    /// - Parameters:
    ///   - unitFiles: one line per unit file: name, state and, on newer versions, the preset.
    ///   - links: one line per symbolic link in the unit folders: name and target. Versions of systemd without the
    ///     state `alias` print a second name of a running service as if it were a unit of its own.
    public static func unlisted(unitFiles: String, links: String, listed: Set<String>) -> [InstalledServiceUnit] {
        let aliases = aliasNames(in: links)
        var seen = listed
        return unitFiles.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2 else { return nil }
            let name = String(parts[0])
            let state = parts[1].lowercased()
            // A template (`getty@.service`) needs an instance name before it can run.
            guard (try? SystemdUnitName(name, requireService: true)) != nil,
                !name.hasSuffix("@.service"), state != "alias", !aliases.contains(name),
                seen.insert(name).inserted
            else { return nil }
            return InstalledServiceUnit(name: name, isMasked: state.hasPrefix("masked"))
        }
    }

    /// Names that link to another unit. A link to `/dev/null` is a mask, one to a file of the same name a linked
    /// unit, and one to a template an instance of it.
    private static func aliasNames(in links: String) -> Set<String> {
        var names: Set<String> = []
        for line in links.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2, let target = parts[1].split(separator: "/").last else { continue }
            guard target.hasSuffix(".service"), !target.hasSuffix("@.service"), target != parts[0] else { continue }
            names.insert(String(parts[0]))
        }
        return names
    }
}
