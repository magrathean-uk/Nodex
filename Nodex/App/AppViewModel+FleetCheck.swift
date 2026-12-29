//
//  AppViewModel+FleetCheck.swift
//  Nodex
//
//  One short reading of each saved server the app is not connected to, for the Fleet Board on Overview. It signs in
//  the way a background check does (`signInAndRead`): a connection of its own that closes afterwards, the user's own
//  rights, the host-key check before any credential, and no question to the user. It also shares that check's memory
//  of refused sign-ins, so neither offers again what the other saw refused. Polling stays with the selected server.
//

import Foundation
import NodexCore

extension AppViewModel {
    /// Reads CPU, memory and root disk once from every saved server except the selected one, a few at a time. When
    /// the app opens it follows Auto-connect; a refresh by the user (`userAsked`) always runs. The run belongs to
    /// the view model, so it goes on when the user leaves Overview.
    func refreshFleetReadings(userAsked: Bool = false) {
        guard !isDemoMode, !serversLoadFailed else { return }
        let now = Date()
        let problems = BackgroundAlertStore.loadState().signInProblems
        var candidates: [UUID: HostConfig] = [:]
        var order: [UUID] = []
        for server in servers where server.id != selectedServerID {
            if let reason = standingFailure(of: server, problems: problems) {
                fleetCheck.recordFailure(
                    reason, from: server.id, at: now,
                    lastSampleAt: metricsStore.latestReadings[server.id]?.lastSampleAt)
            } else {
                candidates[server.id] = server
                order.append(server.id)
            }
        }
        // `connectionIssue` reads the Keychain, so it is asked only about a server that is due.
        guard userAsked || autoConnect,
            fleetCheck.request(
                order, at: now, userAsked: userAsked,
                isReadable: { id in candidates[id].map { connectionIssue(for: $0) == nil } ?? false })
        else { return }
        fleetCheckTask = Task { [previous = fleetCheckTask] in
            // One that was cancelled a moment ago may still be handing in its results.
            await previous?.value
            await runFleetCheck()
        }
    }

    /// The app left the foreground, App Lock covers it or demo mode began: nobody else is contacted and the
    /// connections under way are closed.
    func cancelFleetCheck() {
        fleetCheckTask?.cancel()
        fleetCheck.stop()
    }

    /// Reset App: what a run still brings is dropped as well.
    func resetFleetCheck() {
        cancelFleetCheck()
        fleetCheck = FleetCheckTracker()
    }

    private func runFleetCheck() async {
        let client = sshClient
        await withTaskGroup(of: (FleetCheckTracker.Turn, HostConfig, BackgroundServerReading).self) { group in
            while true {
                while !Task.isCancelled, let (turn, host) = nextFleetTurn() {
                    group.addTask {
                        let reading = await AppViewModel.signInAndRead(
                            host, rules: FleetCheckTracker.readings, limit: FleetCheckTracker.timeLimit, client: client)
                        return (turn, host, reading)
                    }
                }
                // Also after a cancellation: how a sign-in went that had begun must not be lost.
                guard let (turn, host, reading) = await group.next() else { break }
                if fleetCheck.finish(turn) {
                    applyFleetReading(reading, of: host, wasCutShort: Task.isCancelled)
                }
            }
        }
        // After a cancellation the tracker may belong to the next run already.
        if !Task.isCancelled { fleetCheck.stop() }
    }

    /// The next server, as it is saved now. It is looked at again here, because it may have waited for a while.
    private func nextFleetTurn() -> (FleetCheckTracker.Turn, HostConfig)? {
        let problems = BackgroundAlertStore.loadState().signInProblems
        var host: HostConfig?
        let turn = fleetCheck.nextTurn(at: Date()) { id, userAsked in
            guard userAsked || autoConnect, !isDemoMode, id != selectedServerID,
                let server = servers.first(where: { $0.id == id }), connectionIssue(for: server) == nil,
                standingFailure(of: server, problems: problems) == nil
            else { return false }
            host = server
            return true
        }
        guard let turn, let host else { return nil }
        return (turn, host)
    }

    /// Why the server is not asked until the user connects or changes its address or credential: a refusal that an
    /// automatic check met, also before the last launch, or the app's own hold.
    private func standingFailure(
        of server: HostConfig, problems: [UUID: BackgroundSignInProblem]
    ) -> FleetCheckFailure? {
        if let outcome = problems[server.id]?.standingOutcome(for: Self.signInMarker(for: server)) {
            return FleetCheckFailure(outcome)
        }
        guard let refusal = sshClient.heldRefusal(for: server.id) else { return nil }
        if case .hostKeyStoreFailed = refusal.hostKeyError { return .hostKeyNotChecked }
        return FleetCheckFailure(refusal.signInOutcome)
    }

    private func applyFleetReading(_ reading: BackgroundServerReading, of host: HostConfig, wasCutShort: Bool) {
        // Edited or deleted meanwhile: the result is for settings of before.
        guard isUnchanged(host) else { return }
        // Opened meanwhile: the user's own connection shows how the server is. Until it is there a refused credential
        // counts, because that connection would only offer it again.
        guard host.id != selectedServerID || (reading.signIn == .credentialRejected && connectionState != .connected)
        else { return }
        let signIn = applySignIn(reading, to: host)
        let now = Date()
        // An answer without a single reading is no reading of the server.
        if let facts = reading.onHostFacts,
            facts.cpuUsage != nil || facts.memoryUsage != nil || facts.diskUsage != nil {
            fleetCheck.recordAnswer(from: host.id)
            metricsStore.recordLatestReading(
                serverId: host.id, cpu: facts.cpuUsage, memory: facts.memoryUsage, disk: facts.diskUsage,
                diskObservedAt: facts.diskUsage == nil ? nil : now, timestamp: now)
            return
        }
        let reason = FleetCheckFailure(signIn)
        // The app itself ended the attempt, so the server did not fail to answer.
        guard !(wasCutShort && reason == .noAnswer) else { return }
        fleetCheck.recordFailure(
            reason, from: host.id, at: now, lastSampleAt: metricsStore.latestReadings[host.id]?.lastSampleAt)
    }
}
