import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    // MARK: - Sudo password

    /// The password for the selected server: empty when it needs none, nil when the user has to enter it.
    func getSudoPassword() async -> String? {
        if isDemoMode { return "demo" }
        return await sudoPassword(for: hostConfig)
    }

    /// The password sudo accepted in this session, or else the saved one unless sudo has already rejected it:
    /// repeating that one could lock the account.
    private func sudoPassword(for host: HostConfig) async -> String? {
        if let accepted = await sshClient.getCachedSudoPassword(for: host) { return accepted }
        guard SudoPasswordPolicy.needsPassword(username: host.username, passwordlessSudo: host.passwordlessSudo)
        else { return "" }
        guard let keychainID = host.sudoKeychainID, let saved = AppCredentialStore.live.readString(id: keychainID),
            !(await sshClient.sudoRejected(saved, for: host))
        else { return nil }
        return saved
    }

    /// The password for a root journal read. Nil when the read needs none, and when none is known: sudo may still
    /// hold a ticket, and if not, it says that it needs the password.
    func journalSudoPassword(on host: HostConfig) async -> String? {
        guard journalUseRoot, let password = await sudoPassword(for: host), !password.isEmpty else { return nil }
        return password
    }

    /// Why a password sheet opens although the user expects that Nodex has the password; nil when nothing was saved.
    /// `afterRejection`: sudo has just rejected the password Nodex used.
    func sudoPromptNotice(afterRejection: Bool = false) async -> String? {
        let host = hostConfig
        if host.passwordlessSudo {
            return afterRejection ? SudoPasswordPolicy.promptNotice(.notPasswordless) : nil
        }
        if let keychainID = host.sudoKeychainID {
            if let saved = AppCredentialStore.live.readString(id: keychainID) {
                if await sshClient.sudoRejected(saved, for: host) {
                    return SudoPasswordPolicy.promptNotice(.savedPasswordRejected)
                }
            } else if savedSudoPasswordPresence() == .absent {
                return SudoPasswordPolicy.promptNotice(.savedPasswordMissing)
            }
        }
        return afterRejection ? SudoPasswordPolicy.promptNotice(.enteredPasswordRejected) : nil
    }

    /// Whether the selected server's saved sudo password is in the Keychain; nil when none was saved. The answer is
    /// kept, except that of a locked device, which cannot tell.
    func savedSudoPasswordPresence() -> SecureItemPresence? {
        _ = savedCredentialsRevision
        guard let keychainID = hostConfig.sudoKeychainID else { return nil }
        if let known = sudoPasswordPresence[keychainID] { return known }
        let presence = AppCredentialStore.live.secureStore.presence(id: keychainID)
        if case .unknown = presence { return presence }
        sudoPasswordPresence[keychainID] = presence
        return presence
    }

    var isSavedSudoPasswordMissing: Bool {
        !hostConfig.passwordlessSudo && savedSudoPasswordPresence() == .absent
    }

    func savedCredentialsDidChange() {
        sudoPasswordPresence = [:]
        savedCredentialsRevision += 1
    }

    // MARK: - Demo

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

    /// Runs only on the server the confirmation named. The active server is read once, checked against
    /// `expectedServerID` and then used for the send, so a switch at any later moment cannot redirect the command.
    func manageService(_ serviceName: String, action: ServiceAction, expectedServerID: UUID, sudoPassword: String?) async
        -> QuickActionResult
    {
        let host = hostConfig
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: host.id) else {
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
        let startedAt = Date()
        let shouldUseSudo = action.requiresSudo && SudoPasswordPolicy.canRunPrivileged(
            username: host.username, passwordlessSudo: host.passwordlessSudo, password: sudoPassword)
        do {
            let res = try await sshClient.execute(
                on: host,
                plan: RemoteCommandPlan.shell(
                    command,
                    timeout: ActionTimeoutPolicy.service(action: action.rawValue),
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
            let result = QuickActionResult(after: error)
            triggerHaptic(result.transcriptOutcome == .unknown ? .warning : .error)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "service.\(action.rawValue)",
                    target: serviceName,
                    command: command,
                    privilege: shouldUseSudo ? "sudo" : "user",
                    summary: ActionTranscriptFormatter.sanitize(error.localizedDescription, maxLength: 180),
                    evidence: ActionTranscriptFormatter.sanitize(error.localizedDescription),
                    outcome: result.transcriptOutcome,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            return result
        }
    }

    /// Same binding as `manageService`: nothing is sent unless `expectedServerID` is the active server.
    func killProcess(pid: Int, signal: ProcessSignal = .term, expectedServerID: UUID, sudoPassword: String?) async
        -> QuickActionResult
    {
        let host = hostConfig
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: host.id) else {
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
        let base = "kill \(signal.flag) \(pid)"
        let hasSudo = SudoPasswordPolicy.canRunPrivileged(
            username: host.username, passwordlessSudo: host.passwordlessSudo, password: sudoPassword)
        let startedAt = Date()
        do {
            _ = try await sshClient.execute(
                on: host,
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
            let result = QuickActionResult(after: error)
            triggerHaptic(result.transcriptOutcome == .unknown ? .warning : .error)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "process.kill",
                    target: String(pid),
                    command: base,
                    privilege: hasSudo ? "sudo" : "user",
                    summary: ActionTranscriptFormatter.sanitize(error.localizedDescription, maxLength: 180),
                    evidence: ActionTranscriptFormatter.sanitize(error.localizedDescription),
                    outcome: result.transcriptOutcome,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            return result
        }
    }

    /// Same binding as `manageService` (D55): the command goes only to the server the confirmation named.
    func serverPowerAction(_ action: ServerPowerAction, expectedServerID: UUID, sudoPassword: String) async
        -> QuickActionResult
    {
        let host = hostConfig
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: host.id) else {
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
                    target: host.displayName,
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
        let startedAt = Date()
        do {
            _ = try await sshClient.execute(
                on: host,
                plan: RemoteCommandPlan.shell(action.command, timeout: 15, privilege: .sudo),
                sudoPassword: sudoPassword
            )
            triggerHaptic(.success)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "server.\(action.rawValue)",
                    target: host.displayName,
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
                    target: host.displayName,
                    command: action.command,
                    privilege: "sudo",
                    summary: "\(action.displayName) initiated (disconnect expected)",
                    evidence: ActionTranscriptFormatter.sanitize(lost.localizedDescription),
                    outcome: .success,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            if hostConfig.id == expectedServerID { disconnect() }
            return .success("\(action.displayName) initiated (disconnected)")
        } catch {
            let result = QuickActionResult(after: error)
            triggerHaptic(result.transcriptOutcome == .unknown ? .warning : .error)
            appendActionTranscript(
                ActionTranscriptEntry(
                    serverID: expectedServerID,
                    feature: "server.\(action.rawValue)",
                    target: host.displayName,
                    command: action.command,
                    privilege: "sudo",
                    summary: ActionTranscriptFormatter.sanitize(error.localizedDescription, maxLength: 180),
                    evidence: ActionTranscriptFormatter.sanitize(error.localizedDescription),
                    outcome: result.transcriptOutcome,
                    timestamp: startedAt,
                    duration: Date().timeIntervalSince(startedAt)
                )
            )
            return result
        }
    }
}

extension QuickActionResult {
    init(after error: Error) {
        if let refusal = error as? SudoRefusal {
            self = .sudoRefused(refusal.failure, refusal.localizedDescription)
        } else if error is RemoteCommandOutcomeUnknown {
            self = .unknown(error.localizedDescription)
        } else {
            self = .failure(error.localizedDescription)
        }
    }

    var transcriptOutcome: ActionTranscriptOutcome {
        switch self {
        case .success: return .success
        case .unknown: return .unknown
        case .failure, .sudoRefused: return .failure
        }
    }
}
