import Foundation

public enum NodexThermalState: Equatable, Sendable {
    case nominal
    case fair
    case serious
    case critical
}

public struct PollingPolicyInput: Equatable, Sendable {
    public var serverPollIntervalSeconds: Int
    public var minimumInterval: TimeInterval
    public var lastPingLatency: TimeInterval?
    public var thermalState: NodexThermalState
    public var lowPowerMode: Bool
    public var sceneActive: Bool

    public init(
        serverPollIntervalSeconds: Int,
        minimumInterval: TimeInterval = 2,
        lastPingLatency: TimeInterval? = nil,
        thermalState: NodexThermalState = .nominal,
        lowPowerMode: Bool = false,
        sceneActive: Bool = true
    ) {
        self.serverPollIntervalSeconds = serverPollIntervalSeconds
        self.minimumInterval = minimumInterval
        self.lastPingLatency = lastPingLatency
        self.thermalState = thermalState
        self.lowPowerMode = lowPowerMode
        self.sceneActive = sceneActive
    }
}

/// Every interval at which the open app reads a server.
public enum PollingCadencePolicy {
    /// Saving power stretches an interval to this at most. A longer one that the user chose stays as it is.
    public static let longestStretchedInterval: TimeInterval = 120

    /// Shown with the setting, because the app then reads less often than the number says.
    public static let settingExplanation =
        "Nodex reads less often in Low Power Mode, on a hot device and over a slow connection."

    public static func coreInterval(_ input: PollingPolicyInput) -> TimeInterval {
        var base = stretched(max(input.minimumInterval, TimeInterval(input.serverPollIntervalSeconds)), input)

        switch input.thermalState {
        case .critical:
            base = max(base, 10)
        case .serious:
            base = max(base, 6)
        case .fair, .nominal:
            break
        }

        if input.lowPowerMode {
            base = max(base, 5)
        }
        if !input.sceneActive {
            base = max(base, 30)
        }

        if let latency = input.lastPingLatency, latency > 0.4 {
            let factor: TimeInterval = latency > 1.0 ? 2.0 : 1.5
            // The backoff is capped, but never shortens the user's own interval.
            base = max(base, min(base * factor, input.sceneActive ? 12 : 60))
        }
        return base
    }

    /// The services list, and the detail of an open service.
    public static func servicesInterval(_ input: PollingPolicyInput) -> TimeInterval {
        stretched(max(30, TimeInterval(input.serverPollIntervalSeconds)), input)
    }

    /// The journal behind the alerts, which reads the services list as well.
    public static func alertsInterval(_ input: PollingPolicyInput) -> TimeInterval {
        stretched(max(60, TimeInterval(input.serverPollIntervalSeconds) * 2), input)
    }

    /// The container list with its statistics. It follows the core interval, which is stretched already.
    public static func containersInterval(_ input: PollingPolicyInput) -> TimeInterval {
        max(10, coreInterval(input) * 2)
    }

    /// Low Power Mode or a hot device doubles an interval, and critical heat triples it.
    private static func stretched(_ interval: TimeInterval, _ input: PollingPolicyInput) -> TimeInterval {
        let factor: Double
        switch input.thermalState {
        case .critical:
            factor = 3
        case .serious:
            factor = 2
        case .fair, .nominal:
            factor = input.lowPowerMode ? 2 : 1
        }
        return max(interval, min(interval * factor, longestStretchedInterval))
    }
}
