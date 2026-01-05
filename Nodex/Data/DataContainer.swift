//
//  DataContainer.swift
//  Nodex
//
//  SwiftData container configuration
//

import Foundation
import SwiftData

@MainActor
enum DataContainer {
    static let shared: ModelContainer = {
        let schema = Schema([
            ServerConfigRecord.self,
            MetricRecordData.self,
            KnownHostKeyRecord.self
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
            fatalError("Failed to create ModelContainer: \(error)")
        }
    }()
}
