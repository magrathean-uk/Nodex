import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    /// Get cached sudo password for the current session, or load from Keychain if saved
    func getSudoPassword() async -> String? {
        if isDemoMode { return "demo" }
        if hostConfig.passwordlessSudo { return "" }
        // First check session cache
        if let cached = await sshClient.getCachedSudoPassword(for: hostConfig) {
            return cached
        }
        // Try loading from Keychain if saved during onboarding
        if let keychainID = hostConfig.sudoKeychainID {
            return AppCredentialStore.live.readString(id: keychainID)
        }
        return nil
    }

    /// Demo listings have no server to re-read, so an action moves the simulated row itself.
    private func applySimulatedServiceState(_ serviceName: String, action: ServiceAction) {
        guard let simulated = ServicesListingPolicy.simulatedActiveState(forAction: action.rawValue),
              let index = services.firstIndex(where: { $0.name == serviceName }) else { return }
        let old = services[index]
        let state: ServiceState = simulated.active == "active" ? .running : .stopped
        services[index] = ServiceInfo(
            id: old.id, name: old.name, description: old.description, loadState: old.loadState,
            activeState: simulated.active, subState: simulated.sub, state: state
        )
    }

    // MARK: - Actions (Service, Process, Power)

    /// Runs only on the server the confirmation named: `expectedServerID` is checked on entry and again right before
    /// the command is sent, so a server switch during the sudo lookup or any await sends nothing (issue #26 item 33).
    func manageService(_ serviceName: String, action: ServiceAction, expectedServerID: UUID, sudoPassword: String?) async
        -> QuickActionResult
    {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            triggerHaptic(.warning)
            return .failure(PowerExecutionGuard.refusal)
        }
        let command: String
        do {
            command = try action.command(for: serviceName)
        } catch {
            triggerHaptic(.error)
            return .failure("Nothing was sent: \(error.localizedDescription)")
        }
        if isDemoMode {
            try? await Task.sleep(nanoseconds: 500_000_000)
            triggerHaptic(.success)
            applySimulatedServiceState(serviceName, action: action)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "service.\(action.rawValue)",
                    target: serviceName,
                    command: command,
                    privilege: action.requiresSudo ? "sudo" : "user",
                    summary: "Simulated success",
                    evidence: "demo mode",
                    outcome: .success,
                    timestamp: Date(),
                    duration: 0.5
                )
            )
            return .success("simulated success")
        }
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            triggerHaptic(.warning)
            return .failure(PowerExecutionGuard.refusal)
        }
        let startedAt = Date()
        let shouldUseSudo = action.requiresSudo && (hostConfig.passwordlessSudo || sudoPassword?.isEmpty == false)
        do {
            let res = try await sshClient.execute(
                on: hostConfig,
                plan: RemoteCommandPlan.shell(
                    command,
                    timeout: 30,
                    privilege: shouldUseSudo ? .sudo : .user,
                    readOnly: action == .status
                ),
                sudoPassword: shouldUseSudo ? (sudoPassword ?? "") : nil
            )
            let trimmed = res.trimmingCharacters(in: .whitespacesAndNewlines)
            if action == .status, !SystemdServiceStatePolicy.isActiveStateWord(trimmed) {
                throw SSHError.commandFailed(trimmed.isEmpty ? "systemctl named no state." : trimmed)
            }
            if action.refreshesServices {
                Task { await refreshServices() }
            }
            triggerHaptic(.success)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "service.\(action.rawValue)",
                    target: serviceName,
                    command: command,
                    privilege: shouldUseSudo ? "sudo" : "user",
                    summary: trimmed.isEmpty ? "Done" : ActionTranscriptFormatter.sanitize(trimmed, maxLength: 180),
                    evidence: ActionTranscriptFormatter.sanitize(trimmed),
                    outcome: .success,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            return .success(trimmed.isEmpty ? "Done" : trimmed)
        } catch {
            triggerHaptic(.error)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "service.\(action.rawValue)",
                    target: serviceName,
                    command: command,
                    privilege: shouldUseSudo ? "sudo" : "user",
                    summary: ActionTranscriptFormatter.sanitize(error.localizedDescription, maxLength: 180),
                    evidence: ActionTranscriptFormatter.sanitize(error.localizedDescription),
                    outcome: .failure,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            return .failure(error.localizedDescription)
        }
    }

    /// Same binding as `manageService`: nothing is sent unless `expectedServerID` is still the active server.
    func killProcess(pid: Int, signal: ProcessSignal = .term, expectedServerID: UUID, sudoPassword: String?) async
        -> QuickActionResult
    {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            triggerHaptic(.warning)
            return .failure(PowerExecutionGuard.refusal)
        }
        if isDemoMode {
             try? await Task.sleep(nanoseconds: 500_000_000)
             triggerHaptic(.success)
             appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "process.kill",
                    target: String(pid),
                    command: "kill \(signal.flag) \(pid)",
                    privilege: "sudo",
                    summary: "Simulated kill",
                    evidence: "demo mode",
                    outcome: .success,
                    timestamp: Date(),
                    duration: 0.5
                )
             )
             return .success("Killed \(pid)")
        }
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            triggerHaptic(.warning)
            return .failure(PowerExecutionGuard.refusal)
        }
        do {
            let base = "kill \(signal.flag) \(pid)"
            let hasSudo = hostConfig.passwordlessSudo || !(sudoPassword?.isEmpty ?? true)
            let startedAt = Date()
            _ = try await sshClient.execute(
                on: hostConfig,
                plan: RemoteCommandPlan.shell(
                    base,
                    timeout: 15,
                    privilege: hasSudo ? .sudo : .user
                ),
                sudoPassword: hasSudo ? (sudoPassword ?? "") : nil
            )
            triggerHaptic(.success)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "process.kill",
                    target: String(pid),
                    command: base,
                    privilege: hasSudo ? "sudo" : "user",
                    summary: "Killed \(pid)",
                    evidence: "signal \(signal.flag) sent",
                    outcome: .success,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            return .success("Killed \(pid)")
        } catch {
            triggerHaptic(.error)
            let base = "kill \(signal.flag) \(pid)"
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "process.kill",
                    target: String(pid),
                    command: base,
                    privilege: (hostConfig.passwordlessSudo || !(sudoPassword?.isEmpty ?? true)) ? "sudo" : "user",
                    summary: ActionTranscriptFormatter.sanitize(error.localizedDescription, maxLength: 180),
                    evidence: ActionTranscriptFormatter.sanitize(error.localizedDescription),
                    outcome: .failure,
                    timestamp: Date(),
                    duration: 0
                )
            )
            return .failure(error.localizedDescription)
        }
    }

    /// Runs only on the server the confirmation named: `expectedServerID` is checked when the target is resolved
    /// and again immediately before the command is sent (D55), so a server switch during any await sends nothing.
    func serverPowerAction(_ action: ServerPowerAction, expectedServerID: UUID, sudoPassword: String) async
        -> QuickActionResult
    {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            triggerHaptic(.warning)
            return .failure(PowerExecutionGuard.refusal)
        }
        if isDemoMode {
            try? await Task.sleep(nanoseconds: 500_000_000)
            triggerHaptic(.success)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "server.\(action.rawValue)",
                    target: hostConfig.displayName,
                    command: action.command,
                    privilege: "sudo",
                    summary: "Simulated \(action.displayName)",
                    evidence: "demo mode",
                    outcome: .success,
                    timestamp: Date(),
                    duration: 0.5
                )
            )
            return .success("\(action.displayName) initiated")
        }
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            triggerHaptic(.warning)
            return .failure(PowerExecutionGuard.refusal)
        }
        do {
            let startedAt = Date()
            _ = try await sshClient.execute(
                on: hostConfig,
                plan: RemoteCommandPlan.shell(action.command, timeout: 15, privilege: .sudo),
                sudoPassword: sudoPassword
            )
            triggerHaptic(.success)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "server.\(action.rawValue)",
                    target: hostConfig.displayName,
                    command: action.command,
                    privilege: "sudo",
                    summary: "\(action.displayName) initiated",
                    evidence: "remote command accepted",
                    outcome: .success,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            // The user may have opened another server while the command ran: that session is not ours to close.
            if action == .reboot || action == .shutdown, hostConfig.id == expectedServerID { disconnect() }
            return .success("\(action.displayName) initiated")
        } catch let lost as RemoteCommandOutcomeUnknown where lost.connectionDropped {
            // Sent, then the connection dropped: how a power action that took effect ends (D46). A rejected sudo
            // password, a command never sent, or a timed-out answer (outcome unknown) is an error below.
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "server.\(action.rawValue)",
                    target: hostConfig.displayName,
                    command: action.command,
                    privilege: "sudo",
                    summary: "\(action.displayName) initiated (disconnect expected)",
                    evidence: ActionTranscriptFormatter.sanitize(lost.localizedDescription),
                    outcome: .success,
                    timestamp: Date(),
                    duration: 0
                )
            )
            if hostConfig.id == expectedServerID { disconnect() }
            return .success("\(action.displayName) initiated (disconnected)")
        } catch {
            triggerHaptic(.error)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "server.\(action.rawValue)",
                    target: hostConfig.displayName,
                    command: action.command,
                    privilege: "sudo",
                    summary: ActionTranscriptFormatter.sanitize(error.localizedDescription, maxLength: 180),
                    evidence: ActionTranscriptFormatter.sanitize(error.localizedDescription),
                    outcome: .failure,
                    timestamp: Date(),
                    duration: 0
                )
            )
            return .failure(error.localizedDescription)
        }
    }
}
