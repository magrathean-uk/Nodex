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

    /// Writes several files into one folder and returns it. Each call gets a place of its own, so an earlier request
    /// that ends later never changes what a newer one shares. `removeFolder` deletes one that is no longer wanted.
    public func writeFolder(_ files: [String: Data], named name: String, serverID: UUID) throws -> URL {
        let folder = try createFolder(for: serverID)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try createFolder(at: folder)
        for (file, contents) in files {
            try write(contents, to: folder.appendingPathComponent(file))
        }
        return folder
    }

    /// Removes what one `writeFolder` call created.
    public func removeFolder(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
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
