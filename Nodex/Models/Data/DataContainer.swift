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

/// The SwiftData schema that shipped in Nodex 6.1.0, before the schema was versioned.
/// It lists the app's current @Model types, so it must describe exactly what 6.1.0
/// wrote: existing stores then open with no migration. Any change to these models
/// needs a new VersionedSchema (with frozen copies of the V1 models) and a stage below.
enum NodexSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }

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

enum NodexMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [NodexSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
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
        let schema = Schema(versionedSchema: NodexSchemaV1.self)
        return try ModelContainer(
            for: schema,
            migrationPlan: NodexMigrationPlan.self,
            configurations: [configuration(schema: schema, url: url)]
        )
    }

    /// The file `openPersistentStore()` opens when it is given no URL.
    static var defaultStoreURL: URL {
        configuration(schema: Schema(versionedSchema: NodexSchemaV1.self), url: nil).url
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
        let folder = directory.appendingPathComponent(setAsidePrefix + stamp, isDirectory: true)
        // Throws when the folder exists, so an earlier set-aside store is never mixed with this one.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        // A folder left behind empty would block the next attempt within the same second.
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
    /// The old store while it is set aside and still has to go back. Opening without it would create an empty
    /// store in its place, and Retry would look like a success.
    @ObservationIgnored private var storeToRestore: (store: URL, folder: URL)?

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
            if let storeToRestore {
                try DataContainer.restoreStore(storeToRestore.store, from: storeToRestore.folder)
                self.storeToRestore = nil
            }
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
            let store = storeURL ?? DataContainer.defaultStoreURL
            let folder = try DataContainer.setStoreAside(store)
            if let container = load() {
                Logger.data.notice("Unreadable store kept in \(folder.lastPathComponent, privacy: .public)")
                return container
            }
            storeToRestore = (store, folder)
            try DataContainer.restoreStore(store, from: folder)
            storeToRestore = nil
        } catch {
            Logger.data.fault("Unreadable store could not be replaced: \(error, privacy: .public)")
            state = .unavailable(message: error.localizedDescription)
        }
        return nil
    }
}
