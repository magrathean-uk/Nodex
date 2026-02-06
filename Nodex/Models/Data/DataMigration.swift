//
//  DataMigration.swift
//  Nodex
//
//  One-time migration from UserDefaults to SwiftData
//

import Foundation
import SwiftData

@MainActor
enum DataMigration {
    private static let migrationKey = "com.nodex.swiftdata.migrated.v1"
    private static let legacyServersKey = "com.nodex.servers"
    private static let legacyMetricsKey = "com.nodex.metrics.history"
    
    /// Performs one-time migration from UserDefaults to SwiftData.
    /// Safe to call multiple times - will no-op after first successful migration.
    static func migrateIfNeeded(context: ModelContext) {
        guard !UserDefaults.standard.bool(forKey: migrationKey) else {
            return
        }
        
        var migratedServers = false
        var migratedMetrics = false
        var foundLegacyServers = false
        var foundLegacyMetrics = false
        
        // Migrate servers
        if let data = UserDefaults.standard.data(forKey: legacyServersKey) {
            foundLegacyServers = true
            do {
                let servers = try JSONDecoder().decode([HostConfig].self, from: data)
                for server in servers {
                    let record = ServerConfigRecord(from: server)
                    context.insert(record)
                }
                try context.save()
                migratedServers = true
                #if DEBUG
                print("[DataMigration] Migrated \(servers.count) servers from UserDefaults")
                #endif
            } catch {
                #if DEBUG
                print("[DataMigration] Failed to migrate servers: \(error)")
                #endif
            }
        }
        
        // Migrate metrics history
        if let data = UserDefaults.standard.data(forKey: legacyMetricsKey) {
            foundLegacyMetrics = true
            do {
                let metrics = try JSONDecoder().decode([MetricRecord].self, from: data)
                for metric in metrics {
                    let record = MetricRecordData(from: metric)
                    context.insert(record)
                }
                try context.save()
                migratedMetrics = true
                #if DEBUG
                print("[DataMigration] Migrated \(metrics.count) metric records from UserDefaults")
                #endif
            } catch {
                #if DEBUG
                print("[DataMigration] Failed to migrate metrics: \(error)")
                #endif
            }
        }
        
        if migratedServers {
            UserDefaults.standard.removeObject(forKey: legacyServersKey)
        }
        if migratedMetrics {
            UserDefaults.standard.removeObject(forKey: legacyMetricsKey)
        }

        let shouldMarkMigrated = (!foundLegacyServers || migratedServers)
            && (!foundLegacyMetrics || migratedMetrics)
        if shouldMarkMigrated {
            UserDefaults.standard.set(true, forKey: migrationKey)
            #if DEBUG
            if foundLegacyServers || foundLegacyMetrics {
                print("[DataMigration] Migration complete, legacy data cleaned up")
            }
            #endif
        }
    }
}
