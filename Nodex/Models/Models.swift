import Foundation

import Foundation
import Security

// MARK: - Keychain Helper

enum KeychainHelper {
    static func save(id: String, data: Data) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: id,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        
        SecItemDelete(query as CFDictionary)
        let status = SecItemAdd(query as CFDictionary, nil)
        
        if status != errSecSuccess {
            throw KeychainError.saveFailed(status)
        }
    }
    
    static func read(id: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: id,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        
        if status == errSecSuccess {
            return result as? Data
        }
        return nil
    }
    
    static func delete(id: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: id
        ]
        SecItemDelete(query as CFDictionary)
    }
    
    enum KeychainError: Error {
        case saveFailed(OSStatus)
    }
}

enum AuthMethod: Codable, Equatable {
    case password(keychainID: String)
    case keyFile(String) // path to key file
    case keyData(keychainID: String)   // raw key data stored in keychain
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
}

enum DistroFamily: String, Codable, CaseIterable, Identifiable {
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
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid DistroFamily: \(rawValue)")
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

enum DistroGroup: String {
    case debian = "Debian-based"
    case redhat = "Red Hat-based"
    case suse = "SUSE-based"
    case arch = "Arch-based"
}

enum PackageManager: String {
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

struct HostConfig: Identifiable, Codable, Equatable {
    var id: UUID
    var displayName: String
    var hostname: String
    var port: Int
    var username: String
    var authMethod: AuthMethod = .none
    var sudoKeychainID: String?  // Optional sudo password stored in keychain
    var pollIntervalSeconds: Int
    var alertLookbackMinutes: Int
    var publicIPEnabled: Bool = true
    var distro: DistroFamily = .debian
    var capabilities: ServerCapabilities?
}

struct ServerCapabilities: Codable, Hashable {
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
}

// MARK: - Temperature Models

struct TemperatureReading: Identifiable, Equatable {
    let id: String
    let sensorName: String
    let label: String
    let currentCelsius: Double
    let highCelsius: Double?
    let criticalCelsius: Double?
    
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

enum TemperatureStatus {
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

struct SystemTemperatures: Equatable {
    var cpu: TemperatureReading?
    var gpu: TemperatureReading?
    var all: [TemperatureReading] = []
    
    var averageCpuTemp: Double? {
        cpu?.currentCelsius
    }
}

// MARK: - SMART Health Models

struct SmartDeviceHealth: Identifiable, Equatable {
    let id: String
    let devicePath: String
    let model: String?
    let serial: String?
    let health: SmartHealthStatus
    let temperature: Double?
    let powerOnHours: Int?
    let reallocatedSectors: Int?
    var attributes: [SmartAttribute] = []
}

enum SmartHealthStatus: String, Equatable {
    case passed = "PASSED"
    case failed = "FAILED"
    case unknown = "UNKNOWN"
    
    var color: String {
        switch self {
        case .passed: return "green"
        case .failed: return "red"
        case .unknown: return "orange"
        }
    }
}

struct SmartAttribute: Identifiable, Equatable {
    let id: Int
    let name: String
    let value: Int
    let worst: Int
    let threshold: Int
    let rawValue: String
}

// MARK: - Docker Models

struct DockerContainer: Identifiable, Equatable {
    let id: String
    let name: String
    let image: String
    let status: ContainerStatus
    let state: String
    let createdAt: Date?
    var stats: ContainerStats?
    var ports: [PortMapping] = []
}

enum ContainerStatus: String, Equatable {
    case running = "running"
    case exited = "exited"
    case paused = "paused"
    case restarting = "restarting"
    case dead = "dead"
    case created = "created"
    case unknown = "unknown"
    
    var color: String {
        switch self {
        case .running: return "green"
        case .exited: return "red"
        case .paused: return "orange"
        case .restarting: return "yellow"
        case .dead: return "red"
        case .created: return "gray"
        case .unknown: return "gray"
        }
    }
    
    var icon: String {
        switch self {
        case .running: return "play.fill"
        case .exited: return "stop.fill"
        case .paused: return "pause.fill"
        case .restarting: return "arrow.clockwise"
        case .dead: return "xmark.circle.fill"
        case .created: return "plus.circle"
        case .unknown: return "questionmark.circle"
        }
    }
}

struct ContainerStats: Equatable {
    let cpuPercent: Double
    let memoryUsed: Int64
    let memoryLimit: Int64
    let networkRx: Int64
    let networkTx: Int64
    let blockRead: Int64
    let blockWrite: Int64
    
    var memoryPercent: Double {
        guard memoryLimit > 0 else { return 0 }
        return (Double(memoryUsed) / Double(memoryLimit)) * 100
    }
}

struct PortMapping: Equatable {
    let hostPort: String
    let containerPort: String
    let protocol_: String
}

struct DockerImage: Identifiable, Equatable {
    let id: String
    let repository: String
    let tag: String
    let size: Int64
    let createdAt: Date?
}

struct OverviewMetrics: Equatable {
    var timestamp: Date

    // CPU
    var cpuUsagePercent: Double
    var cpuCores: [CpuCoreLoad]
    var cpuTemperature: CpuTemperature?
    var load1: Double
    var load5: Double
    var load15: Double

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

    // Root filesystem
    var rootUsedBytes: Int64
    var rootTotalBytes: Int64

    // Other filesystems
    var volumes: [DiskVolume]

    // Processes / uptime
    var processCount: Int
    var uptimeSeconds: Int64
}

struct CpuCoreLoad: Identifiable, Equatable {
    var id: Int
    var usagePercent: Double
}

struct CpuTemperature: Equatable {
    var current: Double?
    var high: Double?
}

enum AlertSeverity: String, Codable {
    case info
    case warning
    case critical
}

enum AlertCategory: String, Codable {
    case cpu
    case memory
    case disk
    case swap
    case network
    case service
    case system
    case other
}

struct LogEvent: Identifiable, Equatable {
    var id: UUID
    var timestamp: Date
    var category: AlertCategory
    var severity: AlertSeverity
    var message: String
    var sourceService: String?
    var raw: String? = nil
}

extension LogEvent {
    var eventDescription: String {
        message
    }
}

struct AlertItem: Identifiable, Equatable {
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
    
    var isResolved: Bool {
        switch currentServiceState {
        case .running, .stopped:
            return true
        case .other(let state):
            let lowered = state.lowercased()
            return lowered == "active" || lowered == "exited" || lowered == "inactive"
        case .failed:
            return false
        }
    }
    
    var statusLabel: String {
        if currentServiceState == .failed {
            return "Failed"
        }
        return isResolved ? "Resolved" : "Active"
    }
}

enum ConnectionState: Equatable {
    case disconnected
    case connecting
    case connected
    case error(message: String)
}

struct DiskVolume: Identifiable, Equatable {
    var id: String { mountPoint }
    var mountPoint: String
    var totalBytes: Int64
    var usedBytes: Int64
    var fsType: String?

    var usagePercent: Double {
        guard totalBytes > 0 else { return 0 }
        return (Double(usedBytes) / Double(totalBytes)) * 100
    }
}

// MARK: - Minimal monitoring models

struct CPUCoreSample: Identifiable, Equatable {
    let id: Int
    let user: Double
    let system: Double
    let idle: Double
    let iowait: Double
    let totalUsage: Double
}

struct CPUSummary: Equatable {
    let totalUsage: Double
    let perCore: [CPUCoreSample]
    let load1: Double
    let load5: Double
    let load15: Double
    let uptimeSeconds: TimeInterval
    var rawTotals: [String: CPUTickSnapshot] = [:]
}

struct CPUTickSnapshot: Equatable {
    let user: Double
    let nice: Double
    let system: Double
    let idle: Double
    let iowait: Double
    let irq: Double
    let softirq: Double
    let steal: Double

    var total: Double {
        user + nice + system + idle + iowait + irq + softirq + steal
    }

    var idleTotal: Double {
        idle + iowait
    }
}

struct MemoryInfo: Equatable {
    let totalBytes: Int64
    let usedBytes: Int64
    let freeBytes: Int64
    let availableBytes: Int64
    let cachedBytes: Int64
    let buffersBytes: Int64
    let swapTotalBytes: Int64
    let swapUsedBytes: Int64
}

struct DiskMount: Identifiable, Equatable {
    let id: String
    let device: String
    let mountPoint: String
    let fsType: String
    let totalBytes: Int64
    let usedBytes: Int64
}

struct DiskDeviceStats: Identifiable, Equatable {
    let id: String
    let name: String
    let readBytesPerSec: Double
    let writeBytesPerSec: Double
    let readIOPS: Double
    let writeIOPS: Double
    let utilPercent: Double
}

struct NetworkInterfaceSample: Identifiable, Equatable {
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

enum ServiceState: Equatable {
    case running
    case failed
    case stopped
    case other(String)
}

struct ServiceInfo: Identifiable, Equatable {
    let id: String
    let name: String
    let description: String
    let loadState: String
    let activeState: String
    let subState: String
    let state: ServiceState
}

struct ProcessInfo: Identifiable, Equatable {
    let id: Int
    let pid: Int
    let ppid: Int
    let user: String
    let cpuPercent: Double
    let memPercent: Double
    let command: String
}

struct PublicIPInfo: Equatable {
    let ipv4: String?
}

struct SystemSnapshot: Equatable {
    let cpu: CPUSummary
    let memory: MemoryInfo
    let mounts: [DiskMount]
    let disks: [DiskDeviceStats]
    let interfaces: [NetworkInterfaceSample]
}

// MARK: - SSH Logging & Connection Quality

struct SSHLogEntry: Identifiable, Equatable {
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

enum ConnectionQuality: String, Equatable {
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

enum QuickActionResult {
    case success(String)
    case failure(String)
}

enum ServiceAction: String, CaseIterable, Equatable {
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
}

enum ProcessSignal: String, Equatable {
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

enum ServerPowerAction: String, CaseIterable, Equatable {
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

enum DockerContainerAction: String, CaseIterable, Equatable {
    case start = "start"
    case stop = "stop"
    case restart = "restart"
    case pause = "pause"
    case unpause = "unpause"
    case remove = "rm -f"
    case logs = "logs --tail 100"
    
    var displayName: String {
        switch self {
        case .start: return "Start"
        case .stop: return "Stop"
        case .restart: return "Restart"
        case .pause: return "Pause"
        case .unpause: return "Unpause"
        case .remove: return "Remove"
        case .logs: return "View Logs"
        }
    }
    
    var icon: String {
        switch self {
        case .start: return "play.fill"
        case .stop: return "stop.fill"
        case .restart: return "arrow.clockwise"
        case .pause: return "pause.fill"
        case .unpause: return "play"
        case .remove: return "trash"
        case .logs: return "doc.text"
        }
    }
    var isDestructive: Bool { self == .stop || self == .remove }
}
