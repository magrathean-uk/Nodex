//
//  DataContainer.swift
//  Nodex
//
//  SwiftData schema versions, container configuration and load state
//

import Foundation
import Observation
import SwiftData
import os

// MARK: - Schema versions

/// The stored shape of Nodex 6.1.0 to 2026.12.0. A store matches a version by the shape of its models, so
/// this must describe exactly what those releases wrote.
enum NodexSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }

    static var models: [any PersistentModel.Type] {
        [
            ServerConfigRecord.self,
            NodexSchemaV1.MetricRecordData.self,
            KnownHostKeyRecord.self,
            KnownHostTrustEventRecord.self,
            SSHKeyRecord.self,
        ]
    }

    /// Frozen copy: metric rows before the availability columns. Never change it.
    @Model
    final class MetricRecordData {
        #Index<MetricRecordData>([\.serverId, \.timestamp], [\.timestamp])

        var id: UUID
        var serverId: UUID
        var timestamp: Date
        var cpuUsage: Double
        var memoryUsage: Double
        var diskUsage: Double
        var cpuTemperature: Double?
        var networkRxBytes: Int64
        var networkTxBytes: Int64

        init(
            id: UUID, serverId: UUID, timestamp: Date, cpuUsage: Double, memoryUsage: Double, diskUsage: Double,
            cpuTemperature: Double?, networkRxBytes: Int64, networkTxBytes: Int64
        ) {
            self.id = id
            self.serverId = serverId
            self.timestamp = timestamp
            self.cpuUsage = cpuUsage
            self.memoryUsage = memoryUsage
            self.diskUsage = diskUsage
            self.cpuTemperature = cpuTemperature
            self.networkRxBytes = networkRxBytes
            self.networkTxBytes = networkTxBytes
        }
    }
}

/// The stored shape since Nodex 2027.1.0, which added the availability columns of MetricRecordData. That
/// release still called it 1.0.0, but its stores have this shape and open without a migration.
enum NodexSchemaV2: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 1, 0) }

    static var models: [any PersistentModel.Type] {
        [
            ServerConfigRecord.self,
            MetricRecordData.self,
            KnownHostKeyRecord.self,
            KnownHostTrustEventRecord.self,
            SSHKeyRecord.self,
        ]
    }
}

/// The version made of the app's live @Model types. To change one of them, first freeze a copy of its present
/// shape inside this version, as NodexSchemaV1 does, then add the next version and a stage from this one, and
/// point this alias at it.
typealias NodexCurrentSchema = NodexSchemaV2

enum NodexMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [NodexSchemaV1.self, NodexSchemaV2.self] }
    static var stages: [MigrationStage] {
        // Only optional columns were added, and nil there already means a row from before them.
        [.lightweight(fromVersion: NodexSchemaV1.self, toVersion: NodexSchemaV2.self)]
    }
}

// MARK: - Container

@MainActor
enum DataContainer {
    /// The store name sets the default file (Application Support/Nodex.store); keep it.
    static let storeName = "Nodex"

    /// Opens the on-disk store through the versioned schema. Throws instead of
    /// falling back to an in-memory store: an empty stand-in would hide saved
    /// servers and turn a changed host key into a first-contact prompt.
    static func openPersistentStore(url: URL? = nil) throws -> ModelContainer {
        let schema = Schema(versionedSchema: NodexCurrentSchema.self)
        let configuration = configuration(schema: schema, url: url)
        do {
            return try ModelContainer(
                for: schema,
                migrationPlan: NodexMigrationPlan.self,
                configurations: [configuration]
            )
        } catch {
            // The plan refuses a store whose shape is in none of its versions, and those of the releases before
            // 4.0 are not. What was added since is optional or has a default, so SwiftData finds the step itself.
            Logger.data.notice("Store matches no schema version: \(error, privacy: .public)")
            return try ModelContainer(for: schema, configurations: [configuration])
        }
    }

    /// The file `openPersistentStore()` opens when it is given no URL.
    static var defaultStoreURL: URL {
        configuration(schema: Schema(versionedSchema: NodexCurrentSchema.self), url: nil).url
    }

    private static func configuration(schema: Schema, url: URL?) -> ModelConfiguration {
        if let url {
            return ModelConfiguration(storeName, schema: schema, url: url, cloudKitDatabase: .none)
        }
        return ModelConfiguration(
            storeName,
            schema: schema,
            isStoredInMemoryOnly: false,
            cloudKitDatabase: .none
        )
    }

    // MARK: Setting an unreadable store aside

    /// The store file and the files SQLite keeps beside it. They belong together: a new store must never
    /// open next to the old -wal file.
    private static let storeFileSuffixes = ["", "-wal", "-shm"]
    private static let setAsidePrefix = "\(storeName)-unreadable-"

    /// Where the old files wait until a new store has opened. While this folder exists the store beside it is
    /// not the user's, or not complete, so `restoreStoreSetAside` runs before every open. That is what makes a
    /// crash or a failed move at any point harmless; nothing in memory has to remember it.
    private static func waitingFolder(for store: URL) -> URL {
        store.deletingLastPathComponent().appendingPathComponent(setAsidePrefix + "waiting", isDirectory: true)
    }

    /// Moves the store files into the waiting folder. Deletes nothing.
    static func setStoreAside(_ store: URL) throws {
        // Without a store file, the old data is not what keeps a store from opening.
        guard FileManager.default.fileExists(atPath: store.path) else { throw CocoaError(.fileNoSuchFile) }
        let folder = waitingFolder(for: store)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty else {
            throw CocoaError(.fileWriteFileExists)
        }
        // The store file goes last: once it is in the folder, all files are.
        for suffix in storeFileSuffixes.reversed() {
            let file = store.lastPathComponent + suffix
            let origin = store.deletingLastPathComponent().appendingPathComponent(file)
            guard FileManager.default.fileExists(atPath: origin.path) else { continue }
            try FileManager.default.moveItem(at: origin, to: folder.appendingPathComponent(file))
        }
    }

    /// Puts files from the waiting folder back. Throws while they cannot go back; then no store may be opened.
    static func restoreStoreSetAside(_ store: URL) throws {
        let folder = waitingFolder(for: store)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        let directory = store.deletingLastPathComponent()
        let waiting = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        if waiting.contains(store.lastPathComponent) {
            // All old files are in the folder, so those in their place belong to a new store that was never used.
            for suffix in storeFileSuffixes {
                let leftover = directory.appendingPathComponent(store.lastPathComponent + suffix)
                if FileManager.default.fileExists(atPath: leftover.path) {
                    try FileManager.default.removeItem(at: leftover)
                }
            }
        }
        // The store file goes first: once it is back, the files beside it are its own and are not removed again.
        for file in storeFileSuffixes.map({ store.lastPathComponent + $0 }) where waiting.contains(file) {
            try FileManager.default.moveItem(
                at: folder.appendingPathComponent(file), to: directory.appendingPathComponent(file))
        }
        try? FileManager.default.removeItem(at: folder)
    }

    /// A new store has opened, so the old files stay where they are, in a folder with the date as its name.
    static func keepStoreSetAside(_ store: URL, now: Date = .now) throws -> URL {
        let stamp = now.formatted(Date.ISO8601FormatStyle(timeSeparator: .omitted))
        let folder = store.deletingLastPathComponent()
            .appendingPathComponent(setAsidePrefix + stamp, isDirectory: true)
        try FileManager.default.moveItem(at: waitingFolder(for: store), to: folder)
        return folder
    }

    /// Whether an unreadable store waits beside `store`, or that could not be checked. Its rows still name
    /// their Keychain items.
    static func hasStoreSetAside(beside store: URL) -> Bool {
        let directory = store.deletingLastPathComponent().path
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return true }
        return names.contains { $0.hasPrefix(setAsidePrefix) }
    }

    /// For Reset App: the old files hold servers, trusted host keys and history too. False when some are left.
    static func deleteStoresSetAside(beside store: URL? = nil) -> Bool {
        let directory = (store ?? defaultStoreURL).deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return false }
        var deletedAll = true
        for name in names where name.hasPrefix(setAsidePrefix) {
            do {
                try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            } catch {
                Logger.data.error("Old store \(name, privacy: .public) not deleted: \(error, privacy: .public)")
                deletedAll = false
            }
        }
        return deletedAll
    }
}

/// Observable load state of the persistent store. The root view shows a blocking
/// error with Retry while the store is unavailable, and after a failed Retry also offers
/// a new store, which only the user's confirmation starts.
@MainActor
@Observable
final class PersistentStoreController {
    enum State {
        case notLoaded
        case ready(ModelContainer)
        case unavailable(message: String)
    }

    private(set) var state: State = .notLoaded
    /// The first failed open is the launch's own; a second one means that Retry failed too.
    private var failedOpens = 0
    var offersNewStore: Bool { failedOpens > 1 }
    @ObservationIgnored private let open: @MainActor () throws -> ModelContainer
    /// The file `open` opens; nil for the default store.
    @ObservationIgnored private let storeURL: URL?

    init(
        open: @escaping @MainActor () throws -> ModelContainer = { try DataContainer.openPersistentStore() },
        storeURL: URL? = nil
    ) {
        self.open = open
        self.storeURL = storeURL
    }

    /// Opens the store, or returns the container already open. Nil when it cannot be opened.
    @discardableResult
    func load() -> ModelContainer? {
        if case .ready(let container) = state {
            return container
        }
        do {
            try DataContainer.restoreStoreSetAside(storeURL ?? DataContainer.defaultStoreURL)
            let container = try open()
            state = .ready(container)
            return container
        } catch {
            Logger.data.fault("Persistent store unavailable: \(error, privacy: .public)")
            failedOpens += 1
            state = .unavailable(message: error.localizedDescription)
            return nil
        }
    }

    /// Moves the unreadable store to a dated folder and opens a new, empty one. Call it only after the user
    /// confirmed that. Nothing moves when the store opens after all, and the old files go back when a new
    /// store does not open either, because then they were not the cause.
    @discardableResult
    func startNewStore() -> ModelContainer? {
        guard offersNewStore else { return nil }
        if let container = load() { return container }
        let store = storeURL ?? DataContainer.defaultStoreURL
        do {
            try DataContainer.setStoreAside(store)
            let container = try open()
            let folder = try DataContainer.keepStoreSetAside(store)
            Logger.data.notice("Unreadable store kept in \(folder.lastPathComponent, privacy: .public)")
            state = .ready(container)
            return container
        } catch {
            Logger.data.fault("Unreadable store could not be replaced: \(error, privacy: .public)")
            state = .unavailable(message: error.localizedDescription)
        }
        // Back now if possible. If not, the next load, in this run or a later one, does it before it opens anything.
        do {
            try DataContainer.restoreStoreSetAside(store)
        } catch {
            Logger.data.fault("Unreadable store not put back yet: \(error, privacy: .public)")
        }
        return nil
    }
}
