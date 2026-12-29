//
//  AppViewModel+Connection.swift
//  Nodex
//

import Foundation
import NodexCore
import SwiftData
import SwiftUI
import os

private let logger = Logger.connection

extension AppViewModel {

    // MARK: - Connection Management

    /// The simulated server has no credentials and needs none.
    var canConnectSelectedServer: Bool {
        (isDemoMode && selectedServerID == Self.demoServerConfig.id) || connectionIssue(for: hostConfig) == nil
    }

    func connectionIssue(for config: HostConfig) -> String? {
        let normalizedHost = ServerInputNormalizer.host(config.hostname)
        if normalizedHost.isEmpty {
            return "Server host is missing. Update it in Settings."
        }

        let normalizedUsername = ServerInputNormalizer.username(config.username)
        if normalizedUsername.isEmpty {
            return "Server username is missing. Update it in Settings."
        }

        let normalizedPort = ServerInputNormalizer.clampedPort(config.port)
        if normalizedPort != config.port {
            return "Server port is invalid. Update it in Settings."
        }

        switch config.authMethod {
        case .none:
            return "Add credentials in Settings before connecting."
        case .password(let keychainID), .keyData(let keychainID):
            let secretID = keychainID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard AppCredentialStore.live.hasSecret(id: secretID) else {
                return "Saved credentials are missing. Re-enter them in Settings."
            }
        case .keyFile(let path):
            let keyPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
            if keyPath.isEmpty {
                return "SSH key reference is missing. Re-import it in Settings."
            }
            // Earlier versions saved the path from an imported ssh_config, which names a file on a computer.
            if !FileManager.default.fileExists(atPath: keyPath) {
                return "The SSH key file is not on this device. Add the key in Settings."
            }
        }

        return nil
    }

    /// `releasingHoldFor` is set only by the user's Connect or Retry, to the server it was tapped for (its
    /// handshake is the trust flow): besides an edit of its address the one thing that releases a host-key
    /// hold, and only that server's; once another server is selected it does nothing (D36). Automatic callers (Auto-connect, the
    /// reconnect after an edit, Shortcuts) never release: for a held server they keep the message on screen
    /// and contact nothing, checked here when they run, not when they were queued (D35).
    func connect(assumeConnected: Bool = false, preservePrefetch: Bool = false, releasingHoldFor tapped: UUID? = nil)
        async
    {
        let target = hostConfig
        if let tapped {
            guard tapped == target.id else { return }
            sshClient.release(target.id)
            HostKeyPromptCenter.shared.releasePresentation(for: target.id, host: target.hostname, port: target.port)
        } else if let refusal = sshClient.heldRefusal(for: target.id) {
            connectionState = .error(message: displayErrorMessage(refusal))
            return
        }
        backgroundDisconnectTask?.cancel()
        backgroundDisconnectTask = nil
        isManuallyDisconnected = false
        journalUseRoot = target.journalUseRoot
        if pollTask != nil {
            if connectionState == .connected {
                return
            }
            cancelAllTasks()
        }
        let attemptToken = beginConnectionAttempt()
        connectAttemptInFlight = (attemptToken, target.id)
        defer { if connectAttemptInFlight?.token == attemptToken { connectAttemptInFlight = nil } }
        await waitForPendingDisconnectTeardown()
        guard ownsConnectionAttempt(attemptToken, target: target) else { return }
        if connectionState != .connected {
            await sshClient.disconnect(server: target)
        }
        guard ownsConnectionAttempt(attemptToken, target: target) else { return }

        if isDemoMode {
            connectionState = .connected
            startPolling()
            return
        }

        if let issue = connectionIssue(for: target) {
            resetConnectionState(preservingPrefetch: preservePrefetch)
            connectionState = .error(message: issue)
            return
        }

        resetConnectionState(preservingPrefetch: preservePrefetch)
        servicesError = nil
        connectionState = assumeConnected ? .connected : .connecting

        let primeResult = await primeConnection(for: target)
        guard ownsConnectionAttempt(attemptToken, target: target) else { return }

        switch primeResult {
        case .success:
            connectionState = .connected
            backgroundSignInWorked(for: target.id)
            if !assumeConnected {
                hasConnectedOnce = true
            }
            seedServicesIfNeeded(for: target)
            seedPublicIPIfNeeded(for: target)
            startPolling()
            startHeartbeat()
            Task { await self.sshClient.prewarmChannels(for: target) }
            detectDistroOnce()
        case .failure(let error):
            let reason = displayErrorMessage(error)
            connectionState = .error(message: reason)
            if stopForHostKeyFailure(error, serverID: target.id) { return }
            if !isManuallyDisconnected {
                if let sshError = error as? SSHError {
                    switch sshError {
                    case .authenticationFailed, .hostKeyMismatch, .hostKeyNotTrusted:
                        break
                    default:
                        await reconnectWithBackoff(after: reason)
                    }
                } else {
                    await reconnectWithBackoff(after: reason)
                }
            }
        }
    }

    /// Auto-connect, at launch and on return to the app: a handshake that is already under way goes on, because
    /// starting again would throw its progress away. Only the user's Connect and Retry do that.
    func connectAutomatically(preservePrefetch: Bool = false) async {
        guard !isHandshakeUnderWay else {
            // Should it fail, the next attempt follows soon and not after the long wait of an earlier outage.
            reconnectAttempt = 0
            return
        }
        await connect(preservePrefetch: preservePrefetch)
    }

    /// connect() or a reconnect attempt is dialling the selected server now.
    private var isHandshakeUnderWay: Bool {
        hasCurrentConnectAttempt || (reconnectTask != nil && connectionState == .connecting)
    }

    /// The selected server has an open session, or one is being opened, also again after a failure.
    var hasSessionWork: Bool {
        connectionState == .connected || hasCurrentConnectAttempt || reconnectTask != nil || pollTask != nil
    }

    /// The last reading failed and the poll loop goes on with the same session. The state then shows the error, or
    /// "connecting" before the first reading, although nothing is connecting.
    var isPollingAfterAFailure: Bool {
        pollTask != nil && connectionState != .connected && !hasCurrentConnectAttempt && reconnectTask == nil
    }

    /// Going to the background stopped that loop, and nothing has ended or replaced the session since.
    var isPollingPaused: Bool {
        resumesPollingOnReturn && !hasSessionWork && connectionState != .disconnected
    }

    private var hasCurrentConnectAttempt: Bool {
        guard let attempt = connectAttemptInFlight else { return false }
        return attempt.token == connectionAttemptToken && attempt.serverID == selectedServerID
    }

    /// `previous` is the server as it was before an edit: its connection is the one to close, because the pool
    /// knows a connection by host, port and user.
    func disconnect(markManual: Bool = true, preservePrefetch: Bool = false, closing previous: HostConfig? = nil) {
        let target = previous ?? hostConfig
        isManuallyDisconnected = markManual
        backgroundDisconnectTask?.cancel()
        backgroundDisconnectTask = nil
        BackgroundSessionKeeper.shared.end()
        cancelAllTasks()
        runningActions.connectionEnded(on: target.id)
        if !preservePrefetch {
            resetLiveData()
        }
        resetConnectionState(preservingPrefetch: preservePrefetch)
        connectionState = .disconnected

        scheduleDisconnectTeardown(for: target)
    }

    /// The user's Retry button, for the server it was tapped for; nothing once another is selected (D36).
    func retryConnection(serverID: UUID) async {
        guard serverID == hostConfig.id else { return }
        cancelAllTasks()
        await connect(releasingHoldFor: serverID)
    }

    /// Retry on the first-connection screen. A connected server is asked for a reading now, or its running poll
    /// is awaited: a new attempt would only discard the reading that is on its way.
    func retryInitialSync(serverID: UUID) async {
        guard serverID == hostConfig.id else { return }
        if connectionState == .connected, pollTask != nil {
            await refreshMetricsNow()
        } else {
            await connect(releasingHoldFor: serverID)
        }
    }

    /// Whether to offer Retry now (D37): the selected server shows an error and no connect attempt for it
    /// is running. Derived from current state, never from a change of the error, so a switch to a server
    /// with an identical message, or an attempt that ends where it started, still offers it.
    var offersConnectionRetry: Bool {
        guard case .error = connectionState else { return false }
        return !hasCurrentConnectAttempt
    }

    /// Onboarding's Test Connection, an explicit user action (D37): the host it tests may show a trust
    /// prompt or mismatch alert again, even while a saved server for that host is held (that server's
    /// gate hold stays). Automatic paths never call this.
    func allowHostKeyPromptForUserTest(of config: HostConfig) {
        HostKeyPromptCenter.shared.releasePresentation(for: config.id, host: config.hostname, port: config.port)
    }

    /// A deleted server's host-key holds go with it (D37): the gate's, and the presenter's for its host,
    /// so a server added later for the same host and port shows its first trust prompt. Only deletion
    /// calls this, also that of an address: an edit of the host or port drops the old one.
    func releaseHostKeyHolds(ofDeleted server: HostConfig) {
        sshClient.release(server.id)
        HostKeyPromptCenter.shared.releasePresentation(for: server.id, host: server.hostname, port: server.port)
    }

    /// Whether a result fetched for `serverID` may be applied now, on the main actor (D36): its task was
    /// not cancelled, the server is still selected and not held. Every site that sets Connected or
    /// publishes fetched data checks this as it applies, so a held server's late result, whatever got
    /// past the gate, is dropped and the host-key message (and its Retry) stays.
    func mayApplyResult(for serverID: UUID) -> Bool {
        !Task.isCancelled && selectedServerID == serverID && !sshClient.isHeld(serverID)
    }

    /// A Shortcuts or App Intents route (RootTabView): switch to its server or connect the selected one,
    /// then refresh once connected. Automatic: it never releases a host-key hold and connects at most
    /// once, so a run against a held server shows the host-key message and contacts nothing (D35).
    /// A route to a server that is missing or could not be selected does nothing here: RootTabView says why.
    func performIntentRoute(serverID: UUID?, shouldConnect: Bool, shouldRefresh: Bool, scope: RefreshScope)
        async
    {
        if let serverID, serverID != selectedServerID {
            guard servers.contains(where: { $0.id == serverID }) else { return }
            await switchServerAndReconnect(serverID)
            guard selectedServerID == serverID else { return }
        } else if shouldConnect, connectionState != .connected, canConnectSelectedServer {
            await connect()
        }
        if shouldConnect {
            // Auto-connect, or a return to the app, can replace this route's attempt with one of its own. What the
            // route opens needs the connection, so it waits for whichever attempt runs last.
            while hasCurrentConnectAttempt, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        guard shouldRefresh, !Task.isCancelled, selectedServerID != nil, connectionState == .connected else { return }
        // Another server was selected while the one the route names connected: the refresh was not meant for it.
        guard serverID == nil || serverID == selectedServerID else { return }
        await refreshNow(scope: scope)
    }

    func resetConnectionState(preservingPrefetch: Bool = false) {
        consecutiveFailures = 0
        reconnectAttempt = 0
        isReconnecting = false
        reconnectDeadline = nil
        // Measured on the connection that ends here, perhaps on another network.
        lastPingLatency = nil
        if !preservingPrefetch {
            hasConnectedOnce = false
            previousCPUSummary = nil
            pollingService.reset()
            lastFastPollDate = nil
            capabilities = nil
            capabilitiesReady = false
            capabilityDetectionError = nil
            // Temperatures survive a poll that reports none, so a new endpoint must not inherit the old one's.
            temperatures = SystemTemperatures()
        }
    }

    func primeConnection(for config: HostConfig) async -> Result<Void, Error> {
        do {
            _ = try await sshClient.executeDirect(on: config, rawCommand: "echo ok", timeout: 12)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    func seedServicesIfNeeded(for config: HostConfig) {
        guard services.isEmpty, servicesSeedTask == nil else { return }
        let token = UUID()
        servicesSeedTaskToken = token
        let request = servicesListingOrder.begin()
        servicesSeedTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.servicesSeedTaskToken == token {
                    self.servicesSeedTask = nil
                }
            }
            do {
                let result = try await self.monitoringService.fetchServicesDirect(host: config)
                await MainActor.run {
                    guard self.mayApplyResult(for: config.id),
                        self.servicesListingOrder.accepts(request, isListing: true)
                    else { return }
                    self.services = result
                    self.hasServiceListing = true
                    self.servicesError = nil
                    self.lastServicesUpdated = Date()
                    self.lastServicesListed = self.lastServicesUpdated
                }
            } catch {
                await MainActor.run {
                    guard self.mayApplyResult(for: config.id),
                        self.servicesListingOrder.accepts(request, isListing: false)
                    else { return }
                    self.servicesError = error.localizedDescription
                    self.hasServiceListing = false
                    self.lastServicesUpdated = Date()
                }
            }
        }
    }

    func seedPublicIPIfNeeded(for config: HostConfig) {
        guard pollingService.lastPublicIPUpdated == nil, publicIPTask == nil else { return }
        guard config.publicIPEnabled else {
            clearPublicIP()
            return
        }
        lookUpPublicIP(for: config)
    }

    /// Asks the server for its public address, or returns the lookup that already runs: one at a time, so the outside
    /// service is asked once and an older answer or failure never follows a newer one. A server switch, a disconnect
    /// and the background end a lookup through `cancelAllTasks`, so the running one belongs to the server on show.
    @discardableResult
    func lookUpPublicIP(for config: HostConfig) -> Task<Void, Never> {
        if let publicIPTask { return publicIPTask }
        let token = UUID()
        publicIPTaskToken = token
        let lookup = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.publicIPTaskToken == token {
                    self.publicIPTask = nil
                }
            }
            let ip: String?
            do {
                ip = try await self.monitoringService.fetchPublicIPDirect(host: config)
            } catch {
                logger.info("Public IP fetch unavailable: \(error.localizedDescription)")
                ip = nil
            }
            guard self.mayApplyResult(for: config.id) else { return }
            self.recordPublicIPResult(ip, at: Date())
        }
        publicIPTask = lookup
        return lookup
    }

    /// Waits until the lookup ends or the caller is cancelled. A refresh that is given up must not hold back the next
    /// one until the lookup answers, and the lookup goes on for whoever else waits.
    func waitForPublicIP(_ lookup: Task<Void, Never>) async {
        let ended = AsyncStream<Void> { continuation in
            Task {
                await lookup.value
                continuation.finish()
            }
        }
        for await _ in ended {}
    }

    func cancelAllTasks() {
        connectionAttemptToken = UUID()
        pollTask?.cancel()
        pollTask = nil
        pollTaskToken = UUID()
        inFlightPollOnceTask?.cancel()
        inFlightPollOnceTask = nil
        inFlightPollOnceToken = UUID()
        // The next connection asks for itself instead of joining a check that this teardown makes fail.
        capabilitiesCheck?.task.cancel()
        capabilitiesCheck = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        cancelReconnectAttempt()
        featurePollCoordinator.cancelAll()
        // The read runs in a task of its own. Left alone it would send its command again after a disconnect, and
        // sign in to the server the user has just left.
        alertsRead?.task.cancel()
        alertsRead = nil
        servicesSeedTask?.cancel()
        servicesSeedTask = nil
        servicesSeedTaskToken = UUID()
        publicIPTask?.cancel()
        publicIPTask = nil
        publicIPTaskToken = UUID()
        if networkStreamTask != nil {
            Task { await self.stopNetworkStreaming() }
        }
    }

    /// The one decision for a rejected or changed host key (#8), a trust store that failed, or a rejected
    /// credential (#18, D40):
    /// hold the server whose request failed
    /// (`serverID`), end every automatic attempt on it (poll loop, heartbeat, reconnect backoff, feature
    /// polls, seeds) and keep the message on screen. Until the user's Connect or Retry releases the
    /// hold, the gated client refuses the server, so nothing reaches the host to open another trust
    /// prompt or mismatch alert. A late error from a server the user has since left changes nothing on
    /// the selected one (D34). A refusal from the hold (HostKeyHoldRefusal) is not a new failure: it
    /// stops its caller and changes nothing else, so it never cancels the user's Retry (D35). Any other
    /// error changes nothing and returns false.
    @discardableResult
    func stopForHostKeyFailure(_ error: Error, serverID: UUID) -> Bool {
        if error is HostKeyHoldRefusal { return true }
        guard let sshError = error as? SSHError else { return false }
        switch sshError {
        case .hostKeyMismatch, .hostKeyNotTrusted, .hostKeyStoreFailed, .authenticationFailed:
            break
        default:
            return false
        }
        guard serverID == selectedServerID else { return true }
        sshClient.hold(serverID, after: sshError)
        switch sshError {
        case .authenticationFailed: break  // a credential hold: no host-key prompt or alert to hold
        default: HostKeyPromptCenter.shared.holdPresentation(for: serverID, host: hostConfig.hostname, port: hostConfig.port)
        }
        cancelAllTasks()
        connectionState = .error(message: displayErrorMessage(error))
        return true
    }

    /// Restarts the feature polls a mounted screen asked for (#16): their tasks end on background,
    /// reconnect, retry and server switch, and TabView does not run the screen's onAppear again.
    /// Starting a poll that already runs changes nothing.
    func resumeRequestedFeaturePolls() {
        guard isSceneActive, !featurePollCoordinator.isPaused else { return }
        let requested = monitorSession.requestedFeatures
        if requested.contains(.services) { startServicesPolling() }
        if requested.contains(.alerts) { startAlertsPolling() }
        if requested.contains(.docker) { startDockerPolling() }
        resumeNetworkStreaming()
    }

    /// A services read reached the server while the screens still showed an error. The metric polls ended when the
    /// reconnect began, so they start again here; a retry that is still waiting would close this connection.
    func recoverAfterServicesRead() {
        guard case .error = connectionState else { return }
        cancelReconnectAttempt()
        connectionState = .connected
        backgroundSignInWorked(for: hostConfig.id)
        if pollTask == nil {
            consecutiveFailures = 0
            reconnectAttempt = 0
            startPolling()
        }
        if heartbeatTask == nil { startHeartbeat() }
    }

    /// The distro probe runs once, after a connection succeeded: probing a host that just failed
    /// could open a second trust prompt or mismatch alert beside the reconnect (#8). A probe that failed
    /// clears the flag, so the next connection asks again.
    func detectDistroOnce() {
        guard !distroDetectionAttempted else { return }
        distroDetectionAttempted = true
        Task { await self.detectAndUpdateDistro() }
    }

    /// Capabilities (container runtime, tmux, sudo) describe the host they were probed on. When a
    /// commit points the server at another host, port or user, clear them on the row and, for the
    /// selected server, in memory, so the reconnect's first poll discovers them again (D32).
    func resetCapabilitiesIfTargetChanged(from previous: HostConfig, to server: HostConfig) {
        guard previous.hostname != server.hostname || previous.port != server.port
            || previous.username != server.username
        else { return }
        updateServerFields(server.id, [.capabilities(nil)])
        if server.id == selectedServerID {
            capabilities = nil
            capabilitiesReady = false
            capabilityDetectionError = nil
        }
    }

    // MARK: - Reconnection

    private func beginConnectionAttempt() -> UUID {
        cancelReconnectAttempt()
        let token = UUID()
        connectionAttemptToken = token
        return token
    }

    private func waitForPendingDisconnectTeardown() async {
        if let pendingDisconnectTeardownTask {
            await pendingDisconnectTeardownTask.value
        }
    }

    private func scheduleDisconnectTeardown(for target: HostConfig) {
        let previousTask = pendingDisconnectTeardownTask
        let token = UUID()
        pendingDisconnectTeardownToken = token
        pendingDisconnectTeardownTask = Task { [weak self, previousTask] in
            if let previousTask {
                await previousTask.value
            }
            guard let self else { return }

            await self.stopNetworkStreaming()
            await self.sshClient.disconnect(server: target)

            if self.pendingDisconnectTeardownToken == token {
                self.pendingDisconnectTeardownTask = nil
            }
        }
    }

    private func ownsConnectionAttempt(_ token: UUID, target: HostConfig) -> Bool {
        connectionAttemptToken == token && mayApplyResult(for: target.id)
    }

    private func cancelReconnectAttempt() {
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectTaskToken = UUID()
        isReconnecting = false
        reconnectDeadline = nil
        stopWatchingNetwork()
    }

    /// `reason` is the text of the failure that brought it here; the text of each later one replaces it.
    /// The waits grow to five minutes and never end while the app is open. A network that comes back ends the
    /// wait at once. Only a held host key or credential, missing credentials, the user or a server switch stop it.
    func reconnectWithBackoff(after reason: String) async {
        let serverID = hostConfig.id
        guard !isManuallyDisconnected, reconnectTask == nil,
            !sshClient.isHeld(serverID)
        else { return }

        if let issue = connectionIssue(for: hostConfig) {
            connectionState = .error(message: issue)
            return
        }

        isReconnecting = true
        let token = UUID()
        reconnectTaskToken = token
        reconnectTask = Task {
            var cause = reason
            defer {
                if reconnectTaskToken == token {
                    isReconnecting = false
                    reconnectDeadline = nil
                    reconnectTask = nil
                    stopWatchingNetwork()
                }
            }

            while mayRetry(serverID: serverID, token: token) {
                reconnectAttempt += 1
                let waitsLong = ReconnectPolicy.waitsLong(beforeAttempt: reconnectAttempt)
                let base = ReconnectPolicy.delay(beforeAttempt: reconnectAttempt)
                let delay = base + Double.random(in: -0.2...0.2) * base
                // During a long wait the screens offer Connect instead of a spinner.
                isReconnecting = !waitsLong
                if isReconnecting {
                    // The countdown shown is derived from this deadline, so it never drifts from the real wait.
                    reconnectDeadline = Date().addingTimeInterval(delay)
                }
                connectionState = .error(
                    message: ReconnectPolicy.message(
                        hasConnected: hasConnectedOnce, reason: cause, waitsLong: waitsLong))

                let networkReturned = await waitForRetry(delay)
                guard mayRetry(serverID: serverID, token: token) else { return }
                if networkReturned { reconnectAttempt = 0 }
                reconnectDeadline = nil
                // Nobody watches: the long waits are for an app that stays open.
                if waitsLong, !isSceneActive { continue }

                await waitForPendingDisconnectTeardown()
                guard mayRetry(serverID: serverID, token: token) else { return }

                // Each attempt uses the server as saved now, never a copy from before the wait:
                // a password re-entered meanwhile may live in the other Keychain slot (D30).
                let target = hostConfig
                if let issue = connectionIssue(for: target) {
                    connectionState = .error(message: issue)
                    return
                }
                connectionState = .connecting

                do {
                    await sshClient.disconnect(server: target)
                    // The teardown is an await too: a switch, disconnect or Retry meanwhile ends this
                    // retry before it opens a connection to the server it was for (D34).
                    guard mayRetry(serverID: serverID, token: token) else { return }
                    _ = try await sshClient.executeDirect(
                        on: target,
                        rawCommand: "echo ok",
                        timeout: 10
                    )
                    guard mayApplyResult(for: serverID), reconnectTaskToken == token else { return }
                    consecutiveFailures = 0
                    reconnectAttempt = 0
                    // The server may have restarted meanwhile; counters from before the gap say nothing about now.
                    previousCPUSummary = nil
                    lastPingLatency = nil
                    connectionState = .connected
                    backgroundSignInWorked(for: serverID)

                    seedServicesIfNeeded(for: target)
                    seedPublicIPIfNeeded(for: target)
                    if pollTask == nil {
                        startPolling()
                    }
                    startHeartbeat()
                    Task { await self.sshClient.prewarmChannels(for: target) }
                    detectDistroOnce()
                    return
                } catch {
                    guard mayRetry(serverID: serverID, token: token) else { return }
                    // A rejected key or credential ends the retries: each would meet it again (#8, #18).
                    if stopForHostKeyFailure(error, serverID: serverID) { return }
                    cause = displayErrorMessage(error)
                }
            }
        }
    }

    /// Whether the reconnect that started with `token` is still wanted.
    private func mayRetry(serverID: UUID, token: UUID) -> Bool {
        !Task.isCancelled && !isManuallyDisconnected && selectedServerID == serverID && reconnectTaskToken == token
    }
}
