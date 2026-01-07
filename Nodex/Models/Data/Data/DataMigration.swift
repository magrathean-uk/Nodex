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
        
        var migrated = false
        
        // Migrate servers
        if let data = UserDefaults.standard.data(forKey: legacyServersKey) {
            do {
                let servers = try JSONDecoder().decode([HostConfig].self, from: data)
                for server in servers {
                    let record = ServerConfigRecord(from: server)
                    context.insert(record)
                }
                try context.save()
                migrated = true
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
            do {
                let metrics = try JSONDecoder().decode([MetricRecord].self, from: data)
                for metric in metrics {
                    let record = MetricRecordData(from: metric)
                    context.insert(record)
                }
                try context.save()
                migrated = true
                #if DEBUG
                print("[DataMigration] Migrated \(metrics.count) metric records from UserDefaults")
                #endif
            } catch {
                #if DEBUG
                print("[DataMigration] Failed to migrate metrics: \(error)")
                #endif
            }
        }
        
        if migrated {
            // Mark migration complete
            UserDefaults.standard.set(true, forKey: migrationKey)
            
            // Clean up legacy data
            UserDefaults.standard.removeObject(forKey: legacyServersKey)
            UserDefaults.standard.removeObject(forKey: legacyMetricsKey)
            
            #if DEBUG
            print("[DataMigration] Migration complete, legacy data cleaned up")
            #endif
        } else {
            // No legacy data found, mark as migrated anyway
            UserDefaults.standard.set(true, forKey: migrationKey)
        }
    }
}
