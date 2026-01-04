import Foundation
import SwiftData

final class PersistenceController {
    static let shared = PersistenceController()

    enum CachePolicy: Int, CaseIterable {
        case oneMonth = 1
        case sixMonths = 2
        case oneYear = 3
        case all = 4

        var retentionDays: Int? {
            switch self {
            case .oneMonth:
                return 30
            case .sixMonths:
                return 180
            case .oneYear:
                return 365
            case .all:
                return nil
            }
        }
    }

    nonisolated let container: ModelContainer

    private init() {
        let schema = Schema([
            CarEntity.self,
            DriveEntity.self,
            ChargeSessionEntity.self,
            BatteryHealthSnapshotEntity.self,
            VehicleProfile.self,
            LocationVisitEntity.self,
            SyncStateEntity.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            container = try ModelContainer(for: schema, configurations: [config])
        } catch {
            // Fall back to in-memory storage if the on-disk container fails to load.
            NSLog("SwiftData store failed to load: \(error). Falling back to in-memory storage.")
            let fallbackConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            do {
                container = try ModelContainer(for: schema, configurations: [fallbackConfig])
            } catch {
                NSLog("SwiftData in-memory fallback failed: \(error). Attempting empty schema container.")
                let emptySchema = Schema([])
                let emptyConfig = ModelConfiguration(schema: emptySchema, isStoredInMemoryOnly: true)
                do {
                    container = try ModelContainer(for: emptySchema, configurations: [emptyConfig])
                } catch {
                    fatalError("SwiftData unavailable after fallback attempts: \(error)")
                }
            }
        }
    }

    nonisolated func newBackgroundContext() -> ModelContext {
        ModelContext(container)
    }

    func clearAllData() async throws {
        let context = newBackgroundContext()
        let cars = try context.fetch(FetchDescriptor<CarEntity>())
        cars.forEach { context.delete($0) }

        let drives = try context.fetch(FetchDescriptor<DriveEntity>())
        drives.forEach { context.delete($0) }

        let charges = try context.fetch(FetchDescriptor<ChargeSessionEntity>())
        charges.forEach { context.delete($0) }

        let snapshots = try context.fetch(FetchDescriptor<BatteryHealthSnapshotEntity>())
        snapshots.forEach { context.delete($0) }

        let profiles = try context.fetch(FetchDescriptor<VehicleProfile>())
        profiles.forEach { context.delete($0) }

        let visits = try context.fetch(FetchDescriptor<LocationVisitEntity>())
        visits.forEach { context.delete($0) }

        let syncState = try context.fetch(FetchDescriptor<SyncStateEntity>())
        syncState.forEach { context.delete($0) }
        try context.save()
    }

    func pruneOldData(policy: CachePolicy) async throws {
        guard let retentionDays = policy.retentionDays else { return }
        let cutoff = Calendar.current.date(byAdding: .day, value: -retentionDays, to: Date()) ?? Date()
        let context = newBackgroundContext()

        let drives = try context.fetch(FetchDescriptor<DriveEntity>(predicate: #Predicate { $0.startDate < cutoff }))
        drives.forEach { context.delete($0) }

        let charges = try context.fetch(FetchDescriptor<ChargeSessionEntity>(predicate: #Predicate { $0.startDate < cutoff }))
        charges.forEach { context.delete($0) }

        let snapshots = try context.fetch(FetchDescriptor<BatteryHealthSnapshotEntity>(predicate: #Predicate { $0.timestamp < cutoff }))
        snapshots.forEach { context.delete($0) }

        let visits = try context.fetch(FetchDescriptor<LocationVisitEntity>(predicate: #Predicate { $0.timestamp < cutoff }))
        visits.forEach { context.delete($0) }

        try context.save()
    }

    nonisolated static func computeAllocatedSize(at url: URL) -> Int64 {
        let resourceKeys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey]
        var total: Int64 = 0
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(resourceKeys))
        while let fileURL = enumerator?.nextObject() as? URL {
            guard let values = try? fileURL.resourceValues(forKeys: resourceKeys) else { continue }
            if values.isDirectory == true { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}
