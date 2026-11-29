import Foundation

public enum NodexThermalState: Equatable, Sendable {
    case nominal
    case fair
    case serious
    case critical
}

public enum MonitorFeature: Hashable, Sendable {
    case overview
    case services
    case alerts
    case dockerList
    case dockerStats
    case publicIP
    case networkStreaming
}

public struct PollingPolicyInput: Equatable, Sendable {
    public var serverPollIntervalSeconds: Int
    public var minimumInterval: TimeInterval
    public var lastPingLatency: TimeInterval?
    public var thermalState: NodexThermalState
    public var lowPowerMode: Bool
    public var sceneActive: Bool
    public var visibleFeature: MonitorFeature?
    public var alertExpanded: Bool

    public init(
        serverPollIntervalSeconds: Int,
        minimumInterval: TimeInterval = 2,
        lastPingLatency: TimeInterval? = nil,
        thermalState: NodexThermalState = .nominal,
        lowPowerMode: Bool = false,
        sceneActive: Bool = true,
        visibleFeature: MonitorFeature? = nil,
        alertExpanded: Bool = false
    ) {
        self.serverPollIntervalSeconds = serverPollIntervalSeconds
        self.minimumInterval = minimumInterval
        self.lastPingLatency = lastPingLatency
        self.thermalState = thermalState
        self.lowPowerMode = lowPowerMode
        self.sceneActive = sceneActive
        self.visibleFeature = visibleFeature
        self.alertExpanded = alertExpanded
    }
}

public enum PollingCadencePolicy {
    public static func coreInterval(_ input: PollingPolicyInput) -> TimeInterval {
        var base = max(input.minimumInterval, TimeInterval(input.serverPollIntervalSeconds))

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

    public static func featureInterval(_ feature: MonitorFeature, input: PollingPolicyInput) -> TimeInterval? {
        let core = coreInterval(input)
        switch feature {
        case .overview:
            return core
        case .services:
            return input.sceneActive ? max(10, core * 4) : max(60, core * 4)
        case .alerts:
            return input.sceneActive
                ? (input.alertExpanded ? max(10, core * 4) : max(30, core * 8))
                : max(120, core * 8)
        case .dockerList:
            return input.sceneActive ? max(15, core * 5) : nil
        case .dockerStats:
            return input.visibleFeature == .dockerStats || input.visibleFeature == .dockerList
                ? max(3, core * 1.5)
                : nil
        case .publicIP:
            return input.sceneActive ? max(300, core * 60) : nil
        case .networkStreaming:
            return input.sceneActive && input.visibleFeature == .networkStreaming ? 1 : nil
        }
    }
}
