import Foundation
import NodexCore
import SwiftUI

struct TmuxWorkspaceView: View {
    let settings: SettingsState
    @State private var commandText = ""
    @State private var output = ""
    @State private var outputAt: Date?
    @State private var latestAttemptFailed = false
    @State private var statusMessage: String?
    @State private var isWorking = false
    @State private var showKillConfirmation = false
    @State private var killServerID: UUID?
    @State private var serverGeneration = 0

    private var selectedServer: HostConfig? {
        guard let id = settings.selectedServerID else { return nil }
        return settings.servers.first(where: { $0.id == id })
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
                    Task { await refreshCapture() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isWorking || selectedServer?.tmuxEnabled != true)
                .accessibilityLabel("Refresh tmux workspace")
            }
        }
        .task {
            if selectedServer?.tmuxEnabled == true {
                await refreshCapture()
            }
        }
        .onChange(of: settings.selectedServerID) { _, _ in
            // One server's scrollback, status or open Kill alert must not stay on screen for another.
            serverGeneration += 1
            output = ""
            outputAt = nil
            latestAttemptFailed = false
            statusMessage = nil
            isWorking = false
            showKillConfirmation = false
            captureIfNothingShown()
        }
        .onChange(of: settings.connectionState) { _, _ in
            captureIfNothingShown()
        }
        .alert("Kill tmux session?", isPresented: $showKillConfirmation) {
            Button("Kill", role: .destructive) {
                guard let serverID = killServerID, serverID == settings.selectedServerID else { return }
                Task { await runAction { await settings.killTmuxWorkspace(expectedServerID: serverID) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This kills only Nodex's tmux session on the selected server.")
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
                            Task { await toggleWorkspace(enabled: !server.tmuxEnabled) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isWorking || (!settings.isDemoMode && settings.connectionState != .connected))
                    }
                )
                if let statusMessage {
                    Text(statusMessage)
                        .font(.subheadline)
                        .foregroundStyle(statusMessage.lowercased().contains("fail") || statusMessage.lowercased().contains("not available") ? DS.destructive : DS.textSecondary)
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
                .disabled(isWorking || selectedServer?.tmuxEnabled != true || commandText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button("Interrupt") {
                    guard let serverID = settings.selectedServerID else { return }
                    Task { await runAction { await settings.interruptTmuxWorkspace(expectedServerID: serverID) } }
                }
                .buttonStyle(.bordered)
                .disabled(isWorking || selectedServer?.tmuxEnabled != true)

                Spacer()

                Button("Kill", role: .destructive) {
                    killServerID = settings.selectedServerID
                    showKillConfirmation = true
                }
                .buttonStyle(.bordered)
                .disabled(isWorking || selectedServer?.tmuxEnabled != true)
            }
        }
    }

    @ViewBuilder
    private var outputSection: some View {
        if !output.isEmpty, let outputAt {
            ToolOutputCard(
                title: "Remote Scrollback",
                output: output,
                completedAt: outputAt,
                latestAttemptFailed: latestAttemptFailed
            )
        } else {
            Card(title: "Remote Scrollback") {
                EmptyStateCard(
                    icon: "terminal",
                    title: "No output captured",
                    subtitle: selectedServer?.tmuxEnabled == true ? "Refresh or send a command." : "Enable tmux workspace first."
                )
            }
        }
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
        guard output.isEmpty, !isWorking, selectedServer?.tmuxEnabled == true,
              settings.isDemoMode || settings.connectionState == .connected
        else { return }
        Task { await refreshCapture() }
    }

    private func toggleWorkspace(enabled: Bool) async {
        let serverID = settings.selectedServerID
        await runAction {
            await settings.setTmuxWorkspaceEnabled(enabled)
        }
        if enabled, settings.selectedServerID == serverID, selectedServer?.tmuxEnabled == true {
            await refreshCapture()
        }
    }

    private func sendCommand(to serverID: UUID) async {
        let command = commandText
        await runAction { await settings.sendToTmuxWorkspace(command, expectedServerID: serverID) }
        // Text typed while this was being sent, possibly for another server, is not the sent command.
        if commandText == command { commandText = "" }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard settings.selectedServerID == serverID else { return }
        await refreshCapture()
    }

    private func refreshCapture() async {
        await runAction { await settings.captureTmuxWorkspace(lines: 2000) }
    }

    private func runAction(_ action: () async -> QuickActionResult) async {
        let serverID = settings.selectedServerID
        let generation = serverGeneration
        isWorking = true
        let result = await action()
        // A result that arrives after a switch belongs to the previous server.
        guard generation == serverGeneration, serverID == settings.selectedServerID else { return }
        isWorking = false
        switch result {
        case .success(let message):
            statusMessage = message.isEmpty ? "Ready." : message
            if message.contains("\n") || message.hasPrefix("$") || message.count > 80 {
                output = message
                outputAt = Date()
                latestAttemptFailed = false
            }
        case .failure(let message):
            statusMessage = message
            latestAttemptFailed = true
        }
    }
}
