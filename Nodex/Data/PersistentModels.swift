//
//  PersistentModels.swift
//  Nodex
//
//  SwiftData models for persistent storage
//

import Foundation
import SwiftData

// MARK: - Server Configuration

@Model
final class ServerConfigRecord {
    @Attribute(.unique) var id: UUID
    var displayName: String
    var hostname: String
    var port: Int
    var username: String
    
    // Auth - credentials stay in Keychain, we store references
    var authType: String  // "password", "keyFile", "keyData", "none"
    var authKeychainID: String?
    var keyFilePath: String?
    
    var pollIntervalSeconds: Int
    var alertLookbackMinutes: Int
    var distroRaw: String
    var sudoKeychainID: String?  // Optional sudo password reference
    
    var createdAt: Date
    var lastConnectedAt: Date?
    
    // ServerCapabilities (inline)
    var kernel: String?
    var hasLsblk: Bool = false
    var hasLsblkJSON: Bool = false
    var hasIPJSON: Bool = false
    var hasSysstat: Bool = false
    var hasSensors: Bool = false
    var hasSmart: Bool = false
    var hasNvme: Bool = false
    var hasEthtool: Bool = false
    var hasDocker: Bool = false
    
    init(
        id: UUID,
        displayName: String,
        hostname: String,
        port: Int,
        username: String,
        authType: String,
        authKeychainID: String?,
        keyFilePath: String?,
        pollIntervalSeconds: Int,
        alertLookbackMinutes: Int,
        distroRaw: String,
        createdAt: Date = Date(),
        lastConnectedAt: Date? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.hostname = hostname
        self.port = port
        self.username = username
        self.authType = authType
        self.authKeychainID = authKeychainID
        self.keyFilePath = keyFilePath
        self.pollIntervalSeconds = pollIntervalSeconds
        self.alertLookbackMinutes = alertLookbackMinutes
        self.distroRaw = distroRaw
        self.sudoKeychainID = nil
        self.createdAt = createdAt
        self.lastConnectedAt = lastConnectedAt
    }
    
    convenience init(from config: HostConfig) {
        var authType = "none"
        var authKeychainID: String? = nil
        var keyFilePath: String? = nil
        
        switch config.authMethod {
        case .password(let keychainID):
            authType = "password"
            authKeychainID = keychainID
        case .keyFile(let path):
            authType = "keyFile"
            keyFilePath = path
        case .keyData(let keychainID):
            authType = "keyData"
            authKeychainID = keychainID
        case .none:
            authType = "none"
        }
        
        self.init(
            id: config.id,
            displayName: config.displayName,
            hostname: config.hostname,
            port: config.port,
            username: config.username,
            authType: authType,
            authKeychainID: authKeychainID,
            keyFilePath: keyFilePath,
            pollIntervalSeconds: config.pollIntervalSeconds,
            alertLookbackMinutes: config.alertLookbackMinutes,
            distroRaw: config.distro.rawValue
        )
        
        if let caps = config.capabilities {
            self.kernel = caps.kernel
            self.hasLsblk = caps.hasLsblk
            self.hasLsblkJSON = caps.hasLsblkJSON
            self.hasIPJSON = caps.hasIPJSON
            self.hasSysstat = caps.hasSysstat
            self.hasSensors = caps.hasSensors
            self.hasSmart = caps.hasSmart
            self.hasNvme = caps.hasNvme
            self.hasEthtool = caps.hasEthtool
            self.hasDocker = caps.hasDocker
        }
        
        self.sudoKeychainID = config.sudoKeychainID
    }
    
    func toHostConfig() -> HostConfig {
        let authMethod: AuthMethod
        switch authType {
        case "password":
            authMethod = .password(keychainID: authKeychainID ?? "")
        case "keyFile":
            authMethod = .keyFile(keyFilePath ?? "")
        case "keyData":
            authMethod = .keyData(keychainID: authKeychainID ?? "")
        default:
            authMethod = .none
        }
        
        let distro = DistroFamily(rawValue: distroRaw) ?? .debian
        
        var capabilities: ServerCapabilities? = nil
        if kernel != nil || hasLsblk || hasSysstat || hasSensors {
            capabilities = ServerCapabilities(
                kernel: kernel,
                hasLsblk: hasLsblk,
                hasLsblkJSON: hasLsblkJSON,
                hasIPJSON: hasIPJSON,
                hasSysstat: hasSysstat,
                hasSensors: hasSensors,
                hasSmart: hasSmart,
                hasNvme: hasNvme,
                hasEthtool: hasEthtool,
                hasDocker: hasDocker
            )
        }
        
        return HostConfig(
            id: id,
            displayName: displayName,
            hostname: hostname,
            port: port,
            username: username,
            authMethod: authMethod,
            sudoKeychainID: sudoKeychainID,
            pollIntervalSeconds: pollIntervalSeconds,
            alertLookbackMinutes: alertLookbackMinutes,
            distro: distro,
            capabilities: capabilities
        )
    }
}

// MARK: - Metric History

@Model
final class MetricRecordData {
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
