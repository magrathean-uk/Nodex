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
    /// Nothing sets or reads it. It stays until the next schema version, which can drop it with a migration.
    var lastConnectedAt: Date?

    // ServerCapabilities (inline)
    var kernel: String?
    var hasLsblk: Bool = false
    /// No longer checked or read. They stay because removing a stored field changes the schema.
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
        self.init(
            id: config.id,
            displayName: config.displayName,
            groupName: config.groupName,
            tags: config.tags,
            hostname: config.hostname,
            port: config.port,
            username: config.username,
            authType: "none",
            authKeychainID: nil,
            keyFilePath: nil,
            pollIntervalSeconds: config.pollIntervalSeconds,
            alertLookbackMinutes: config.alertLookbackMinutes,
            publicIPEnabled: config.publicIPEnabled,
            distroRaw: config.distro.rawValue
        )
        apply(config)
    }

    /// Takes over everything a `HostConfig` holds. The creation date and the fields that nothing reads any more are
    /// not in it and stay as they are.
    func apply(_ config: HostConfig) {
        displayName = config.displayName
        groupName = config.groupName
        tags = config.tags
        hostname = config.hostname
        port = config.port
        username = config.username

        switch config.authMethod {
        case .password(let keychainID):
            (authType, authKeychainID, keyFilePath) = ("password", keychainID, nil)
        case .keyFile(let path):
            (authType, authKeychainID, keyFilePath) = ("keyFile", nil, path)
        case .keyData(let keychainID):
            (authType, authKeychainID, keyFilePath) = ("keyData", keychainID, nil)
        case .none:
            (authType, authKeychainID, keyFilePath) = ("none", nil, nil)
        }

        pollIntervalSeconds = config.pollIntervalSeconds
        alertLookbackMinutes = config.alertLookbackMinutes
        publicIPEnabled = config.publicIPEnabled
        distroRaw = config.distro.rawValue

        // Without capabilities every one of these goes back to its default: they were never checked.
        let caps = config.capabilities
        kernel = caps?.kernel
        hasLsblk = caps?.hasLsblk ?? false
        hasSystemctl = caps?.hasSystemctl ?? false
        hasJournalctl = caps?.hasJournalctl ?? false
        hasSudo = caps?.hasSudo ?? false
        passwordlessSudoDetected = caps?.passwordlessSudo ?? false
        packageManagerRaw = caps?.packageManager?.rawValue
        hasSysstat = caps?.hasSysstat ?? false
        hasSensors = caps?.hasSensors ?? false
        hasNvme = caps?.hasNvme ?? false
        hasEthtool = caps?.hasEthtool ?? false
        hasDocker = caps?.hasDocker ?? false
        dockerNeedsSudo = caps?.dockerNeedsSudo ?? false
        isPodman = caps?.isPodman ?? false
        hasTmux = caps?.hasTmux ?? false
        tmuxWorks = caps?.tmuxWorks ?? false

        sudoKeychainID = config.sudoKeychainID
        passwordlessSudo = config.passwordlessSudo
        journalUseRoot = config.journalUseRoot
        tmuxEnabled = config.tmuxEnabled
        tmuxSessionName = config.tmuxSessionName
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
