//
//  AppViewModel+FleetCheck.swift
//  Nodex
//
//  One short reading of each saved server the app is not connected to, for the Fleet Board on Overview. It uses the
//  same means as a background check: a connection of its own that closes afterwards, the user's own rights, the
//  host-key check before any credential, and no question to the user. Polling stays with the selected server.
//

import Foundation
import NodexCore

/// What one server's short reading brought.
private enum FleetReading: Sendable {
    case read(HealthFacts)
    case failed(FleetCheckFailure, SSHError?)
}

extension AppViewModel {
    /// Reads CPU, memory and root disk once from every saved server except the selected one, a few at a time. When
    /// the app opens it follows Auto-connect; a refresh by the user (`userAsked`) always runs.
    func refreshFleetReadings(userAsked: Bool = false) async {
        guard !isDemoMode, !serversLoadFailed, userAsked || autoConnect else { return }
        let refusals = BackgroundAlertStore.loadState().signInProblems
        var waiting = servers.filter { server in
            server.id != selectedServerID && connectionIssue(for: server) == nil && !sshClient.isHeld(server.id)
                // A credential or key refused in the background is not offered again until the user connects.
                && refusals[server.id]?.standingOutcome(for: Self.signInMarker(for: server)) == nil
        }[...]
        guard !waiting.isEmpty, fleetCheck.begin(at: Date(), userAsked: userAsked) else { return }
        defer { fleetCheck.finish(at: Date(), completed: !Task.isCancelled) }

        let client = sshClient
        await withTaskGroup(of: (HostConfig, FleetReading).self) { group in
            for host in waiting.prefix(FleetCheckTracker.parallelLimit) {
                group.addTask { (host, await AppViewModel.fleetReading(of: host, client: client)) }
            }
            waiting = waiting.dropFirst(FleetCheckTracker.parallelLimit)
            while let (host, reading) = await group.next() {
                guard !Task.isCancelled else { break }
                applyFleetReading(reading, of: host)
                if let next = waiting.popFirst() {
                    group.addTask { (next, await AppViewModel.fleetReading(of: next, client: client)) }
                }
            }
            group.cancelAll()
        }
    }

    private nonisolated static func fleetReading(
        of host: HostConfig, client: HostKeyGatedSSHClient
    ) async -> FleetReading {
        await result(within: FleetCheckTracker.timeLimit, of: { await client.fleetReading(of: host) })
            ?? .failed(.noAnswer, nil)
    }

    private func applyFleetReading(_ reading: FleetReading, of host: HostConfig) {
        // Edited, deleted or selected meanwhile: the result is for settings, or a connection, of before.
        guard host.id != selectedServerID, let current = servers.first(where: { $0.id == host.id }),
            current.hostname == host.hostname, current.port == host.port, current.username == host.username,
            current.authMethod == host.authMethod
        else { return }
        let now = Date()
        switch reading {
        case .read(let facts):
            fleetCheck.recordAnswer(from: host.id)
            metricsStore.recordLatestReading(
                serverId: host.id, cpu: facts.cpuUsage, memory: facts.memoryUsage, disk: facts.diskUsage,
                diskObservedAt: facts.diskUsage == nil ? nil : now, timestamp: now)
        case .failed(let reason, let error):
            fleetCheck.recordFailure(reason, from: host.id, at: now)
            // A refusal holds the server for every automatic caller, so the same credential is not offered twice.
            // At a private address the key can belong to another device on another network, so that is asked again.
            let holds = reason == .signInRejected
                || (reason == .hostKeyChanged && BackgroundSignInRule.pausesAfterHostKeyChange(host: host.hostname))
            if holds, let error { sshClient.hold(host.id, after: error) }
        }
    }
}

private extension HostKeyGatedSSHClient {
    func fleetReading(of host: HostConfig) async -> FleetReading {
        do {
            guard let plan = try BackgroundHostFactsPolicy.plan(
                for: FleetCheckTracker.readings, containerRuntime: nil), plan.privilege == .user
            else { return .failed(.noAnswer, nil) }
            let command = try BackgroundHostFactsPolicy.execCommand(for: plan)
            let raw = try await HostKeyTrustMode.$mayPrompt.withValue(false) {
                try await gated(host) {
                    try await base.executeOnPrivateConnection(on: host, rawCommand: command, timeout: 10, maxRetries: 0)
                }
            }
            let facts = BackgroundHostFactsPolicy.parse(raw).facts
            // An answer without a single reading is no reading of the server.
            guard facts.cpuUsage != nil || facts.memoryUsage != nil || facts.diskUsage != nil else {
                return .failed(.noAnswer, nil)
            }
            return .read(facts)
        } catch let error as SSHError {
            switch error {
            case .authenticationFailed: return .failed(.signInRejected, error)
            case .hostKeyMismatch: return .failed(.hostKeyChanged, error)
            case .hostKeyNotTrusted: return .failed(.hostKeyNotTrusted, error)
            default: return .failed(.noAnswer, error)
            }
        } catch {
            return .failed(.noAnswer, nil)
        }
    }
}
