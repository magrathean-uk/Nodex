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
        let configuration: ModelConfiguration
        if let url {
            configuration = ModelConfiguration(storeName, schema: schema, url: url, cloudKitDatabase: .none)
        } else {
            configuration = ModelConfiguration(
                storeName,
                schema: schema,
                isStoredInMemoryOnly: false,
                cloudKitDatabase: .none
            )
        }
        return try ModelContainer(
            for: schema,
            migrationPlan: NodexMigrationPlan.self,
            configurations: [configuration]
        )
    }
}

/// Observable load state of the persistent store. The root view shows a blocking
/// error with Retry while the store is unavailable.
@MainActor
@Observable
final class PersistentStoreController {
    enum State {
        case notLoaded
        case ready(ModelContainer)
        case unavailable(message: String)
    }

    private(set) var state: State = .notLoaded
    @ObservationIgnored private let open: @MainActor () throws -> ModelContainer

    init(open: @escaping @MainActor () throws -> ModelContainer = { try DataContainer.openPersistentStore() }) {
        self.open = open
    }

    /// Opens the store, or returns the container already open. Nil when it cannot be opened.
    @discardableResult
    func load() -> ModelContainer? {
        if case .ready(let container) = state {
            return container
        }
        do {
            let container = try open()
            state = .ready(container)
            return container
        } catch {
            Logger.data.fault("Persistent store unavailable: \(error, privacy: .public)")
            state = .unavailable(message: error.localizedDescription)
            return nil
        }
    }
}
