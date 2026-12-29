import Foundation

/// Files written to be shared (reports, support bundles, history exports), one folder per server. They hold host
/// names and server data, so they go with the server, with Reset App and at the next launch.
public struct ExportFolder: Sendable {
    public static let temporary = ExportFolder(
        root: FileManager.default.temporaryDirectory.appendingPathComponent("nodex-exports", isDirectory: true)
    )

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// Writes one file, replacing an earlier export of that name, and returns its address.
    public func write(_ contents: Data, named name: String, serverID: UUID) throws -> URL {
        let url = try createFolder(for: serverID).appendingPathComponent(name)
        try write(contents, to: url)
        return url
    }

    /// Writes several files into one folder and returns it. `request` numbers the requests in the order they began,
    /// and each has a place of its own. A newer folder replaces the earlier ones of the server. A request that ends
    /// after a newer one has written changes nothing and throws `Superseded`; one that fails leaves nothing behind.
    public func writeFolder(
        _ files: [String: Data], named name: String, serverID: UUID, request: Int
    ) throws -> URL {
        let place = try createFolder(for: serverID)
        guard try requests(in: place).allSatisfy({ $0 < request }) else { throw Superseded() }
        let own = place.appendingPathComponent(Self.requestPrefix + "\(request)", isDirectory: true)
        let folder = own.appendingPathComponent(name, isDirectory: true)
        do {
            try createFolder(at: folder)
            for (file, contents) in files {
                try write(contents, to: folder.appendingPathComponent(file))
            }
        } catch {
            try? FileManager.default.removeItem(at: own)
            throw error
        }
        for earlier in try requests(in: place) where earlier < request {
            try? FileManager.default.removeItem(at: place.appendingPathComponent(Self.requestPrefix + "\(earlier)"))
        }
        return folder
    }

    public struct Superseded: LocalizedError {
        public var errorDescription: String? { "A newer export of this server replaced this one." }
    }

    private static let requestPrefix = "request-"

    private func requests(in place: URL) throws -> [Int] {
        try FileManager.default.contentsOfDirectory(atPath: place.path).compactMap { name in
            name.hasPrefix(Self.requestPrefix) ? Int(name.dropFirst(Self.requestPrefix.count)) : nil
        }
    }

    public func remove(serverID: UUID) {
        try? FileManager.default.removeItem(at: folder(for: serverID))
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Earlier versions wrote exports straight into the temporary folder, where nothing removed them.
    public func removeLooseExports(in directory: URL = FileManager.default.temporaryDirectory) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names
        where name == "nodex-diagnostics.txt"
            || (name.hasPrefix("nodex-support-") && name.hasSuffix(".nodexbundle"))
            || (name.hasPrefix("nodex-history-") && name.hasSuffix(".csv"))
        {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private func folder(for serverID: UUID) -> URL {
        root.appendingPathComponent(serverID.uuidString, isDirectory: true)
    }

    private func createFolder(for serverID: UUID) throws -> URL {
        let url = folder(for: serverID)
        try createFolder(at: url)
        return url
    }

    /// Files are readable only while the device is unlocked; what is created in the folder inherits that.
    private func createFolder(at url: URL) throws {
        #if os(iOS)
            let attributes: [FileAttributeKey: Any]? = [.protectionKey: FileProtectionType.complete]
        #else
            let attributes: [FileAttributeKey: Any]? = nil
        #endif
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: attributes)
    }

    private func write(_ contents: Data, to url: URL) throws {
        #if os(iOS)
            try contents.write(to: url, options: [.atomic, .completeFileProtection])
        #else
            try contents.write(to: url, options: .atomic)
        #endif
    }
}
