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

    func setTmuxWorkspaceEnabled(_ enabled: Bool, expectedServerID: UUID) async -> QuickActionResult {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            return .failure(PowerExecutionGuard.refusal)
        }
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
            // Renewed by every disconnect(), so by a switch and an edit of the sign-in too. The token of the connect
            // attempt also changes when the app goes to the background with its session kept open.
            let session = pendingDisconnectTeardownToken
            do {
                let caps = try await monitoringService.fetchCapabilities(host: server)
                // The shared facts describe the session on screen, so an answer of an earlier one stays out of them.
                // The save below goes to the row of the server that was asked, whichever is selected.
                let isCurrent = pendingDisconnectTeardownToken == session && mayApplyResult(for: server.id)
                if isCurrent {
                    switch connectionState {
                    case .connected, .error: capabilities = caps
                    case .disconnected, .connecting: break
                    }
                }
                guard caps.tmuxWorks else {
                    updateServerFields(server.id, [.capabilities(caps), .tmuxEnabled(false)])
                    return .failure("tmux is not available. Install tmux, then try again.")
                }
                // After a disconnect, a switch or an edit of the sign-in, a command would open a connection to the
                // server the user has left.
                guard isCurrent, connectionState == .connected else {
                    return .failure("The connection changed. The tmux workspace was not enabled.")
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

    /// Why the workspace of `server` may not be used now, or nil. The SSH client opens a connection whenever there is
    /// none, so without this check a visit to the screen would sign in again after the user disconnected.
    private func tmuxRefusal(for server: HostConfig) -> String? {
        guard server.tmuxEnabled else { return "tmux workspace is disabled." }
        guard isDemoMode || connectionState == .connected else {
            return "Not connected to the server. Nothing was sent."
        }
        return nil
    }

    func captureTmuxWorkspace(lines: Int = 2000) async -> QuickActionResult {
        let server = hostConfig
        if let refusal = tmuxRefusal(for: server) { return .failure(refusal) }
        if isDemoMode { return .success("$ echo demo\nDemo tmux workspace") }
        do {
            let session = tmuxSessionName(for: server)
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.ensureCommand(sessionName: session),
                timeout: 10,
                channel: .ops
            )
            // The user may have disconnected or switched meanwhile.
            guard hostConfig.id == server.id, tmuxRefusal(for: hostConfig) == nil else {
                return .failure("The connection changed. The workspace was not read.")
            }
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

    /// Sends run strictly one at a time (D61): each waits for the previous send to finish before it writes. The
    /// active server is captured on entry (D62): a send that waited in the queue writes nothing if another server
    /// is active when its turn comes. `expectedServerID` is the server on screen when the user tapped; the call
    /// itself can start after a switch.
    func sendToTmuxWorkspace(
        _ text: String, submit: Bool = true, expectedServerID: UUID? = nil
    ) async -> QuickActionResult {
        let queuedFor = expectedServerID ?? hostConfig.id
        return await queuedTmuxSend {
            await self.sendToTmuxWorkspaceNow(text, submit: submit, queuedFor: queuedFor)
        }
    }

    /// Presses Enter: it runs an inserted snippet, or answers a program that waits for the key.
    func pressEnterInTmuxWorkspace(expectedServerID: UUID) async -> QuickActionResult {
        await queuedTmuxSend { await self.pressEnterInTmuxWorkspaceNow(queuedFor: expectedServerID) }
    }

    private func queuedTmuxSend(
        _ operation: @escaping @MainActor () async -> QuickActionResult
    ) async -> QuickActionResult {
        let previous = tmuxSendTail
        let send = Task { @MainActor in
            await previous?.value
            return await operation()
        }
        tmuxSendTail = Task { _ = await send.value }
        return await send.value
    }

    private func sendToTmuxWorkspaceNow(_ text: String, submit: Bool, queuedFor: UUID) async -> QuickActionResult {
        let server = hostConfig
        guard server.id == queuedFor else { return .failure("Not sent: the active server changed while this send waited.") }
        if let refusal = tmuxRefusal(for: server) { return .failure(refusal) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = TmuxWorkspacePolicyLogic.problem(withText: trimmed) { return .failure(problem) }
        if isDemoMode { return .success(submit ? "Sent to demo workspace." : "Typed into demo workspace.") }
        do {
            // The text goes as terminal input: it may answer a password prompt, and a command can be read by others.
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.sendTextCommand(
                    sessionName: tmuxSessionName(for: server),
                    submit: submit,
                    clearingLine: tmuxInsertedServerIDs.contains(server.id)
                ),
                input: trimmed,
                timeout: 10
            )
            if submit {
                tmuxInsertedServerIDs.remove(server.id)
                return .success("Sent.")
            }
            tmuxInsertedServerIDs.insert(server.id)
            return .success("Typed without Enter. Tap Enter in tmux Workspace to run it.")
        } catch {
            // The text may have arrived although its answer was lost.
            if !submit, error is RemoteCommandOutcomeUnknown { tmuxInsertedServerIDs.insert(server.id) }
            return .failure(error.localizedDescription)
        }
    }

    private func pressEnterInTmuxWorkspaceNow(queuedFor: UUID) async -> QuickActionResult {
        let server = hostConfig
        guard server.id == queuedFor else { return .failure("Not sent: the active server changed while this send waited.") }
        if let refusal = tmuxRefusal(for: server) { return .failure(refusal) }
        if isDemoMode { return .success("Pressed Enter in demo workspace.") }
        do {
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.sendEnterCommand(sessionName: tmuxSessionName(for: server)),
                timeout: 10,
                channel: .ops
            )
            tmuxInsertedServerIDs.remove(server.id)
            return .success("Enter sent.")
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func interruptTmuxWorkspace(expectedServerID: UUID) async -> QuickActionResult {
        guard PowerExecutionGuard.allows(expected: expectedServerID, active: hostConfig.id) else {
            return .failure(PowerExecutionGuard.refusal)
        }
        let server = hostConfig
        if let refusal = tmuxRefusal(for: server) { return .failure(refusal) }
        if isDemoMode { return .success("Interrupted demo workspace.") }
        do {
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.interruptCommand(sessionName: tmuxSessionName(for: server)),
                timeout: 10,
                channel: .ops
            )
            tmuxInsertedServerIDs.remove(server.id)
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
        if let refusal = tmuxRefusal(for: server) { return .failure(refusal) }
        if isDemoMode { return .success("Killed demo workspace.") }
        do {
            _ = try await sshClient.execute(
                on: server,
                rawCommand: TmuxWorkspacePolicy.killCommand(sessionName: tmuxSessionName(for: server)),
                timeout: 10,
                channel: .ops
            )
            tmuxInsertedServerIDs.remove(server.id)
            return .success("tmux session killed.")
        } catch {
            return .failure(error.localizedDescription)
        }
    }
}
