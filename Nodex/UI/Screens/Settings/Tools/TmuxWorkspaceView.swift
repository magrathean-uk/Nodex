import Foundation
import NodexCore
import SwiftUI

/// A Kill prompt: it holds the server it named, so confirming ends the session there or nothing.
private struct PendingTmuxKill {
    let serverID: UUID
    let serverName: String
}

struct TmuxWorkspaceView: View {
    let settings: SettingsState
    @State private var commandText = ""
    @State private var output = ""
    @State private var outputAt: Date?
    @State private var latestAttemptFailed = false
    @State private var status: ToolStatusMessage?
    @State private var isWorking = false
    @State private var pendingKill: PendingTmuxKill?
    @State private var serverGeneration = 0

    private var selectedServer: HostConfig? {
        guard let id = settings.selectedServerID else { return nil }
        return settings.servers.first(where: { $0.id == id })
    }

    /// Enabled, and connected: opening this screen or tapping here must not sign in again after a Disconnect.
    private var isReachable: Bool {
        selectedServer?.tmuxEnabled == true && (settings.isDemoMode || settings.connectionState == .connected)
    }

    var body: some View {
        ScreenScaffold(
            title: "tmux Workspace",
            subtitle: "Resume an app-owned remote shell session after reconnect."
        ) {
            statusSection
            commandSection
            outputSection
            helpSection
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await capture(automatic: false) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isWorking || !isReachable)
                .accessibilityLabel("Refresh tmux workspace")
            }
        }
        .task {
            if isReachable {
                await capture(automatic: true)
            }
        }
        .onChange(of: settings.selectedServerID) { _, _ in
            // One server's scrollback, status or open Kill alert must not stay on screen for another.
            serverGeneration += 1
            output = ""
            outputAt = nil
            latestAttemptFailed = false
            status = nil
            isWorking = false
            pendingKill = nil
            captureIfNothingShown()
        }
        .onChange(of: settings.connectionState) { _, _ in
            captureIfNothingShown()
        }
        .alert(
            "Kill tmux session?",
            isPresented: Binding(
                get: { pendingKill != nil },
                set: { if !$0 { pendingKill = nil } }
            ),
            presenting: pendingKill
        ) { pending in
            Button("Kill", role: .destructive) { kill(pending) }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text("This ends Nodex's tmux session on \(pending.serverName) and everything that runs in it.")
        }
    }

    private var statusSection: some View {
        Card(title: "Status") {
            if let server = selectedServer {
                CardRow(
                    title: "Workspace",
                    subtitle: "Session \(settings.tmuxSessionName(for: server))",
                    value: server.tmuxEnabled ? "Enabled" : "Disabled",
                    leadingIcon: "terminal",
                    leadingIconColor: server.tmuxEnabled ? DS.success : DS.textSecondary,
                    accessory: {
                        Button(server.tmuxEnabled ? "Disable" : "Enable") {
                            Task { await toggleWorkspace(enabled: !server.tmuxEnabled, on: server.id) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isWorking || (!settings.isDemoMode && settings.connectionState != .connected))
                    }
                )
                if let status {
                    Text(status.text)
                        .font(.subheadline)
                        .foregroundStyle(status.isFailure ? DS.destructive : DS.textSecondary)
                }
            } else {
                CardRow(title: "No server selected", leadingIcon: "server.rack", leadingIconColor: DS.textSecondary)
            }
        }
    }

    private var commandSection: some View {
        Card(title: "Send") {
            TextField("Command", text: $commandText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(DS.codeFont)

            HStack {
                Button("Send") {
                    guard let serverID = settings.selectedServerID else { return }
                    Task { await sendCommand(to: serverID) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking || !isReachable || commandText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button("Enter") {
                    guard let serverID = settings.selectedServerID else { return }
                    Task { await pressEnter(on: serverID) }
                }
                .buttonStyle(.bordered)
                .disabled(isWorking || !isReachable)
                .accessibilityHint("Presses Enter in the workspace.")
            }

            if settings.tmuxMayHoldInsertedText {
                Text("An inserted command may still be on the command line. Enter runs it, Send replaces it.")
                    .font(.subheadline)
                    .foregroundStyle(DS.textSecondary)
            }

            sessionButtons
        }
    }

    private var sessionButtons: some View {
        HStack {
            Button("Interrupt") {
                guard let serverID = settings.selectedServerID else { return }
                Task { await runAction { await settings.interruptTmuxWorkspace(expectedServerID: serverID) } }
            }
            .buttonStyle(.bordered)
            .disabled(isWorking || !isReachable)

            Spacer()

            Button("Kill", role: .destructive) {
                guard let server = selectedServer else { return }
                pendingKill = PendingTmuxKill(serverID: server.id, serverName: server.displayName)
            }
            .buttonStyle(.bordered)
            .disabled(isWorking || !isReachable)
        }
    }

    @ViewBuilder
    private var outputSection: some View {
        if let outputAt {
            ToolOutputCard(
                title: "Remote Scrollback",
                output: output.isEmpty ? "The workspace screen is empty." : output,
                completedAt: outputAt,
                latestAttemptFailed: latestAttemptFailed
            )
        } else {
            Card(title: "Remote Scrollback") {
                EmptyStateCard(
                    icon: "terminal",
                    title: "No output captured",
                    subtitle: emptyOutputHint
                )
            }
        }
    }

    private var emptyOutputHint: String {
        guard selectedServer?.tmuxEnabled == true else { return "Enable tmux workspace first." }
        return isReachable ? "Refresh or send a command." : "Connect to the server first."
    }

    private var helpSection: some View {
        Card {
            CardRow(
                title: "Install tmux",
                subtitle: "Nodex never installs packages automatically. Install tmux on the server, then enable this again.",
                leadingIcon: "wrench.and.screwdriver",
                leadingIconColor: DS.textSecondary
            )
        }
    }

    /// A new server is usually still connecting when it is selected, so this also runs when that changes.
    private func captureIfNothingShown() {
        guard outputAt == nil, !isWorking, isReachable else { return }
        Task { await capture(automatic: true) }
    }

    /// `serverID` is the server whose row was tapped: this can start after a switch.
    private func toggleWorkspace(enabled: Bool, on serverID: UUID) async {
        await runAction {
            await settings.setTmuxWorkspaceEnabled(enabled, expectedServerID: serverID)
        }
        if enabled, settings.selectedServerID == serverID, isReachable {
            await capture(automatic: true)
        }
    }

    private func sendCommand(to serverID: UUID) async {
        let command = commandText
        let result = await runAction { await settings.sendToTmuxWorkspace(command, expectedServerID: serverID) }
        if case .failure? = result {
            // The command stays in the field, so that it is not lost with a send that did not work.
        } else if commandText == command {
            // Text typed while this was being sent, possibly for another server, is not the sent command.
            commandText = ""
        }
        await captureAfterInput(to: serverID)
    }

    private func pressEnter(on serverID: UUID) async {
        await runAction { await settings.pressEnterInTmuxWorkspace(expectedServerID: serverID) }
        await captureAfterInput(to: serverID)
    }

    private func kill(_ pending: PendingTmuxKill) {
        guard pending.serverID == settings.selectedServerID else { return }
        Task { await runAction { await settings.killTmuxWorkspace(expectedServerID: pending.serverID) } }
    }

    private func captureAfterInput(to serverID: UUID) async {
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard settings.selectedServerID == serverID, isReachable else { return }
        await capture(automatic: true)
    }

    /// Every capture that worked replaces the shown screen, also an empty one. One that ran by itself leaves the
    /// message of a failed action in place.
    private func capture(automatic: Bool) async {
        let result = await resultForShownServer { await settings.captureTmuxWorkspace(lines: 2000) }
        switch result {
        case .success(let text)?:
            output = text
            outputAt = Date()
            latestAttemptFailed = false
            if !automatic { status = nil }
        case .failure(let message)?, .unknown(let message)?, .sudoRefused(_, let message)?:
            latestAttemptFailed = true
            if !automatic || status?.isFailure != true { status = .failure(message) }
        case nil:
            break
        }
    }

    /// The action's result, or nil when another server is shown by now.
    @discardableResult
    private func runAction(_ action: () async -> QuickActionResult) async -> QuickActionResult? {
        let result = await resultForShownServer(action)
        switch result {
        case .success(let message)?: status = .success(message)
        case .failure(let message)?, .unknown(let message)?, .sudoRefused(_, let message)?: status = .failure(message)
        case nil: break
        }
        return result
    }

    private func resultForShownServer(_ action: () async -> QuickActionResult) async -> QuickActionResult? {
        let serverID = settings.selectedServerID
        let generation = serverGeneration
        isWorking = true
        let result = await action()
        // A result that arrives after a switch belongs to the previous server.
        guard generation == serverGeneration, serverID == settings.selectedServerID else { return nil }
        isWorking = false
        return result
    }
}
