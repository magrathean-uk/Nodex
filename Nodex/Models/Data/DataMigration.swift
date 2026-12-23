//
//  DataMigration.swift
//  Nodex
//
//  One-time migration from UserDefaults to SwiftData
//

import Foundation
import SwiftData
import os

@MainActor
enum DataMigration {
    private static let migrationKey = "com.nodex.swiftdata.migrated.v1"
    private static let legacyServersKey = "com.nodex.servers"
    private static let legacyMetricsKey = "com.nodex.metrics.history"
    
    /// False while servers or metrics of an old version still wait in UserDefaults, so the store may lack rows.
    static var isComplete: Bool { UserDefaults.standard.bool(forKey: migrationKey) }

    /// Performs one-time migration from UserDefaults to SwiftData.
    /// Safe to call multiple times - will no-op after first successful migration.
    static func migrateIfNeeded(
        context: ModelContext,
        defaults: UserDefaults = .standard,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) {
        guard !defaults.bool(forKey: migrationKey) else {
            return
        }
        
        var migratedServers = false
        var migratedMetrics = false
        var foundLegacyServers = false
        var foundLegacyMetrics = false
        
        // Migrate servers
        if let data = defaults.data(forKey: legacyServersKey) {
            foundLegacyServers = true
            do {
                let servers = try JSONDecoder().decode([HostConfig].self, from: data)
                // A failed save rolls the inserts back and keeps the legacy key for the next launch; ids
                // already stored (an earlier partial run) are skipped, so a retry cannot duplicate rows.
                var knownIDs = Set(try context.fetch(FetchDescriptor<ServerConfigRecord>()).map(\.id))
                try StorePersistence.commitThrowing(context, changes: { scratch in
                    for server in servers where knownIDs.insert(server.id).inserted {
                        scratch.insert(ServerConfigRecord(from: server))
                    }
                }, save: save)
                migratedServers = true
                #if DEBUG
                Logger.data.info("Migrated \(servers.count) servers from UserDefaults")
                #endif
            } catch {
                #if DEBUG
                Logger.data.error("Failed to migrate servers: \(error)")
                #endif
            }
        }
        
        // Migrate metrics history
        if let data = defaults.data(forKey: legacyMetricsKey) {
            foundLegacyMetrics = true
            do {
                let metrics = try JSONDecoder().decode([MetricRecord].self, from: data)
                var knownIDs = Set(try context.fetch(FetchDescriptor<MetricRecordData>()).map(\.id))
                try StorePersistence.commitThrowing(context, changes: { scratch in
                    for metric in metrics where knownIDs.insert(metric.id).inserted {
                        scratch.insert(MetricRecordData(from: metric))
                    }
                }, save: save)
                migratedMetrics = true
                #if DEBUG
                Logger.data.info("Migrated \(metrics.count) metric records from UserDefaults")
                #endif
            } catch {
                #if DEBUG
                Logger.data.error("Failed to migrate metrics: \(error)")
                #endif
            }
        }
        
        if migratedServers {
            defaults.removeObject(forKey: legacyServersKey)
        }
        if migratedMetrics {
            defaults.removeObject(forKey: legacyMetricsKey)
        }

        let shouldMarkMigrated = (!foundLegacyServers || migratedServers)
            && (!foundLegacyMetrics || migratedMetrics)
        if shouldMarkMigrated {
            defaults.set(true, forKey: migrationKey)
            #if DEBUG
            if foundLegacyServers || foundLegacyMetrics {
                Logger.data.info("Migration complete, legacy data cleaned up")
            }
            #endif
        }
    }
}
