import Foundation
import SwiftData

@Model
final class MetricRecordData {
    // The composite index serves per-server chart fetches and latest-first
    // queries; the timestamp index serves retention cleanup across servers.
    // Keep this additive declaration so existing histories remain migratable.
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
        id: UUID = UUID(),
        serverId: UUID,
        timestamp: Date,
        cpuUsage: Double,
        memoryUsage: Double,
        diskUsage: Double,
        cpuTemperature: Double? = nil,
        networkRxBytes: Int64 = 0,
        networkTxBytes: Int64 = 0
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

    convenience init(from record: MetricRecord) {
        self.init(
            id: record.id,
            serverId: record.serverId,
            timestamp: record.timestamp,
            cpuUsage: record.cpuUsage,
            memoryUsage: record.memoryUsage,
            diskUsage: record.diskUsage,
            cpuTemperature: record.cpuTemperature,
            networkRxBytes: record.networkRxBytes,
            networkTxBytes: record.networkTxBytes
        )
    }

    func toMetricRecord() -> MetricRecord {
        MetricRecord(
            id: id,
            serverId: serverId,
            timestamp: timestamp,
            cpuUsage: cpuUsage,
            memoryUsage: memoryUsage,
            diskUsage: diskUsage,
            cpuTemperature: cpuTemperature,
            networkRxBytes: networkRxBytes,
            networkTxBytes: networkTxBytes
        )
    }
}
