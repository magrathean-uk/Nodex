import Foundation

// MARK: - Link state

/// What the kernel reports for an interface. `notReported` means the interface appears in the counters but no
/// link state was read, so it is shown as detected, never as up.
public enum NetworkLinkState: Equatable, Sendable {
    case up
    case down
    case unknown
    case notReported

    public var label: String {
        switch self {
        case .up: return "Up"
        case .down: return "Down"
        case .unknown: return "Unknown"
        case .notReported: return "Detected"
        }
    }

    /// Parses `grep -H "" /sys/class/net/*/operstate` lines: `/sys/class/net/<iface>/operstate:<value>`.
    public static func parseOperstates(_ raw: String) -> [String: NetworkLinkState] {
        var map: [String: NetworkLinkState] = [:]
        for line in raw.split(whereSeparator: \.isNewline) {
            guard let colon = line.lastIndex(of: ":") else { continue }
            let path = line[..<colon].split(separator: "/")
            guard let netIndex = path.lastIndex(of: "net"), netIndex + 2 < path.count,
                path[netIndex + 2] == "operstate"
            else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces).lowercased()
            switch value {
            case "up": map[String(path[netIndex + 1])] = .up
            case "down", "lowerlayerdown", "notpresent": map[String(path[netIndex + 1])] = .down
            case "": continue
            default: map[String(path[netIndex + 1])] = .unknown
            }
        }
        return map
    }
}

// MARK: - Live stream readiness

public enum NetworkStreamPhase: Equatable, Sendable {
    case offline
    case off
    case starting
    /// Requested, but no reading arrived in the time a start takes.
    case failed
    case receiving
    case interrupted
}

public struct NetworkStreamStatus: Equatable, Sendable {
    public let phase: NetworkStreamPhase
    public let isToggleEnabled: Bool
    public let isOn: Bool
    public let detail: String
}

public enum NetworkStreamPolicy {
    /// Frames arrive about every 0.5 s; this much silence is an interruption.
    public static let staleAfter: TimeInterval = 5
    /// A stream without a first frame for this long is not merely starting.
    public static let startTimeout: TimeInterval = 10

    public static func phase(
        isConnected: Bool, requested: Bool, requestedAt: Date?, lastFrameAt: Date?, now: Date
    ) -> NetworkStreamPhase {
        guard isConnected else { return .offline }
        guard requested else { return .off }
        guard let lastFrameAt else {
            guard let requestedAt else { return .starting }
            return now.timeIntervalSince(requestedAt) < startTimeout ? .starting : .failed
        }
        // A frame dated ahead of the clock has no age, so the stream counts as silent until the next one.
        let isRecent = now.timeIntervalSince(lastFrameAt) <= staleAfter && !ClockPolicy.isAhead(lastFrameAt, of: now)
        return isRecent ? .receiving : .interrupted
    }

    public static func status(
        isConnected: Bool, requested: Bool, requestedAt: Date?, lastFrameAt: Date?, now: Date
    ) -> NetworkStreamStatus {
        let phase = phase(
            isConnected: isConnected, requested: requested, requestedAt: requestedAt, lastFrameAt: lastFrameAt,
            now: now)
        switch phase {
        case .offline:
            return .init(phase: phase, isToggleEnabled: false, isOn: false,
                         detail: "Not connected. Connect to this server to stream live data.")
        case .off:
            return .init(phase: phase, isToggleEnabled: true, isOn: false, detail: "Showing the last snapshot")
        case .starting:
            return .init(phase: phase, isToggleEnabled: true, isOn: true, detail: "Starting, waiting for the first reading")
        case .failed:
            return .init(phase: phase, isToggleEnabled: true, isOn: true,
                         detail: "The server sends no live data. Showing the rates of the regular checks.")
        case .receiving:
            return .init(phase: phase, isToggleEnabled: true, isOn: true, detail: "Live network data")
        case .interrupted:
            return .init(phase: phase, isToggleEnabled: true, isOn: true,
                         detail: "Stream interrupted. Showing the last readings while it reconnects.")
        }
    }

    /// While frames arrive the stream owns the active rates; the slower poll then only enriches metadata.
    public static func streamOwnsRates(requested: Bool, lastFrameAt: Date?, now: Date) -> Bool {
        requested
            && phase(isConnected: true, requested: true, requestedAt: nil, lastFrameAt: lastFrameAt, now: now)
                == .receiving
    }

    /// The pause before the next attempt after `failures` attempts in a row without a reading: 2 s, then
    /// doubling up to 30 s, so a server that refuses the stream is not asked every two seconds.
    public static func retryDelay(afterFailures failures: Int) -> TimeInterval {
        min(30, 2 * pow(2, Double(min(max(failures, 1), 10) - 1)))
    }
}

// MARK: - Interface detail resolution

public enum InterfaceDetailResolution: Equatable, Sendable {
    case found
    case otherServer
    case gone

    /// The detail is bound to the server and interface name of the row that opened it.
    public static func resolve(
        boundServerID: UUID, selectedServerID: UUID, boundName: String, availableNames: [String]
    ) -> InterfaceDetailResolution {
        guard boundServerID == selectedServerID else { return .otherServer }
        return availableNames.contains(boundName) ? .found : .gone
    }
}

// MARK: - Public address

/// The last lookup outcome. A failed lookup records the attempt only: the cached address and its age stay.
public struct PublicIPRecord: Equatable, Sendable {
    public var address: String?
    public var fetchedAt: Date?
    public var lastAttemptAt: Date?
    public var lastAttemptFailed = false

    public init(address: String? = nil, fetchedAt: Date? = nil, lastAttemptAt: Date? = nil, lastAttemptFailed: Bool = false) {
        self.address = address
        self.fetchedAt = fetchedAt
        self.lastAttemptAt = lastAttemptAt
        self.lastAttemptFailed = lastAttemptFailed
    }

    public mutating func record(result: String?, at date: Date) {
        lastAttemptAt = date
        if let result, !result.isEmpty {
            address = result
            fetchedAt = date
            lastAttemptFailed = false
        } else {
            lastAttemptFailed = true
        }
    }
}

public enum PublicIPDisplay: Equatable, Sendable {
    case disabled
    case waiting(String)
    case fetching
    case unavailable
    case fresh(String)
    case cached(String, fetchedAt: Date)
}

public enum PublicIPPolicy {
    /// Lookups repeat every 5 minutes; an address that missed two of them is shown with its age.
    public static let currentFor: TimeInterval = 10 * 60

    /// What the switch sets off, for Settings. The names are those of the lookup command.
    public static let lookupExplanation =
        "Off for new servers. When on, this server asks api.ipify.org for its public address after connecting and "
        + "about every 5 minutes while the app is open. If that fails, it asks ipv4.icanhazip.com, ifconfig.me, "
        + "checkip.amazonaws.com and resolver1.opendns.com."

    /// How long an automatic lookup waits after the last one. A failed lookup can take many seconds, and a
    /// server whose firewall drops outgoing traffic fails every one, so the next one waits longer.
    public static func repeatInterval(after record: PublicIPRecord) -> TimeInterval {
        record.lastAttemptFailed ? 1_800 : 300
    }

    /// Whether the next automatic lookup is due. A last one dated ahead of the clock holds nothing off.
    public static func isLookupDue(lastLookupAt: Date?, record: PublicIPRecord, now: Date) -> Bool {
        guard let lastLookupAt, !ClockPolicy.isAhead(lastLookupAt, of: now) else { return true }
        return now.timeIntervalSince(lastLookupAt) >= repeatInterval(after: record)
    }

    public static func display(
        enabled: Bool, isConnected: Bool, lookupPaused: Bool, record: PublicIPRecord, now: Date
    ) -> PublicIPDisplay {
        guard enabled else { return .disabled }
        if let address = record.address, !address.isEmpty {
            let fetchedAt = record.fetchedAt ?? record.lastAttemptAt ?? .distantPast
            // While lookups are paused nothing would notice a change, so the address never counts as current.
            let current = isConnected && !record.lastAttemptFailed && !lookupPaused
                && now.timeIntervalSince(fetchedAt) <= currentFor && !ClockPolicy.isAhead(fetchedAt, of: now)
            return current ? .fresh(address) : .cached(address, fetchedAt: fetchedAt)
        }
        guard isConnected else { return .waiting("Connect to look up the public address") }
        if record.lastAttemptFailed { return .unavailable }
        if lookupPaused { return .waiting("Paused to save power") }
        return .fetching
    }
}
