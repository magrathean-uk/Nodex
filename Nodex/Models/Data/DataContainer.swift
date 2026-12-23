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
/// point this alias at it. A store whose shape is in no version cannot be opened at all.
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
        return try ModelContainer(
            for: schema,
            migrationPlan: NodexMigrationPlan.self,
            configurations: [configuration(schema: schema, url: url)]
        )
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

    private static var setAsidePrefix: String { "\(storeName)-unreadable-" }

    /// Whether an unreadable store waits beside `store`, or that could not be checked. Its rows still name
    /// their Keychain items.
    static func hasStoreSetAside(beside store: URL) -> Bool {
        let directory = store.deletingLastPathComponent().path
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return true }
        return names.contains { $0.hasPrefix(setAsidePrefix) }
    }

    /// Moves the store files into a new dated folder beside them and returns that folder. Deletes nothing.
    /// When one file cannot be moved, the others go back and this throws.
    static func setStoreAside(_ store: URL, now: Date = .now) throws -> URL {
        let directory = store.deletingLastPathComponent()
        let stamp = now.formatted(Date.ISO8601FormatStyle(timeSeparator: .omitted))
        var folder = directory.appendingPathComponent(setAsidePrefix + stamp, isDirectory: true)
        // A folder of its own each time, also twice in one second: an earlier set-aside store is never mixed
        // with this one.
        var attempt = 1
        while FileManager.default.fileExists(atPath: folder.path) {
            attempt += 1
            folder = directory.appendingPathComponent("\(setAsidePrefix)\(stamp)-\(attempt)", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        // Nothing was moved: no empty folder stays behind.
        defer { removeIfEmpty(folder) }
        try moveStoreFiles(named: store.lastPathComponent, from: directory, to: folder)
        return folder
    }

    /// Puts a store that was set aside back, after no new store could be opened in its place. Only what
    /// that failed attempt left behind is removed.
    static func restoreStore(_ store: URL, from folder: URL) throws {
        let directory = store.deletingLastPathComponent()
        let name = store.lastPathComponent
        // Once the folder has given up the store file, the one beside it is the old store itself (an earlier
        // restore stopped halfway), not a leftover.
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
            for suffix in storeFileSuffixes {
                let leftover = directory.appendingPathComponent(name + suffix)
                if FileManager.default.fileExists(atPath: leftover.path) {
                    try FileManager.default.removeItem(at: leftover)
                }
            }
        }
        try moveStoreFiles(named: name, from: folder, to: directory)
        removeIfEmpty(folder)
    }

    private static func removeIfEmpty(_ folder: URL) {
        guard (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// The newest folder with a store that was set aside while no store is in its place, which means that the
    /// replacement stopped halfway, also in an earlier launch. Opening then would start an empty store that
    /// nobody asked for.
    static func strandedStore(of store: URL) -> URL? {
        guard !FileManager.default.fileExists(atPath: store.path) else { return nil }
        let directory = store.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(setAsidePrefix) }
            .sorted(by: >)
            .map { directory.appendingPathComponent($0, isDirectory: true) }
            .first {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent(store.lastPathComponent).path)
            }
    }

    private static func moveStoreFiles(named name: String, from source: URL, to destination: URL) throws {
        var moved: [String] = []
        do {
            for file in storeFileSuffixes.map({ name + $0 }) {
                let origin = source.appendingPathComponent(file)
                guard FileManager.default.fileExists(atPath: origin.path) else { continue }
                try FileManager.default.moveItem(at: origin, to: destination.appendingPathComponent(file))
                moved.append(file)
            }
        } catch {
            for file in moved {
                try? FileManager.default.moveItem(
                    at: destination.appendingPathComponent(file), to: source.appendingPathComponent(file))
            }
            throw error
        }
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
    private var storeFile: URL { storeURL ?? DataContainer.defaultStoreURL }
    /// The folder with the saved store while it is not in its place. Until it is back, only the user's
    /// confirmation may open anything there: a plain open would create an empty store.
    @ObservationIgnored private var displacedStore: URL?

    init(
        open: @escaping @MainActor () throws -> ModelContainer = { try DataContainer.openPersistentStore() },
        storeURL: URL? = nil
    ) {
        self.open = open
        self.storeURL = storeURL
    }

    /// Opens the store, or returns the container already open. Nil when it cannot be opened. A saved store
    /// that is not in its place goes back first.
    @discardableResult
    func load() -> ModelContainer? {
        if case .ready(let container) = state {
            return container
        }
        displacedStore = displacedStore ?? DataContainer.strandedStore(of: storeFile)
        if let displacedStore {
            do {
                try DataContainer.restoreStore(storeFile, from: displacedStore)
                self.displacedStore = nil
            } catch {
                Logger.data.fault("Saved store could not be put back: \(error, privacy: .public)")
                failedOpens += 1
                state = .unavailable(message: error.localizedDescription)
                return nil
            }
        }
        return openStore()
    }

    private func openStore() -> ModelContainer? {
        do {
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
        do {
            // Set when an earlier attempt could not put the old files back: they are safe in that folder.
            let folder = try displacedStore ?? DataContainer.setStoreAside(storeFile)
            displacedStore = folder
            if let container = openStore() {
                displacedStore = nil
                Logger.data.notice("Unreadable store kept in \(folder.lastPathComponent, privacy: .public)")
                return container
            }
            try DataContainer.restoreStore(storeFile, from: folder)
            displacedStore = nil
        } catch {
            Logger.data.fault("Unreadable store could not be replaced: \(error, privacy: .public)")
            state = .unavailable(message: error.localizedDescription)
        }
        return nil
    }
}
