import Foundation

struct ServerMonitorSessionSnapshot: Equatable, Sendable {
    let serverID: UUID?
    let activeFeatures: Set<ServerMonitorFeature>
    let featureSnapshots: [ServerMonitorFeature: FeaturePollSnapshot]
    let connectedAt: Date?
    let lastUpdated: Date?
    let lastServicesUpdated: Date?
}

@MainActor
@Observable
final class ServerMonitorSession {
    private(set) var serverID: UUID?
    private(set) var connectedAt: Date?
    private(set) var activeFeatures: Set<ServerMonitorFeature> = []

    func bind(to server: HostConfig) {
        if serverID != server.id {
            serverID = server.id
            connectedAt = nil
            activeFeatures.removeAll()
        }
    }

    func markConnected(at date: Date = .now) {
        if connectedAt == nil {
            connectedAt = date
        }
    }

    func markDisconnected() {
        connectedAt = nil
        activeFeatures.removeAll()
    }

    func setActiveFeatures(_ features: Set<ServerMonitorFeature>) {
        activeFeatures = features
    }

    func snapshot(
        featureSnapshots: [ServerMonitorFeature: FeaturePollSnapshot],
        lastUpdated: Date?,
        lastServicesUpdated: Date?
    ) -> ServerMonitorSessionSnapshot {
        ServerMonitorSessionSnapshot(
            serverID: serverID,
            activeFeatures: activeFeatures,
            featureSnapshots: featureSnapshots,
            connectedAt: connectedAt,
            lastUpdated: lastUpdated,
            lastServicesUpdated: lastServicesUpdated
        )
    }
}
