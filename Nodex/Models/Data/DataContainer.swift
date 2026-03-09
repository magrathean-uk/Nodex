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
            #if DEBUG
            Logger.data.error("Persistent store unavailable, falling back to in-memory store: \(error)")
            #endif
            let fallback = ModelConfiguration(
                "Nodex-Fallback",
                schema: schema,
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
            if let container = try? ModelContainer(for: schema, configurations: [fallback]) {
                return container
            }
            preconditionFailure("Failed to initialize fallback ModelContainer")
        }
    }()
}
