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
    var groupName: String?
    var tags: [String] = []
    var hostname: String
    var port: Int
    var username: String

    // Auth - credentials stay in Keychain, we store references
    var authType: String  // "password", "keyFile", "keyData", "none"
    var authKeychainID: String?
    var keyFilePath: String?

    var pollIntervalSeconds: Int
    var alertLookbackMinutes: Int
    var publicIPEnabled: Bool = true
    var distroRaw: String
    var sudoKeychainID: String?  // Optional sudo password reference
    var passwordlessSudo: Bool = false
    var journalUseRoot: Bool = false

    var createdAt: Date
    var lastConnectedAt: Date?

    // ServerCapabilities (inline)
    var kernel: String?
    var hasLsblk: Bool = false
    var hasLsblkJSON: Bool = false
    var hasIPJSON: Bool = false
    var hasSystemctl: Bool = false
    var hasJournalctl: Bool = false
    var hasSudo: Bool = false
    var passwordlessSudoDetected: Bool = false
    var packageManagerRaw: String?
    var hasSysstat: Bool = false
    var hasSensors: Bool = false
    var hasNvme: Bool = false
    var hasEthtool: Bool = false
    var hasDocker: Bool = false
    var dockerNeedsSudo: Bool = false
    var isPodman: Bool = false
    var hasTmux: Bool = false
    var tmuxWorks: Bool = false
    var tmuxEnabled: Bool = false
    var tmuxSessionName: String?

    init(
        id: UUID,
        displayName: String,
        groupName: String?,
        tags: [String],
        hostname: String,
        port: Int,
        username: String,
        authType: String,
        authKeychainID: String?,
        keyFilePath: String?,
        pollIntervalSeconds: Int,
        alertLookbackMinutes: Int,
        publicIPEnabled: Bool,
        distroRaw: String,
        createdAt: Date = Date(),
        lastConnectedAt: Date? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.groupName = groupName
        self.tags = tags
        self.hostname = hostname
        self.port = port
        self.username = username
        self.authType = authType
        self.authKeychainID = authKeychainID
        self.keyFilePath = keyFilePath
        self.pollIntervalSeconds = pollIntervalSeconds
        self.alertLookbackMinutes = alertLookbackMinutes
        self.publicIPEnabled = publicIPEnabled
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
            groupName: config.groupName,
            tags: config.tags,
            hostname: config.hostname,
            port: config.port,
            username: config.username,
            authType: authType,
            authKeychainID: authKeychainID,
            keyFilePath: keyFilePath,
            pollIntervalSeconds: config.pollIntervalSeconds,
            alertLookbackMinutes: config.alertLookbackMinutes,
            publicIPEnabled: config.publicIPEnabled,
            distroRaw: config.distro.rawValue
        )

        if let caps = config.capabilities {
            self.kernel = caps.kernel
            self.hasLsblk = caps.hasLsblk
            self.hasLsblkJSON = caps.hasLsblkJSON
            self.hasIPJSON = caps.hasIPJSON
            self.hasSystemctl = caps.hasSystemctl
            self.hasJournalctl = caps.hasJournalctl
            self.hasSudo = caps.hasSudo
            self.passwordlessSudoDetected = caps.passwordlessSudo
            self.packageManagerRaw = caps.packageManager?.rawValue
            self.hasSysstat = caps.hasSysstat
            self.hasSensors = caps.hasSensors
            self.hasNvme = caps.hasNvme
            self.hasEthtool = caps.hasEthtool
            self.hasDocker = caps.hasDocker
            self.dockerNeedsSudo = caps.dockerNeedsSudo
            self.isPodman = caps.isPodman
            self.hasTmux = caps.hasTmux
            self.tmuxWorks = caps.tmuxWorks
        }

        self.sudoKeychainID = config.sudoKeychainID
        self.passwordlessSudo = config.passwordlessSudo
        self.journalUseRoot = config.journalUseRoot
        self.tmuxEnabled = config.tmuxEnabled
        self.tmuxSessionName = config.tmuxSessionName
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
        if kernel != nil || hasLsblk || hasSystemctl || hasJournalctl || hasSudo || hasSysstat || hasSensors || hasNvme || hasEthtool || hasDocker || hasTmux || tmuxWorks {
            capabilities = ServerCapabilities(
                kernel: kernel,
                hasLsblk: hasLsblk,
                hasLsblkJSON: hasLsblkJSON,
                hasIPJSON: hasIPJSON,
                hasSystemctl: hasSystemctl,
                hasJournalctl: hasJournalctl,
                hasSudo: hasSudo,
                passwordlessSudo: passwordlessSudoDetected,
                packageManager: packageManagerRaw.flatMap(PackageManager.init(rawValue:)),
                hasSysstat: hasSysstat,
                hasSensors: hasSensors,
                hasNvme: hasNvme,
                hasEthtool: hasEthtool,
                hasDocker: hasDocker,
                dockerNeedsSudo: dockerNeedsSudo,
                isPodman: isPodman,
                hasTmux: hasTmux,
                tmuxWorks: tmuxWorks
            )
        }

        return HostConfig(
            id: id,
            displayName: displayName,
            groupName: groupName,
            tags: tags,
            hostname: hostname,
            port: port,
            username: username,
            authMethod: authMethod,
            sudoKeychainID: sudoKeychainID,
            passwordlessSudo: passwordlessSudo,
            journalUseRoot: journalUseRoot,
            pollIntervalSeconds: pollIntervalSeconds,
            alertLookbackMinutes: alertLookbackMinutes,
            publicIPEnabled: publicIPEnabled,
            distro: distro,
            capabilities: capabilities,
            tmuxEnabled: tmuxEnabled,
            tmuxSessionName: tmuxSessionName
        )
    }
}

// MARK: - Known Hosts

@Model
final class KnownHostKeyRecord {
    @Attribute(.unique) var key: String
    var host: String
    var port: Int
    var username: String
    var keyType: String
    var fingerprint: String
    var publicKey: String
    var trustedAt: Date
    var lastSeenAt: Date

    init(
        host: String,
        port: Int,
        username: String,
        keyType: String,
        fingerprint: String,
        publicKey: String,
        trustedAt: Date = Date(),
        lastSeenAt: Date = Date()
    ) {
        let normalizedHost = host.lowercased()
        let normalizedUser = username.lowercased()
        self.key = Self.makeKey(host: normalizedHost, port: port)
        self.host = normalizedHost
        self.port = port
        self.username = normalizedUser
        self.keyType = keyType
        self.fingerprint = normalizeSSHFingerprint(fingerprint)
        self.publicKey = publicKey
        self.trustedAt = trustedAt
        self.lastSeenAt = lastSeenAt
    }

    static func makeKey(host: String, port: Int) -> String {
        "\(host.lowercased())|\(port)"
    }

    static func legacyKey(host: String, port: Int, username: String) -> String {
        "\(host.lowercased())|\(port)|\(username.lowercased())"
    }
}

@Model
final class KnownHostTrustEventRecord {
    @Attribute(.unique) var id: UUID
    var host: String
    var port: Int
    var username: String
    var keyType: String
    var fingerprint: String
    var actionRaw: String
    var detail: String?
    var timestamp: Date

    init(
        id: UUID = UUID(),
        host: String,
        port: Int,
        username: String,
        keyType: String,
        fingerprint: String,
        actionRaw: String,
        detail: String? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.host = host.lowercased()
        self.port = port
        self.username = username.lowercased()
        self.keyType = keyType
        self.fingerprint = normalizeSSHFingerprint(fingerprint)
        self.actionRaw = actionRaw
        self.detail = detail
        self.timestamp = timestamp
    }
}

// MARK: - SSH Key Library

@Model
final class SSHKeyRecord {
    @Attribute(.unique) var id: UUID
    var name: String        // user-facing label, e.g. "MacBook Ed25519"
    var fingerprint: String // SHA256:xxxx for display
    var keychainID: String  // Keychain key where raw bytes live
    var keyType: String     // "rsa" | "ed25519" | "ecdsa"
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        fingerprint: String,
        keychainID: String,
        keyType: String
    ) {
        self.id = id
        self.name = name
        self.fingerprint = fingerprint
        self.keychainID = keychainID
        self.keyType = keyType
        self.createdAt = Date()
    }
}

// MARK: - Metric History

@Model
final class MetricRecordData {
    // Indexes added in C5 for the high-volume metrics table.
    //
    // Query patterns (Nodex/Models/Stores/MetricsStore.swift):
    //   - line 205: predicate $0.serverId == serverIdValue (chart fetch)
    //   - line 284: predicate $0.timestamp < cutoff       (eviction sweep)
    //   - line 333: predicate $0.serverId == serverIdValue
    //               sortBy   timestamp DESC               (latest-first chart)
    //
    // Composite (serverId, timestamp) covers the line-205 + line-333 queries
    // (a leading-column-only filter on serverId is satisfied by the composite
    // index in SQLite). The single-column timestamp index covers the
    // line-284 cleanup sweep, which doesn't filter by serverId.
    //
    // Sacred rule 4 (additive migrations only): CREATE INDEX is explicitly
    // additive and doesn't invalidate existing user data.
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
