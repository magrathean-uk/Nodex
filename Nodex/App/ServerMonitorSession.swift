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
    /// Feature polls a mounted screen asked for (onAppear) and has not given up (onDisappear).
    /// Cancelling their tasks on background, reconnect, retry or a server switch keeps these, so
    /// startPolling() can restart them: TabView keeps a tab mounted and does not run its onAppear
    /// again (#16).
    private(set) var requestedFeatures: Set<ServerMonitorFeature> = []
    /// The server whose host key was rejected or changed. No automatic connect or reconnect may
    /// reach it, and so open another trust prompt or mismatch alert, until the user connects (#8).
    private(set) var hostKeyHoldServerID: UUID?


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

    func requestFeature(_ feature: ServerMonitorFeature) {
        requestedFeatures.insert(feature)
    }

    func withdrawFeature(_ feature: ServerMonitorFeature) {
        requestedFeatures.remove(feature)
    }

    func holdForHostKey(serverID: UUID) {
        hostKeyHoldServerID = serverID
    }

    func releaseHostKeyHold() {
        hostKeyHoldServerID = nil
    }

    func allowsAutomaticConnection(to serverID: UUID) -> Bool {
        hostKeyHoldServerID != serverID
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
