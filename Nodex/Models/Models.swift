import Foundation
import NodexCore
import Security

// MARK: - Keychain Helper

enum KeychainHelper {
    private static let service = Bundle.main.bundleIdentifier ?? "Nodex"

    static func save(id: String, string: String) throws {
        guard let data = string.data(using: .utf8) else {
            throw KeychainError.stringEncodingFailed
        }
        try save(id: id, data: data)
    }

    static func save(id: String, data: Data) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]

        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let updateQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: id,
                kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            ]
            let attributes: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            ]
            let updateStatus = SecItemUpdate(updateQuery as CFDictionary, attributes as CFDictionary)
            if updateStatus != errSecSuccess {
                #if targetEnvironment(simulator)
                    saveSimulatorFallback(id: id, data: data)
                    return
                #else
                    throw KeychainError.updateFailed(updateStatus)
                #endif
            }
        } else if status != errSecSuccess {
            #if targetEnvironment(simulator)
                saveSimulatorFallback(id: id, data: data)
                return
            #else
                throw KeychainError.saveFailed(status)
            #endif
        }
    }

    static func readString(id: String) -> String? {
        guard let data = read(id: id) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func read(id: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecSuccess {
            return result as? Data
        }
        #if targetEnvironment(simulator)
            return readSimulatorFallback(id: id)
        #else
            return nil
        #endif
    }

    /// The Keychain's status for reading one item. Code that deletes on absence must treat
    /// anything but errSecItemNotFound as present: a locked device answers
    /// errSecInteractionNotAllowed for an item that exists.
    static func lookupStatus(id: String) -> OSStatus {
        #if targetEnvironment(simulator)
            if readSimulatorFallback(id: id) != nil { return errSecSuccess }
        #endif
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
        var result: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &result)
    }

    static func delete(id: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
        SecItemDelete(query as CFDictionary)
        #if targetEnvironment(simulator)
            deleteSimulatorFallback(id: id)
        #endif
    }

    static func deleteAll() {
        let scopedQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
        SecItemDelete(scopedQuery as CFDictionary)

        #if targetEnvironment(simulator)
            simulatorFallbackState.deleteAll()
            let defaults = UserDefaults.standard
            for key in defaults.dictionaryRepresentation().keys {
                if key.hasPrefix(simulatorFallbackPrefix) {
                    defaults.removeObject(forKey: key)
                }
            }
        #endif
    }

    /// The IDs of every stored item, or nil when the Keychain did not answer: "could not list" is not "none".
    static func storedIDs() -> [String]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
        var result: AnyObject?
        switch SecItemCopyMatching(query as CFDictionary, &result) {
        case errSecSuccess:
            return (result as? [[String: Any]])?.compactMap { $0[kSecAttrAccount as String] as? String }
        case errSecItemNotFound:
            return []
        default:
            return nil
        }
    }

    private static let accessClassKey = "com.nodex.keychain.accessClass.v1"

    /// The first App Store versions saved items that a locked phone can still read, and an item keeps the
    /// access class it was saved with. Moves them all to the class that `save` uses, once per install. Only an
    /// answer that covers every item counts as done, so a launch on a locked phone tries again next time.
    static func tightenStoredItemsOnce(
        defaults: UserDefaults = .standard,
        update: () -> OSStatus = tightenStoredItems
    ) {
        guard !defaults.bool(forKey: accessClassKey) else { return }
        let status = update()
        if status == errSecSuccess || status == errSecItemNotFound {
            defaults.set(true, forKey: accessClassKey)
        }
    }

    private static func tightenStoredItems() -> OSStatus {
        let everyItem: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
        let attributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        return SecItemUpdate(everyItem as CFDictionary, attributes as CFDictionary)
    }

    enum KeychainError: Error {
        case saveFailed(OSStatus)
        case updateFailed(OSStatus)
        case stringEncodingFailed
    }

    fileprivate static func errorMessage(for status: OSStatus) -> String {
        if let message = SecCopyErrorMessageString(status, nil) as String? {
            return message
        }
        return "Keychain error \(status)"
    }

    private static let simulatorFallbackPrefix = "nodex.keychain.simulator."

    enum SimulatorCredentialFallbackBackend {
        case inMemory
        case userDefaults
    }

    enum SimulatorCredentialFallbackPolicy {
        static let warningText =
            SimulatorSecretStoragePolicy.warningText

        static func backend(isUITest: Bool) -> SimulatorCredentialFallbackBackend {
            switch SimulatorSecretStoragePolicy.storage(
                for: SimulatorSecretStorageContext(
                    isUITest: isUITest,
                    hasUserDefaultsValue: false
                )
            ) {
            case .inMemoryFallback:
                return .inMemory
            case .userDefaultsFallback:
                return .userDefaults
            }
        }
    }

    private final class SimulatorCredentialFallbackState: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: Data] = [:]
        private var didLogUserDefaultsWarning = false

        func save(_ data: Data, for key: String) {
            lock.lock()
            storage[key] = data
            lock.unlock()
        }

        func read(_ key: String) -> Data? {
            lock.lock()
            let value = storage[key]
            lock.unlock()
            return value
        }

        func delete(_ key: String) {
            lock.lock()
            storage.removeValue(forKey: key)
            lock.unlock()
        }

        func deleteAll() {
            lock.lock()
            storage.removeAll()
            lock.unlock()
        }

        func markUserDefaultsWarningLogged() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if didLogUserDefaultsWarning {
                return false
            }
            didLogUserDefaultsWarning = true
            return true
        }
    }

    private static let simulatorFallbackState = SimulatorCredentialFallbackState()

    /// False in Release builds, where `UITestBootstrap` is an inert stub.
    private static var isUITestRuntime: Bool {
        UITestBootstrap.isEnabled
    }

    private static func saveSimulatorFallback(id: String, data: Data) {
        let key = simulatorFallbackPrefix + id
        switch SimulatorCredentialFallbackPolicy.backend(isUITest: isUITestRuntime) {
        case .inMemory:
            simulatorFallbackState.save(data, for: key)
        case .userDefaults:
            logSimulatorFallbackWarningIfNeeded()
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private static func readSimulatorFallback(id: String) -> Data? {
        let key = simulatorFallbackPrefix + id
        switch SimulatorCredentialFallbackPolicy.backend(isUITest: isUITestRuntime) {
        case .inMemory:
            return simulatorFallbackState.read(key)
        case .userDefaults:
            if let data = UserDefaults.standard.data(forKey: key) {
                logSimulatorFallbackWarningIfNeeded()
                return data
            }
            return nil
        }
    }

    private static func deleteSimulatorFallback(id: String) {
        let key = simulatorFallbackPrefix + id
        switch SimulatorCredentialFallbackPolicy.backend(isUITest: isUITestRuntime) {
        case .inMemory:
            simulatorFallbackState.delete(key)
        case .userDefaults:
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private static func logSimulatorFallbackWarningIfNeeded() {
        guard simulatorFallbackState.markUserDefaultsWarningLogged() else { return }
        NSLog("%@", SimulatorCredentialFallbackPolicy.warningText)
    }
}

extension KeychainHelper.KeychainError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .saveFailed(let status):
            return "Keychain save failed: \(KeychainHelper.errorMessage(for: status))"
        case .updateFailed(let status):
            return "Keychain update failed: \(KeychainHelper.errorMessage(for: status))"
        case .stringEncodingFailed:
            return "Could not encode this value for secure storage."
        }
    }
}

func normalizeSSHFingerprint(_ fingerprint: String) -> String {
    HostKeyTrustLogic.normalizeFingerprint(fingerprint)
}

enum KeychainID {
    static func auth(for serverID: UUID) -> String {
        CredentialIdentifiers.auth(for: serverID)
    }

    static func sudo(for serverID: UUID) -> String {
        CredentialIdentifiers.sudo(for: serverID)
    }

    static func sshKey(for keyID: UUID) -> String {
        CredentialIdentifiers.sshKey(for: keyID)
    }

    static func passphraseCompanion(for secretID: String) -> String {
        CredentialIdentifiers.passphraseCompanion(for: secretID)
    }

    static func sshKeyPassphrase(for keyID: UUID) -> String {
        CredentialIdentifiers.sshKeyPassphrase(for: keyID)
    }

    static func authPassphrase(for serverID: UUID) -> String {
        CredentialIdentifiers.authPassphrase(for: serverID)
    }
}

enum AuthMethod: Codable, Equatable, Sendable {
    case password(keychainID: String)
    case keyFile(String)  // path to key file
    case keyData(keychainID: String)  // raw key data stored in keychain
    case none

    private enum CodingKeys: String, CodingKey {
        case password, keyFile, keyData, none
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .password(let id):
            try container.encode(id, forKey: .password)
        case .keyFile(let path):
            try container.encode(path, forKey: .keyFile)
        case .keyData(let id):
            try container.encode(id, forKey: .keyData)
        case .none:
            try container.encode(true, forKey: .none)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try container.decodeIfPresent(String.self, forKey: .password) {
            self = .password(keychainID: id)
        } else if let path = try container.decodeIfPresent(String.self, forKey: .keyFile) {
            self = .keyFile(path)
        } else if let id = try container.decodeIfPresent(String.self, forKey: .keyData) {
            self = .keyData(keychainID: id)
        } else if container.contains(.none) {
            self = .none
        } else {
            // Fallback for legacy data (if any remains, though we should migrate)
            self = .none
        }
    }

    var diagnosticDescription: String {
        switch self {
        case .password:
            return "password"
        case .keyFile:
            return "keyFile"
        case .keyData:
            return "keyData"
        case .none:
            return "none"
        }
    }

    var keychainSecretID: String? {
        switch self {
        case .password(let id), .keyData(let id):
            return id
        case .keyFile, .none:
            return nil
        }
    }
}

enum DistroFamily: String, Codable, CaseIterable, Identifiable, Sendable {
    case debian
    case fedora
    case rhel
    case suse
    case opensuse
    case arch

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        switch rawValue.lowercased() {
        case "centos", "almalinux", "rocky": self = .rhel
        case "ubuntu", "pop", "mint", "elementary": self = .debian
        case "manjaro": self = .arch
        case "sled": self = .suse
        default:
            guard let val = DistroFamily(rawValue: rawValue) else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "Invalid DistroFamily: \(rawValue)")
            }
            self = val
        }
    }

    var displayName: String {
        switch self {
        case .debian: return "Debian"
        case .fedora: return "Fedora"
        case .rhel: return "RHEL"
        case .suse: return "SUSE"
        case .opensuse: return "openSUSE"
        case .arch: return "Arch"
        }
    }

    var packageManager: PackageManager {
        switch self {
        case .debian:
            return .apt
        case .fedora, .rhel:
            return .dnf
        case .suse, .opensuse:
            return .zypper
        case .arch:
            return .pacman
        }
    }

    var group: DistroGroup {
        switch self {
        case .debian:
            return .debian
        case .fedora, .rhel:
            return .redhat
        case .suse, .opensuse:
            return .suse
        case .arch:
            return .arch
        }
    }
}

enum DistroGroup: String, Sendable {
    case debian = "Debian-based"
    case redhat = "Red Hat-based"
    case suse = "SUSE-based"
    case arch = "Arch-based"
}

enum PackageManager: String, Codable, Hashable, Sendable {
    case apt = "apt"
    case dnf = "dnf"
    case zypper = "zypper"
    case pacman = "pacman"

    var updateCommand: String {
        switch self {
        case .apt:
            return "apt-get update"
        case .dnf:
            return "dnf check-update || true"
        case .zypper:
            return "zypper refresh"
        case .pacman:
            return "pacman -Sy"
        }
    }
}

struct HostConfig: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var displayName: String
    var groupName: String?
    var tags: [String] = []
    var hostname: String
    var port: Int
    var username: String
    var authMethod: AuthMethod = .none
    var sudoKeychainID: String?  // Optional sudo password stored in keychain
    var passwordlessSudo: Bool = false
    var journalUseRoot: Bool = false
    var pollIntervalSeconds: Int
    var alertLookbackMinutes: Int
    /// Off unless the user turns it on: the lookup makes the server call outside services.
    var publicIPEnabled: Bool = false
    var distro: DistroFamily = .debian
    var capabilities: ServerCapabilities?
    var tmuxEnabled: Bool = false
    var tmuxSessionName: String?

    init(
        id: UUID,
        displayName: String,
        groupName: String? = nil,
        tags: [String] = [],
        hostname: String,
        port: Int,
        username: String,
        authMethod: AuthMethod = .none,
        sudoKeychainID: String? = nil,
        passwordlessSudo: Bool = false,
        journalUseRoot: Bool = false,
        pollIntervalSeconds: Int,
        alertLookbackMinutes: Int,
        publicIPEnabled: Bool = false,
        distro: DistroFamily = .debian,
        capabilities: ServerCapabilities? = nil,
        tmuxEnabled: Bool = false,
        tmuxSessionName: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.groupName = ServerMetadataPolicy.normalizeGroup(groupName)
        self.tags = ServerMetadataPolicy.parseTags(ServerMetadataPolicy.joinedTags(tags))
        self.hostname = hostname
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.sudoKeychainID = sudoKeychainID
        self.passwordlessSudo = passwordlessSudo
        self.journalUseRoot = journalUseRoot
        self.pollIntervalSeconds = pollIntervalSeconds
        self.alertLookbackMinutes = alertLookbackMinutes
        self.publicIPEnabled = publicIPEnabled
        self.distro = distro
        self.capabilities = capabilities
        self.tmuxEnabled = tmuxEnabled
        self.tmuxSessionName = tmuxSessionName
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, groupName, tags, hostname, port, username, authMethod, sudoKeychainID
        case passwordlessSudo, journalUseRoot, pollIntervalSeconds, alertLookbackMinutes
        case publicIPEnabled, distro, capabilities, tmuxEnabled, tmuxSessionName
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        groupName = ServerMetadataPolicy.normalizeGroup(try container.decodeIfPresent(String.self, forKey: .groupName))
        tags = ServerMetadataPolicy.parseTags(
            ServerMetadataPolicy.joinedTags(
                try container.decodeIfPresent([String].self, forKey: .tags) ?? []
            )
        )
        hostname = try container.decode(String.self, forKey: .hostname)
        port = try container.decode(Int.self, forKey: .port)
        username = try container.decode(String.self, forKey: .username)
        authMethod = try container.decodeIfPresent(AuthMethod.self, forKey: .authMethod) ?? .none
        sudoKeychainID = try container.decodeIfPresent(String.self, forKey: .sudoKeychainID)
        passwordlessSudo = try container.decodeIfPresent(Bool.self, forKey: .passwordlessSudo) ?? false
        journalUseRoot = try container.decodeIfPresent(Bool.self, forKey: .journalUseRoot) ?? false
        pollIntervalSeconds = try container.decode(Int.self, forKey: .pollIntervalSeconds)
        alertLookbackMinutes = try container.decode(Int.self, forKey: .alertLookbackMinutes)
        // A server saved before the setting existed keeps the lookup it had.
        publicIPEnabled = try container.decodeIfPresent(Bool.self, forKey: .publicIPEnabled) ?? true
        distro = try container.decodeIfPresent(DistroFamily.self, forKey: .distro) ?? .debian
        capabilities = try container.decodeIfPresent(ServerCapabilities.self, forKey: .capabilities)
        tmuxEnabled = try container.decodeIfPresent(Bool.self, forKey: .tmuxEnabled) ?? false
        tmuxSessionName = try container.decodeIfPresent(String.self, forKey: .tmuxSessionName)
    }
}

struct ServerGroupSection: Identifiable, Equatable, Sendable {
    let title: String
    let servers: [HostConfig]

    var id: String { title }
}

struct ServerCapabilities: Codable, Hashable, Sendable {
    var kernel: String?
    var hasLsblk: Bool = false
    var hasLsblkJSON: Bool = false
    var hasIPJSON: Bool = false
    var hasSystemctl: Bool = false
    var hasJournalctl: Bool = false
    var hasSudo: Bool = false
    var passwordlessSudo: Bool = false
    var packageManager: PackageManager?
    var hasSysstat: Bool = false
    var hasSensors: Bool = false

    var hasNvme: Bool = false
    var hasEthtool: Bool = false
    var hasDocker: Bool = false
    var dockerNeedsSudo: Bool = false
    var isPodman: Bool = false
    var hasTmux: Bool = false
    var tmuxWorks: Bool = false

    init(
        kernel: String? = nil,
        hasLsblk: Bool = false,
        hasLsblkJSON: Bool = false,
        hasIPJSON: Bool = false,
        hasSystemctl: Bool = false,
        hasJournalctl: Bool = false,
        hasSudo: Bool = false,
        passwordlessSudo: Bool = false,
        packageManager: PackageManager? = nil,
        hasSysstat: Bool = false,
        hasSensors: Bool = false,
        hasNvme: Bool = false,
        hasEthtool: Bool = false,
        hasDocker: Bool = false,
        dockerNeedsSudo: Bool = false,
        isPodman: Bool = false,
        hasTmux: Bool = false,
        tmuxWorks: Bool = false
    ) {
        self.kernel = kernel
        self.hasLsblk = hasLsblk
        self.hasLsblkJSON = hasLsblkJSON
        self.hasIPJSON = hasIPJSON
        self.hasSystemctl = hasSystemctl
        self.hasJournalctl = hasJournalctl
        self.hasSudo = hasSudo
        self.passwordlessSudo = passwordlessSudo
        self.packageManager = packageManager
        self.hasSysstat = hasSysstat
        self.hasSensors = hasSensors
        self.hasNvme = hasNvme
        self.hasEthtool = hasEthtool
        self.hasDocker = hasDocker
        self.dockerNeedsSudo = dockerNeedsSudo
        self.isPodman = isPodman
        self.hasTmux = hasTmux
        self.tmuxWorks = tmuxWorks
    }

    private enum CodingKeys: String, CodingKey {
        case kernel, hasLsblk, hasLsblkJSON, hasIPJSON
        case hasSystemctl, hasJournalctl, hasSudo, passwordlessSudo, packageManager
        case hasSysstat, hasSensors
        case hasNvme, hasEthtool, hasDocker, dockerNeedsSudo, isPodman, hasTmux, tmuxWorks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kernel = try container.decodeIfPresent(String.self, forKey: .kernel)
        hasLsblk = try container.decodeIfPresent(Bool.self, forKey: .hasLsblk) ?? false
        hasLsblkJSON = try container.decodeIfPresent(Bool.self, forKey: .hasLsblkJSON) ?? false
        hasIPJSON = try container.decodeIfPresent(Bool.self, forKey: .hasIPJSON) ?? false
        hasSystemctl = try container.decodeIfPresent(Bool.self, forKey: .hasSystemctl) ?? false
        hasJournalctl = try container.decodeIfPresent(Bool.self, forKey: .hasJournalctl) ?? false
        hasSudo = try container.decodeIfPresent(Bool.self, forKey: .hasSudo) ?? false
        passwordlessSudo = try container.decodeIfPresent(Bool.self, forKey: .passwordlessSudo) ?? false
        packageManager = try container.decodeIfPresent(PackageManager.self, forKey: .packageManager)
        hasSysstat = try container.decodeIfPresent(Bool.self, forKey: .hasSysstat) ?? false
        hasSensors = try container.decodeIfPresent(Bool.self, forKey: .hasSensors) ?? false
        hasNvme = try container.decodeIfPresent(Bool.self, forKey: .hasNvme) ?? false
        hasEthtool = try container.decodeIfPresent(Bool.self, forKey: .hasEthtool) ?? false
        hasDocker = try container.decodeIfPresent(Bool.self, forKey: .hasDocker) ?? false
        dockerNeedsSudo = try container.decodeIfPresent(Bool.self, forKey: .dockerNeedsSudo) ?? false
        isPodman = try container.decodeIfPresent(Bool.self, forKey: .isPodman) ?? false
        hasTmux = try container.decodeIfPresent(Bool.self, forKey: .hasTmux) ?? false
        tmuxWorks = try container.decodeIfPresent(Bool.self, forKey: .tmuxWorks) ?? false
    }
}

// MARK: - Docker Models

enum DockerContainerStatus: String, Sendable, Equatable {
    case running
    case exited
    case paused
    case restarting
    case created
    case dead
    case removing
    case unknown

    var isRunning: Bool { self == .running }

    var displayName: String {
        switch self {
        case .running: return "Running"
        case .exited: return "Exited"
        case .paused: return "Paused"
        case .restarting: return "Restarting"
        case .created: return "Created"
        case .dead: return "Dead"
        case .removing: return "Removing"
        case .unknown: return "Unknown"
        }
    }
}

struct DockerContainer: Identifiable, Sendable, Equatable {
    let id: String
    let shortID: String
    let name: String
    let image: String
    let imageID: String
    let status: DockerContainerStatus
    let statusString: String   // raw "Up 3 days", "Exited (0) 2 hours ago"
    let ports: [String]
    let composeProject: String?
    let composeService: String?
    let podName: String?
    let createdAt: String
    let command: String
    /// Nil when the container has no health check.
    var health: ContainerHealthCheck? = nil
    /// Read from root's Podman, which is separate from the login user's: every command for it goes through sudo.
    var runsAsRoot = false

    var isRunning: Bool { status.isRunning }
    /// A container that fails its health check still has the state "running".
    var isUnhealthy: Bool { isRunning && health == .unhealthy }
}

/// Nil is a value the runtime could not read, never 0.
struct DockerContainerStats: Identifiable, Sendable {
    let id: String
    let name: String
    let cpuPercent: Double?
    let memUsageBytes: Int64?
    let memLimitBytes: Int64?
    let memPercent: Double?
    let netRxBytes: Int64?
    let netTxBytes: Int64?
    let blockReadBytes: Int64?
    let blockWriteBytes: Int64?
    let pids: Int?

    var memPercent0to100: Double? { memPercent.map { min($0, 100) } }
}

struct DockerImage: Identifiable, Sendable {
    let id: String
    let repository: String
    let tag: String
    let digest: String
    let createdSince: String
    let size: String
}

struct DockerContainerEvent: Identifiable, Sendable, Equatable {
    let id: String
    let timestamp: Date
    let action: String
    let actorName: String
    let detail: String
}

// MARK: - Temperature Models

struct TemperatureReading: Identifiable, Equatable, Sendable {
    let id: String
    let sensorName: String
    let label: String
    let currentCelsius: Double
    let highCelsius: Double?
    let criticalCelsius: Double?
    /// When it was read, which is when it is made. A reading kept over later polls keeps its time.
    var observedAt = Date()

    var temperatureStatus: TemperatureStatus {
        if let critical = criticalCelsius, currentCelsius >= critical {
            return .critical
        }
        if let high = highCelsius, currentCelsius >= high {
            return .warning
        }
        if currentCelsius >= 80 {
            return .warning
        }
        return .normal
    }
}

enum TemperatureStatus: Sendable {
    case normal
    case warning
    case critical

    var color: String {
        switch self {
        case .normal: return "green"
        case .warning: return "orange"
        case .critical: return "red"
        }
    }
}

struct SystemTemperatures: Equatable, Sendable {
    var cpu: TemperatureReading?
    var gpu: TemperatureReading?
    var all: [TemperatureReading] = []

    var averageCpuTemp: Double? {
        cpu?.currentCelsius
    }
}

struct OverviewMetrics: Equatable, Sendable {
    var timestamp: Date

    // CPU
    /// Nil without a reading; `cpuIsWaiting` says whether one is on its way.
    var cpuUsagePercent: Double?
    var cpuCores: [CpuCoreLoad]
    var cpuTemperature: TemperatureReading?
    var load1: Double?
    var load5: Double?
    var load15: Double?

    // Memory
    var memUsedBytes: Int64
    var memTotalBytes: Int64
    var memFreeBytes: Int64
    var memAvailableBytes: Int64?
    var memBuffersBytes: Int64
    var memCachedBytes: Int64

    // Swap
    var swapUsedBytes: Int64
    var swapTotalBytes: Int64

    // Filesystems, the root volume included
    var volumes: [DiskVolume]

    // Uptime
    var uptimeSeconds: Int64

    // Availability (#32). Defaults keep every existing initialiser valid.
    /// True until a second counter sample exists, so there is no usage yet.
    var cpuIsWaiting: Bool = false
    /// When `volumes` were measured; nil when never. Core polls leave it alone.
    var volumesObservedAt: Date?
    /// The last check could not read every file system, so `volumes` can miss one or hold an old reading.
    var volumesIncomplete: Bool = false

    var rootVolume: DiskVolume? { volumes.first { $0.mountPoint == "/" } }
}

struct CpuCoreLoad: Identifiable, Equatable, Sendable {
    var id: Int
    var usagePercent: Double
}

enum AlertSeverity: String, Codable, Sendable {
    case info
    case warning
    case critical
}

enum AlertCategory: String, Codable, Sendable {
    case cpu
    case memory
    case disk
    case swap
    case network
    case service
    case system
    case other
}

struct LogEvent: Identifiable, Equatable, Sendable {
    var id: UUID
    var timestamp: Date
    var category: AlertCategory
    var severity: AlertSeverity
    var message: String
    var sourceService: String?
    /// The journal's own priority, 0 (emergency) to 7 (debug); nil when the entry carried none.
    var priority: Int? = nil
    /// The program that logged it. `sourceService` holds the unit it ran in, which many programs can share.
    var program: String? = nil
    var raw: String? = nil
}

/// One read of the journal: its entries, and what the read says it left out.
struct JournalReading: Equatable, Sendable {
    var events: [LogEvent] = []
    /// Entries journalctl printed that could not be decoded.
    var unreadableEntries = 0
    /// journalctl said that this account does not see the system's messages.
    var hiddenFromAccount = false
}

extension LogEvent {
    var eventDescription: String {
        message
    }
}

struct AlertItem: Identifiable, Equatable, Sendable {
    var id: UUID
    var title: String
    var serviceName: String?
    var severity: AlertSeverity
    var category: AlertCategory
    var timestamp: Date
    var message: String
    var rawLog: String
    var currentServiceState: ServiceState
    var firstSeen: Date
    var lastSeen: Date
    var occurrenceCount: Int
    var relatedLogs: [String]
    var localState: AlertLocalState? = nil

    var isResolved: Bool {
        switch currentServiceState {
        case .running, .stopped:
            return true
        case .other(let state):
            let lowered = state.lowercased()
            return ["active", "exited", "inactive", "masked"].contains(lowered)
        case .failed:
            return false
        }
    }

    /// Still open but snoozed: left out of the active list and counted apart. A recovered alert is listed as resolved.
    var isSnoozedAway: Bool {
        !isResolved && localState?.isSnoozed(now: .now) == true
    }

    var statusLabel: String {
        if isSnoozedAway {
            return "Snoozed"
        }
        if localState?.isAcknowledged == true && !isResolved {
            return "Acked"
        }
        if currentServiceState == .failed {
            return "Failed"
        }
        return isResolved ? "Resolved" : "Active"
    }
}

struct AlertLocalState: Codable, Equatable, Sendable {
    var acknowledgedAt: Date?
    var snoozedUntil: Date?

    var isAcknowledged: Bool {
        acknowledgedAt != nil
    }

    func isSnoozed(now: Date) -> Bool {
        guard let snoozedUntil else { return false }
        return snoozedUntil > now
    }
}

enum ConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case error(message: String)
}

struct DiskVolume: Identifiable, Equatable, Sendable {
    var id: String { mountPoint }
    var mountPoint: String
    var totalBytes: Int64
    var usedBytes: Int64
    var fsType: String?
    /// df's capacity figure, as the health rules use it; nil when df gave none.
    var usagePercent: Double?
}

extension DiskVolume {
    init(mount: DiskMount) {
        self.init(
            mountPoint: mount.mountPoint, totalBytes: mount.totalBytes, usedBytes: mount.usedBytes,
            fsType: mount.fsType, usagePercent: mount.usagePercent)
    }
}

// MARK: - Minimal monitoring models

struct CPUCoreSample: Identifiable, Equatable, Sendable {
    let id: Int
    let totalUsage: Double
}

struct CPUSummary: Equatable, Sendable {
    /// Nil when the counters were not readable or there is no earlier sample to compare them with.
    let totalUsage: Double?
    let perCore: [CPUCoreSample]
    /// Nil when the server did not report its load.
    let load1: Double?
    let load5: Double?
    let load15: Double?
    let uptimeSeconds: TimeInterval
    var rawTotals: [String: CPUTicks] = [:]

    /// The counters were read, so the next sample gives a usage.
    var isWaiting: Bool { totalUsage == nil && rawTotals["cpu"] != nil }
}

struct MemoryInfo: Equatable, Sendable {
    let totalBytes: Int64
    let usedBytes: Int64
    let freeBytes: Int64
    let availableBytes: Int64
    let cachedBytes: Int64
    let buffersBytes: Int64
    let swapTotalBytes: Int64
    let swapUsedBytes: Int64
}

struct DiskMount: Identifiable, Equatable, Sendable {
    let id: String
    let device: String
    let mountPoint: String
    let fsType: String
    let totalBytes: Int64
    let usedBytes: Int64
    /// df's capacity figure; nil when it printed none.
    let usagePercent: Double?
}

struct NetworkInterfaceSample: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let ipv4: String?
    let ipv6: String?
    let rxBytesPerSec: Double
    let txBytesPerSec: Double
    let rxTotalBytes: Int64
    let txTotalBytes: Int64
    let isUp: Bool
    let isDefaultRoute: Bool
    let speed: String?
    var rxHistory: [Double] = []
    var txHistory: [Double] = []
    /// What the kernel reported for the link; `.notReported` when only the counters were read.
    var linkState: NetworkLinkState = .notReported

    var ipv4Address: String? { ipv4 }
    var ipv6Address: String? { ipv6 }
    var rxRate: Double { rxBytesPerSec }
    var txRate: Double { txBytesPerSec }
    var rxBytes: Int64 { rxTotalBytes }
    var txBytes: Int64 { txTotalBytes }

    var displaySpeed: String {
        guard let speed = speed, let val = Int(speed), val > 0 else { return "Unknown" }
        if val >= 10000 { return "\(val / 1000) Gbps" }
        if val >= 1000 { return "\(val / 1000) Gbps" }
        return "\(val) Mbps"
    }
}

typealias NetworkInterface = NetworkInterfaceSample
typealias ServiceUnit = ServiceInfo

enum ServiceState: Equatable, Sendable {
    case running
    case failed
    case stopped
    case other(String)
}

struct ServiceInfo: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let description: String
    let loadState: String
    let activeState: String
    let subState: String
    let state: ServiceState
}

struct ProcessInfo: Identifiable, Equatable, Sendable {
    let id: Int
    let pid: Int
    let ppid: Int
    let user: String
    let cpuPercent: Double
    let memPercent: Double
    let command: String
}

struct PublicIPInfo: Equatable, Sendable {
    let ipv4: String?
}

struct SystemSnapshot: Equatable, Sendable {
    let cpu: CPUSummary
    let memory: MemoryInfo
    let mounts: [DiskMount]
    let interfaces: [NetworkInterfaceSample]
}

// MARK: - SSH Logging & Connection Quality

struct SSHLogEntry: Identifiable, Equatable, Sendable {
    let id = UUID()
    let timestamp: Date
    let direction: Direction
    let command: String
    let content: String
    let duration: TimeInterval?
    let error: String?

    enum Direction: String, Equatable {
        case sent = "TX"
        case received = "RX"
        case error = "ERR"
    }
}

enum ConnectionQuality: String, Equatable, Sendable {
    case excellent = "Excellent"
    case good = "Good"
    case fair = "Fair"
    case poor = "Poor"
    case unknown = "Unknown"

    var color: String {
        switch self {
        case .excellent: return "green"
        case .good: return "green"
        case .fair: return "orange"
        case .poor: return "red"
        case .unknown: return "gray"
        }
    }
}

// MARK: - Action Types

enum QuickActionResult: Sendable {
    case success(String)
    case failure(String)
    /// The command was sent, but its answer was lost: it may have worked.
    case unknown(String)
    /// sudo refused, so the command was not sent.
    case sudoRefused(SudoPrimeFailure, String)
}

enum ServiceAction: String, CaseIterable, Equatable, Sendable {
    case start = "start"
    case stop = "stop"
    case restart = "restart"
    case enable = "enable"
    case disable = "disable"
    case status = "status"

    var displayName: String { rawValue.capitalized }
    var icon: String {
        switch self {
        case .start: return "play.fill"
        case .stop: return "stop.fill"
        case .restart: return "arrow.clockwise"
        case .enable: return "checkmark.circle"
        case .disable: return "xmark.circle"
        case .status: return "info.circle"
        }
    }

    var isDestructive: Bool {
        return self == .stop || self == .disable
    }

    var requiresSudo: Bool {
        self != .status
    }

    var refreshesServices: Bool {
        self != .status
    }

    /// Throws for a name that is not a service unit, so nothing is sent for it.
    func command(for serviceName: String) throws -> String {
        let quoted = try ShellArgument.quote(SystemdUnitName(serviceName, requireService: true).rawValue)
        switch self {
        case .status:
            // is-active exits with a status for every state but active; the word it prints is the answer.
            return "systemctl is-active \(quoted) || true"
        default:
            return "systemctl \(rawValue) \(quoted)"
        }
    }
}

enum ProcessSignal: String, Equatable, Sendable {
    case term = "SIGTERM"
    case kill = "SIGKILL"
    case hup = "SIGHUP"
    case int = "SIGINT"

    var flag: String {
        switch self {
        case .term: return "-15"
        case .kill: return "-9"
        case .hup: return "-1"
        case .int: return "-2"
        }
    }
}

enum ServerPowerAction: String, CaseIterable, Equatable, Sendable {
    case reboot = "reboot"
    case shutdown = "shutdown"
    case poweroff = "poweroff"

    var displayName: String {
        switch self {
        case .reboot: return "Reboot"
        case .shutdown: return "Shutdown"
        case .poweroff: return "Power Off"
        }
    }

    var command: String {
        switch self {
        case .reboot: return "shutdown -r now"
        case .shutdown: return "shutdown -h +1"
        case .poweroff: return "shutdown -h now"
        }
    }

    var icon: String {
        switch self {
        case .reboot: return "arrow.clockwise"
        case .shutdown: return "power"
        case .poweroff: return "bolt.slash"
        }
    }
    var isDestructive: Bool { true }
}
