import Foundation
import SwiftData

/// The stored shape since schema version 1.1.0. Changing a stored property needs a new schema version: see
/// `NodexCurrentSchema`.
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
    // Availability (#32). The columns above stay non-optional so existing stores migrate lightweight;
    // a missing reading is written as 0 there and flagged false here. nil (every older row) means the
    // stored value is taken as measured, because its original meaning of zero cannot be recovered.
    var cpuMeasured: Bool?
    var memoryMeasured: Bool?
    var diskMeasured: Bool?
    var networkMeasured: Bool?
    var diskObservedAt: Date?
    var temperatureObservedAt: Date?

    init(
        id: UUID = UUID(),
        serverId: UUID,
        timestamp: Date,
        cpuUsage: Double,
        memoryUsage: Double,
        diskUsage: Double,
        cpuTemperature: Double? = nil,
        networkRxBytes: Int64 = 0,
        networkTxBytes: Int64 = 0,
        cpuMeasured: Bool? = nil,
        memoryMeasured: Bool? = nil,
        diskMeasured: Bool? = nil,
        networkMeasured: Bool? = nil,
        diskObservedAt: Date? = nil,
        temperatureObservedAt: Date? = nil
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
        self.cpuMeasured = cpuMeasured
        self.memoryMeasured = memoryMeasured
        self.diskMeasured = diskMeasured
        self.networkMeasured = networkMeasured
        self.diskObservedAt = diskObservedAt
        self.temperatureObservedAt = temperatureObservedAt
    }

    convenience init(from record: MetricRecord) {
        self.init(
            id: record.id,
            serverId: record.serverId,
            timestamp: record.timestamp,
            cpuUsage: record.cpuUsage ?? 0,
            memoryUsage: record.memoryUsage ?? 0,
            diskUsage: record.diskUsage ?? 0,
            cpuTemperature: record.cpuTemperature,
            networkRxBytes: record.networkRxBytes ?? 0,
            networkTxBytes: record.networkTxBytes ?? 0,
            cpuMeasured: record.cpuUsage != nil,
            memoryMeasured: record.memoryUsage != nil,
            diskMeasured: record.diskUsage != nil,
            networkMeasured: record.networkRxBytes != nil && record.networkTxBytes != nil,
            diskObservedAt: record.diskObservedAt,
            temperatureObservedAt: record.temperatureObservedAt
        )
    }

    func toMetricRecord() -> MetricRecord {
        MetricRecord(
            id: id,
            serverId: serverId,
            timestamp: timestamp,
            cpuUsage: cpuMeasured == false ? nil : cpuUsage,
            memoryUsage: memoryMeasured == false ? nil : memoryUsage,
            diskUsage: diskMeasured == false ? nil : diskUsage,
            cpuTemperature: cpuTemperature,
            networkRxBytes: networkMeasured == false ? nil : networkRxBytes,
            networkTxBytes: networkMeasured == false ? nil : networkTxBytes,
            diskObservedAt: diskObservedAt,
            temperatureObservedAt: temperatureObservedAt
        )
    }
}
