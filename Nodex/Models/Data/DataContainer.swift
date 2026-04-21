//
//  DataContainer.swift
//  Nodex
//
//  SwiftData container configuration
//

import Foundation
import SwiftData
import os

@MainActor
enum DataContainer {
    static let shared: ModelContainer = {
        let schema = Schema([
            ServerConfigRecord.self,
            MetricRecordData.self,
            KnownHostKeyRecord.self,
            KnownHostTrustEventRecord.self,
            SSHKeyRecord.self
        ])
        
        let config = ModelConfiguration(
            "Nodex",
            schema: schema,
            isStoredInMemoryOnly: false,
            cloudKitDatabase: .none
        )
        
        do {
            return try ModelContainer(for: schema, configurations: [config])
        } catch {
            Logger.data.fault("Persistent store unavailable, falling back to in-memory store: \(error, privacy: .public)")
            let fallback = ModelConfiguration(
                "Nodex-Fallback",
                schema: schema,
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
            do {
                return try ModelContainer(for: schema, configurations: [fallback])
            } catch let memError {
                // Third fallback – plain container, no configuration at all
                do {
                    return try ModelContainer(for: schema)
                } catch let plainError {
                    fatalError("""
                        Nodex: every ModelContainer strategy failed.
                        • Primary:   \(error)
                        • In-memory: \(memError)
                        • Plain:     \(plainError)
                        """)
                }
            }
        }
    }()
}
