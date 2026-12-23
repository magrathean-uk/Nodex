import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    func tmuxSessionName(for server: HostConfig) -> String {
        TmuxWorkspacePolicy.sanitizedSessionName(
            server.tmuxSessionName ?? "",
            fallbackID: server.id
        )
    }

    func setTmuxWorkspaceEnabled(_ enabled: Bool) async -> QuickActionResult {
        // Taken for the remote checks only: every save names its own fields, by ID, onto the row as
        // saved when it lands (the user may change the host or password during the awaits).
        let server = hostConfig
        guard !isDemoMode else {
            updateServerFields(server.id, [.tmuxEnabled(enabled), .tmuxSessionName(tmuxSessionName(for: server))])
            return .success(enabled ? "Demo tmux workspace enabled." : "Demo tmux workspace disabled.")
        }
        guard connectionState == .connected else {
            return .failure("Connect to the server before enabling tmux.")
        }
        if enabled {
            do {
                let caps = try await monitoringService.fetchCapabilities(host: server)
                capabilities = caps
                guard caps.tmuxWorks else {
                    updateServerFields(server.id, [.capabilities(caps), .tmuxEnabled(false)])
                    return .failure("tmux is not available. Install tmux, then try again.")
                }
                let session = tmuxSessionName(for: server)
                _ = try await sshClient.execute(
                    on: server,
                    rawCommand: TmuxWorkspacePolicy.ensureCommand(sessionName: session),
                    timeout: 10,
                    channel: .ops
                )
                updateServerFields(server.id, [.capabilities(caps), .tmuxEnabled(true), .tmuxSessionName(session)])
                return .success("tmux workspace ready.")
            } catch {
                return .failure(error.localizedDescription)
            }
        } else {
            updateServerFields(server.id, [.tmuxEnabled(false)])
            return .success("tmux workspace disabled. Existing remote session was left untouched.")
        }
    }

    func captureTmuxWorkspace(lines: Int = 2000) async -> QuickActionResult {
        let server = hostConfig
        guard server.tmuxEnabled else { return .failure("tmux workspace is disabled.") }
        if isDemoMode { return .success("$ echo demo\nDemo tmux workspace") }
        do {
            let session = tmuxSessionName(for: server)
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.ensureCommand(sessionName: session),
                timeout: 10,
                channel: .ops
            )
            let output = try await sshClient.execute(
                on: server,
                plan: .shell(
                    TmuxWorkspacePolicy.captureCommand(sessionName: session, lines: lines),
                    timeout: 10,
                    readOnly: true
                ),
                sudoPassword: nil
            )
            return .success(output.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    /// Sends run strictly one at a time (D61): each waits for the previous send to finish before it writes, so one
    /// send's literal text and its Enter are never split by another send's text. The active server is captured on
    /// entry (D62): a send that waited in the queue writes nothing if another server is active when its turn comes.
    /// `expectedServerID` is the server on screen when the user tapped; the call itself can start after a switch.
    func sendToTmuxWorkspace(
        _ text: String, submit: Bool = true, expectedServerID: UUID? = nil
    ) async -> QuickActionResult {
        let queuedFor = expectedServerID ?? hostConfig.id
        let previous = tmuxSendTail
        let send = Task { @MainActor in
            await previous?.value
            return await self.sendToTmuxWorkspaceNow(text, submit: submit, queuedFor: queuedFor)
        }
        tmuxSendTail = Task { _ = await send.value }
        return await send.value
    }

    private func sendToTmuxWorkspaceNow(_ text: String, submit: Bool, queuedFor: UUID) async -> QuickActionResult {
        let server = hostConfig
        guard server.id == queuedFor else { return .failure("Not sent: the active server changed while this send waited.") }
        guard server.tmuxEnabled else { return .failure("tmux workspace is disabled.") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure("Command is empty.") }
        if isDemoMode { return .success("Sent to demo workspace.") }
        do {
            let session = tmuxSessionName(for: server)
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.ensureCommand(sessionName: session),
                timeout: 10,
                channel: .ops
            )
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.sendLiteralCommand(sessionName: session, text: trimmed),
                timeout: 10,
                channel: .ops
            )
            if submit {
                _ = try await sshClient.execute(
                    on: server,
                    rawCommand: TmuxWorkspacePolicy.sendEnterCommand(sessionName: session),
                    timeout: 10,
                    channel: .ops
                )
            }
            return .success("Sent.")
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func interruptTmuxWorkspace(expectedServerID: UUID) async -> QuickActionResult {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            return .failure(PowerExecutionGuard.refusal)
        }
        let server = hostConfig
        guard server.tmuxEnabled else { return .failure("tmux workspace is disabled.") }
        if isDemoMode { return .success("Interrupted demo workspace.") }
        do {
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.interruptCommand(sessionName: tmuxSessionName(for: server)),
                timeout: 10,
                channel: .ops
            )
            return .success("Interrupt sent.")
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func killTmuxWorkspace(expectedServerID: UUID) async -> QuickActionResult {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            return .failure(PowerExecutionGuard.refusal)
        }
        let server = hostConfig
        guard server.tmuxEnabled else { return .failure("tmux workspace is disabled.") }
        if isDemoMode { return .success("Killed demo workspace.") }
        do {
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.killCommand(sessionName: tmuxSessionName(for: server)),
                timeout: 10,
                channel: .ops
            )
            return .success("tmux session killed.")
        } catch {
            return .failure(error.localizedDescription)
        }
    }
}
