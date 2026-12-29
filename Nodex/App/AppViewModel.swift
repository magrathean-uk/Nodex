import Combine
import Foundation
import NodexCore
import SwiftData
import SwiftUI

@Observable @MainActor
final class AppViewModel {
    enum HapticEvent: Equatable {
        case selection
        case light
        case medium
        case heavy
        case success
        case warning
        case error
    }

    // MARK: - Services
    /// SSHClient behind the host-key hold: the one path to a server (HostKeyGatedSSHClient).
    let sshClient: HostKeyGatedSSHClient
    let monitoringService: MonitoringService
    let networkMonitor = NetworkMonitorService()
    let alertEngine = AlertEngine()
    let metricsStore = MetricsStore.shared
    let pollingService = PollingService()
    let featurePollCoordinator = FeaturePollCoordinator()
    let monitorSession = ServerMonitorSession()
    let serverStore = ServerPersistenceStore()
    var modelContext: ModelContext?

    // MARK: - State
    var connectionState: ConnectionState = .disconnected
    var servers: [HostConfig] = []
    var hasAnyServers: Bool { !servers.isEmpty }
    var selectedServerID: UUID? {
        // Selection reaches shortcuts whoever sets it; the gate drops a repeat (issue #63).
        didSet { if selectedServerID != oldValue { serverSelections += 1; updateSystemSurfaceCatalog() } }
    }
    /// Counts the changes of the selection: a screen that was hidden cannot tell A, B, A from no change.
    @ObservationIgnored private(set) var serverSelections = 0
    var overview: OverviewMetrics
    var network: [NetworkInterfaceSample] = []
    var services: [ServiceInfo] = []
    var alerts: [AlertItem] = []
    var actionTranscripts: [ActionTranscriptEntry] = []
    /// The service, container and power actions that wait for their outcome, also after their screen was closed.
    var runningActions = RunningActions()
    var lastUpdated: Date?
    var publicIP: String?
    /// When a services listing last finished, whether it worked or not (drives initial sync).
    var lastServicesUpdated: Date?
    /// When a services listing last succeeded. A failed refresh never moves this (#49).
    var lastServicesListed: Date?
    /// True only while `services` holds a successful listing for the connected server (cleared on a
    /// failed fetch and on reset); a foreground alert catch-up recovers service rules only then.
    var hasServiceListing = false
    var cpuHistory: [ChartSample] = []
    var servicesError: String?
    var autoConnect: Bool = true {
        didSet { saveAutoConnect() }
    }
    var capabilities: ServerCapabilities?
    var capabilitiesReady: Bool = false
    var capabilityDetectionError: String?
    /// The capability check running now (a first check, a retry or a refresh); others for its server join it.
    var capabilitiesCheck: (token: UUID, serverID: UUID, task: Task<Void, Never>)?
    var capabilitiesCheckInFlight: Bool { capabilitiesCheck != nil }
    var lastPingLatency: TimeInterval?
    var isReconnecting: Bool = false
    /// The short readings of the servers the app is not connected to (the Fleet Board).
    var fleetCheck = FleetCheckTracker()
    /// The one run of those readings, whichever screen asked for it.
    @ObservationIgnored var fleetCheckTask: Task<Void, Never>?
    /// When the next reconnect attempt starts; the retry countdown is derived from it.
    var reconnectDeadline: Date?
    var reconnectAttempt: Int = 0
    var temperatures: SystemTemperatures = SystemTemperatures()

    /// What the last journal check for the selected server really did (#33).
    var alertsCheck = AlertsCheckStatus()
    var alertsChecksInFlight = 0
    /// The journal read in progress, which a second request for the same server joins.
    struct AlertsRead {
        let id: UUID
        let serverID: UUID
        let useRoot: Bool
        let task: Task<FeaturePollCoordinator.PollResult, Never>
    }
    @ObservationIgnored var alertsRead: AlertsRead?
    var alertsPollOwners = PollOwnerSet()
    /// Screens that hold the services poll.
    var servicesPollOwners = PollOwnerSet()

    var dockerContainers: [DockerContainer] = []
    var dockerStats: [String: DockerContainerStats] = [:]
    /// The screens, one per window, that hold the containers poll and its statistics.
    var dockerPollOwners = PollOwnerSet()
    var dockerTabActive: Bool { !dockerPollOwners.isEmpty }
    var isRefreshingDocker: Bool = false
    var dockerRefreshToken = UUID()
    var dockerError: String? = nil
    /// True once a container list has been read for the selected server, so an empty list is not a first load.
    var dockerContainersLoaded = false
    /// When the list on screen was asked for: a failed refresh keeps the list, and an action is judged by it.
    var dockerListedAt: Date?
    /// Whether the list covers root's containers, which Podman keeps apart from the login user's.
    var dockerRootListing: ContainerRootListing = .sharedDaemon
    /// When the retained `dockerStats` were read; shown dated if a later refresh fails.
    var dockerStatsUpdatedAt: Date?
    /// The last statistics read failed. The list can be fresh all the same.
    var dockerStatsError: String?
    /// The hash of the sudo password that the server refused, so polling does not send it again and lock the account.
    var dockerRefusedSudoPassword: Int?
    /// Sudo worked for the containers on this connection without a password, so there is none to keep.
    var dockerSudoNeedsNoPassword = false

    var journalUseRoot: Bool = false
    /// Raised when saved credentials change, so that the views ask the Keychain again.
    var savedCredentialsRevision = 0
    /// What the Keychain said about each saved sudo password, so that not every view update reads it.
    @ObservationIgnored var sudoPasswordPresence: [String: SecureItemPresence] = [:]
    /// The live stream was requested. Whether it is delivering is `lastNetworkFrameAt`, never this flag alone.
    var isNetworkStreaming: Bool = false
    /// The server the user switched the live stream on for. It outlives an interruption of the stream.
    @ObservationIgnored var networkStreamServerID: UUID?
    /// When the live stream last delivered a valid frame; nil until the first one.
    var lastNetworkFrameAt: Date?
    /// When the live stream was switched on, so a start that brings nothing is told from a slow one.
    var networkStreamRequestedAt: Date?
    /// The screens that show the live stream: the Network list and an interface's detail, in each window.
    @ObservationIgnored var networkStreamScreens = PollOwnerSet()
    /// The last public address lookups: the cached address, its age, and whether the newest attempt failed.
    var publicIPRecord = PublicIPRecord()
    var hapticTrigger: Int = 0
    var hapticEvent: HapticEvent = .selection

    struct OnboardingPrefetch {
        let overview: OverviewMetrics
        let network: [NetworkInterfaceSample]
        let cpuSummary: CPUSummary
        let temperatures: SystemTemperatures
        let publicIP: String?
        let capabilities: ServerCapabilities?
        let netDevRaw: String?
        /// When the poll behind these values started, as for `lastFastPollDate`.
        let timestamp: Date
    }

    struct AlertsAggregationResult: Sendable {
        let history: [String: AlertItem]
        let alerts: [AlertItem]
    }

    struct SettingsToolRoute: Equatable, Hashable, Identifiable, Sendable {
        /// The server the route was armed for; the tool opens only while that server is selected (issue #35).
        var serverID: UUID
        var identifier: String
        var autoRun: Bool
        var includeDocker: Bool
        /// One per Shortcut run, so the same Shortcut run again is a new route and not an equal one.
        let id = UUID()
    }

    struct IntentRouteNotice: Equatable, Identifiable, Sendable {
        let id = UUID()
        var title: String
        var message: String
    }

    struct ServiceRoute: Equatable, Hashable, Identifiable, Sendable {
        /// The server the route was armed for; it is acted on only while that server is selected.
        var serverID: UUID
        var serviceID: String
        var actionIdentifier: String?

        var id: String {
            if let actionIdentifier, !actionIdentifier.isEmpty {
                return "\(serviceID)::\(actionIdentifier)"
            }
            return serviceID
        }
    }

    struct ContainerRoute: Equatable, Hashable, Identifiable, Sendable {
        /// The server the route was armed for; it is acted on only while that server is selected.
        var serverID: UUID
        var containerID: String
        var actionIdentifier: String?

        var id: String {
            if let actionIdentifier, !actionIdentifier.isEmpty {
                return "\(containerID)::\(actionIdentifier)"
            }
            return containerID
        }
    }

    // MARK: - Internal State
    var pollTask: Task<Void, Never>?
    var pollTaskToken = UUID()
    var inFlightPollOnceTask: Task<Void, Error>?
    var inFlightPollOnceToken = UUID()
    var heartbeatTask: Task<Void, Never>?
    var reconnectTask: Task<Void, Never>?
    var reconnectTaskToken = UUID()
    var networkReturnWatch: NetworkReturnWatch?
    var connectionAttemptToken = UUID()
    /// The connect attempt running now and its server: Retry is not offered for it meanwhile (D37).
    var connectAttemptInFlight: (token: UUID, serverID: UUID)?
    /// The latest tmux send; the next one awaits it so a send's text and Enter stay together (D61).
    var tmuxSendTail: Task<Void, Never>?
    /// Servers whose workspace got a text without Enter since: it may still be on the command line there.
    var tmuxInsertedServerIDs: Set<UUID> = []
    var servicesSeedTask: Task<Void, Never>?
    var servicesSeedTaskToken = UUID()
    /// The start-up listing and every refresh of the services take their turn here.
    @ObservationIgnored var servicesListingOrder = ListingOrder()
    var publicIPTask: Task<Void, Never>?
    var publicIPTaskToken = UUID()
    var networkStreamTask: Task<Void, Never>?
    var networkStreamToken = UUID()
    var pendingDisconnectTeardownTask: Task<Void, Never>?
    var pendingDisconnectTeardownToken = UUID()
    var backgroundDisconnectTask: Task<Void, Never>?
    /// The one catch-up of the background alerts that a return to the app started.
    @ObservationIgnored var alertCatchUpTask: Task<Void, Never>?
    var isSceneActive = true
    /// Going to the background ended a poll loop that went on after a failed reading.
    @ObservationIgnored var resumesPollingOnReturn = false
    /// The poll loop that a return started again (`pollTaskToken`), until the app is left.
    @ObservationIgnored var resumedPollLoop: UUID?

    var consecutiveFailures = 0
    /// The failed poll that `consecutiveFailures` counted last (`inFlightPollOnceToken`).
    @ObservationIgnored var countedFailedPoll: UUID?
    let maxConsecutiveFailures = 5
    let maxActionTranscriptEntries = 100
    /// The support bundles asked for since launch, which deletes the earlier ones.
    @ObservationIgnored var supportBundleRequests = 0
    let alertRetentionSeconds: TimeInterval = 72 * 60 * 60
    let userDefaultsServersKey = "com.nodex.servers"
    let userDefaultsAutoConnectKey = "com.nodex.autoconnect"
    let userDefaultsFavoriteServersKey = "com.nodex.favoriteServers"
    let userDefaultsAlertOverridesKey = "com.nodex.alertOverrides"
    let userDefaultsSavedLogSearchesKey = "com.nodex.savedLogSearches"
    nonisolated static let userDefaultsIntentRouteKey = "com.nodex.intentRoute"

    var isManuallyDisconnected = false
    var distroDetectionAttempted = false
    var favoriteServerIDs: Set<UUID> = []
    /// The last shortcut catalogue written, so a routine refresh that changes none of it writes nothing (issue #63).
    @ObservationIgnored var surfaceCatalogGate = PublishGate<SurfaceCatalogPayload>()
    /// The same for the services and containers last written for each server.
    @ObservationIgnored var serviceCatalogGates: [UUID: PublishGate<[NodexShortcutServiceCatalogEntry]>] = [:]
    @ObservationIgnored var containerCatalogGates: [UUID: PublishGate<[NodexShortcutContainerCatalogEntry]>] = [:]

    // Polling State Helpers
    var previousCPUSummary: CPUSummary?
    var lastFastPollDate: Date?
    var lastMetricPersistedAt: Date?
    var lastMetricPersistenceSnapshot: MetricPersistenceSnapshot?
    let minimumPollInterval: TimeInterval = 2.0
    var alertHistoryByServerID: [UUID: [String: AlertItem]] = [:]
    var alertOverridesByServerID: [UUID: [String: AlertLocalState]] = [:]
    var savedLogSearchesByServerID: [UUID: [SavedLogSearch]] = [:]
    var hasConnectedOnce = false
    /// The saved servers could not be read, so an empty `servers` does not mean there are none.
    var serversLoadFailed = false
    /// The last Reset App left rows it could not delete.
    var isResetIncomplete = false

    // MARK: - Demo Mode
    var isDemoMode: Bool = UserDefaults.standard.bool(forKey: "isDemoMode") {
        didSet { UserDefaults.standard.set(isDemoMode, forKey: "isDemoMode") }
    }
    
    static let demoServerConfig = HostConfig(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000000") ?? UUID(),
        displayName: "Demo Server",
        hostname: DemoServer.hostname,
        port: 22,
        username: "demo",
        authMethod: .none,
        sudoKeychainID: nil,
        pollIntervalSeconds: 2,
        alertLookbackMinutes: 60,
        publicIPEnabled: true,
        distro: .debian
    )

    // MARK: - Initialization

    init() {
        self.sshClient = HostKeyGatedSSHClient(base: SSHClient.shared)
        self.monitoringService = MonitoringService(sshClient: self.sshClient)
        self.overview = AppViewModel.makeEmptyOverview()
        loadAutoConnect()
        loadAlertOverrides()
        loadSavedLogSearches()
        // serverStore.load() will be called when setModelContext is called
        sshClient.onUserRejectedKey = { [weak self] serverID, error in self?.stopForHostKeyFailure(error, serverID: serverID) }
    }

    func triggerHaptic(_ event: HapticEvent) {
        hapticEvent = event
        hapticTrigger += 1
    }

    /// The selected server as saved now. Read-only: a change is saved by naming its fields
    /// (updateServerFields) or through the detail screen's commit.
    var hostConfig: HostConfig {
        guard let id = selectedServerID, let server = servers.first(where: { $0.id == id })
        else {
            return servers.first ?? AppViewModel.createDefaultServer()
        }
        return server
    }

    /// True if sudo commands can be attempted (either passwordless or password is saved or journal root already granted).
    /// The demo simulates every sudo action with success, so nothing is limited there.
    var hasSudoAccess: Bool {
        // Use self.journalUseRoot (the live @Observable property) not hostConfig.journalUseRoot
        // so the banner dismisses immediately when enableJournalRoot() is called.
        isDemoMode
            || SudoPasswordPolicy.hasAccess(
                passwordlessSudo: hostConfig.passwordlessSudo, savedPassword: savedSudoPasswordPresence(),
                journalUsesSudo: journalUseRoot)
    }

    /// What the capability check means for the Enhanced tools section, from confirmed facts only.
    var capabilityGuidance: CapabilityGuidance {
        let facts: CapabilityToolFacts?
        if isDemoMode {
            facts = CapabilityToolFacts(
                hasSystemctl: true, hasJournalctl: true, hasSudo: true, hasSensors: true,
                hasNvme: true, tmuxWorks: true)
        } else if capabilitiesReady, let caps = capabilities {
            facts = CapabilityToolFacts(
                hasSystemctl: caps.hasSystemctl, hasJournalctl: caps.hasJournalctl, hasSudo: caps.hasSudo,
                hasSensors: caps.hasSensors, hasNvme: caps.hasNvme, tmuxWorks: caps.tmuxWorks)
        } else {
            facts = nil
        }
        return CapabilityGuidancePolicy.guidance(
            facts: facts,
            isChecking: capabilitiesCheckInFlight,
            failure: capabilitiesReady ? nil : capabilityDetectionError,
            privilegedAccessConfigured: hasSudoAccess || hostConfig.username.lowercased() == "root",
            tmuxEnabled: hostConfig.tmuxEnabled)
    }

    /// Opens the selected server's settings, where its sudo option lives.
    func openSelectedServerSettings() {
        pendingServerDetailID = hostConfig.id
        shouldNavigateToSettings = true
    }

    /// False while capabilities are unknown: that is "still checking", never "no runtime".
    var dockerCapabilitiesKnown: Bool {
        isDemoMode || hostConfig.capabilities != nil
    }

    var hasDockerRuntime: Bool {
        isDemoMode || hostConfig.capabilities?.hasDocker == true
    }

    /// True when polling may start: detection found a runtime the app can read.
    var hasDockerAccess: Bool {
        ContainerScreenStatePolicy.canPoll(
            capabilitiesKnown: dockerCapabilitiesKnown, hasRuntime: hasDockerRuntime,
            // Polling is not gated on saved sudo access: the executor handles sudo as before.
            runtimeNeedsSudo: false,
            sudoAvailable: true)
    }

    func overviewFreshnessState(now: Date = .now) -> PollingFreshnessState {
        let age = lastUpdated.map { max(0, now.timeIntervalSince($0)) }
        return PollingLifecyclePolicy.freshnessState(
            lastUpdatedAge: age,
            expectedInterval: configuredPollInterval
        )
    }

    /// The connection as monitoring screens word it, apart from how old the readings are (#38).
    var monitoringConnectionKind: MonitoringConnectionKind {
        switch connectionState {
        case .connected: return .connected
        case .connecting: return .connecting
        case .disconnected: return .offline
        case .error(let message): return isReconnecting ? .reconnecting : .failed(message: message)
        }
    }

    /// The connection and reading age, with the selected server's name unless the title shows it.
    func monitoringSubtitle(now: Date = .now, namesServer: Bool = true) -> String {
        MonitoringContextPolicy.subtitle(
            serverName: namesServer ? hostConfig.displayName : nil,
            kind: monitoringConnectionKind,
            lastUpdatedAge: lastUpdated.map { max(0, now.timeIntervalSince($0)) },
            expectedInterval: configuredPollInterval
        )
    }

    /// A server-chooser title that tells duplicate display names apart.
    func chooserTitle(for server: HostConfig) -> String {
        MonitoringContextPolicy.chooserTitle(
            name: server.displayName, hostname: server.hostname, username: server.username, port: server.port,
            others: servers.filter { $0.id != server.id }.map {
                (name: $0.displayName, hostname: $0.hostname, username: $0.username, port: $0.port)
            })
    }

    func servicesFreshnessPresentation(now: Date = .now) -> PollingFreshnessPresentation {
        let age = lastServicesListed.map { max(0, now.timeIntervalSince($0)) }
        return ServicesListingPolicy.freshness(
            lastSuccessAge: age,
            input: pollingPolicyInput
        )
    }

    var shouldNavigateToSettings: Bool = false
    /// Open this server's detail when Settings appears (the sudo banner). Armed for the selected server only.
    var pendingServerDetailID: UUID?
    var pendingSettingsToolRoute: SettingsToolRoute?
    /// An explanation for a shortcut or notification open that could not run or whose alert is gone (issue #35).
    var intentRouteNotice: IntentRouteNotice?
    var pendingServiceRoute: ServiceRoute?
    var pendingContainerRoute: ContainerRoute?

}
