import SwiftUI

// MARK: - Tools Section (history + security combined)

extension SettingsView {
    var toolsSection: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            sectionHeader("Tools")
            Card {
                NavigationLink {
                    HistoryView()
                } label: {
                    CardRow(
                        title: "Metrics History",
                        leadingIcon: "chart.xyaxis.line",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.metricsHistory")

                CardDivider()

                NavigationLink {
                    KnownHostsAuditView()
                } label: {
                    CardRow(
                        title: "Known Hosts",
                        subtitle: "Trusted host keys and recent trust decisions.",
                        leadingIcon: "checkmark.shield",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.knownHosts")

                CardDivider()

                NavigationLink {
                    SSHKeyLibraryView()
                } label: {
                    let count = SSHKeyStore.shared.keys.count
                    CardRow(
                        title: "SSH Keys",
                        value: count == 0 ? "None" : "\(count)",
                        leadingIcon: "key.horizontal",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)

                CardDivider()

                NavigationLink {
                    TmuxWorkspaceView(settings: settings)
                } label: {
                    let server = selectedServer
                    CardRow(
                        title: "tmux Workspace",
                        subtitle: "Remote-only resumable shell session.",
                        value: server?.tmuxEnabled == true ? "On" : "Off",
                        leadingIcon: "terminal",
                        leadingIconColor: DS.textSecondary,
                        accessory: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                .foregroundStyle(DS.textTertiary)
                        }
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.tmuxWorkspace")
            }
        }
    }
}

private struct TmuxWorkspaceView: View {
    let settings: SettingsState
    @State private var commandText = ""
    @State private var output = ""
    @State private var statusMessage: String?
    @State private var isWorking = false
    @State private var showKillConfirmation = false

    private var selectedServer: HostConfig? {
        guard let id = settings.selectedServerID else { return nil }
        return settings.servers.first(where: { $0.id == id })
    }

    var body: some View {
        ScreenScaffold(
            title: "tmux Workspace",
            subtitle: "Resume an app-owned remote shell session after reconnect.",
            eyebrow: "Tools"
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
        .alert("Kill tmux session?", isPresented: $showKillConfirmation) {
            Button("Kill", role: .destructive) {
                Task { await runAction { await settings.killTmuxWorkspace() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This kills only Nodex's tmux session on the selected server.")
        }
    }

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Status")
            Card {
                if let server = selectedServer {
                    VStack(spacing: 0) {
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
                                .disabled(isWorking || settings.connectionState != .connected)
                            }
                        )
                        if let statusMessage {
                            CardDivider()
                            Text(statusMessage)
                                .font(DS.rowSubtitleFont)
                                .foregroundStyle(statusMessage.lowercased().contains("fail") || statusMessage.lowercased().contains("not available") ? DS.destructive : DS.textSecondary)
                                .padding(.horizontal, DS.rowHorizontalPadding)
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else {
                    CardRow(title: "No server selected", leadingIcon: "server.rack", leadingIconColor: DS.textSecondary)
                }
            }
        }
    }

    private var commandSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Send")
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Command", text: $commandText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(DS.codeFont)
                        .textFieldStyle(.plain)
                        .padding(12)
                        .background(DS.surfaceSecondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    HStack {
                        Button("Send") {
                            Task { await sendCommand() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking || selectedServer?.tmuxEnabled != true || commandText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button("Interrupt") {
                            Task { await runAction { await settings.interruptTmuxWorkspace() } }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isWorking || selectedServer?.tmuxEnabled != true)

                        Spacer()

                        Button("Kill", role: .destructive) {
                            showKillConfirmation = true
                        }
                        .buttonStyle(.bordered)
                        .disabled(isWorking || selectedServer?.tmuxEnabled != true)
                    }
                }
                .padding(DS.cardPadding)
            }
        }
    }

    private var outputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Remote Scrollback")
            if output.isEmpty {
                EmptyStateCard(
                    icon: "terminal",
                    title: "No output captured",
                    subtitle: selectedServer?.tmuxEnabled == true ? "Refresh or send a command." : "Enable tmux workspace first."
                )
            } else {
                ScrollView {
                    Text(output)
                        .font(DS.codeFont)
                        .foregroundStyle(DS.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(DS.cardPadding)
                }
                .frame(minHeight: 220)
                .background(DS.cardFill, in: RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))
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

    private func toggleWorkspace(enabled: Bool) async {
        await runAction {
            await settings.setTmuxWorkspaceEnabled(enabled)
        }
        if enabled, selectedServer?.tmuxEnabled == true {
            await refreshCapture()
        }
    }

    private func sendCommand() async {
        let command = commandText
        await runAction { await settings.sendToTmuxWorkspace(command) }
        commandText = ""
        try? await Task.sleep(nanoseconds: 300_000_000)
        await refreshCapture()
    }

    private func refreshCapture() async {
        await runAction { await settings.captureTmuxWorkspace(lines: 2000) }
    }

    private func runAction(_ action: () async -> QuickActionResult) async {
        isWorking = true
        defer { isWorking = false }
        switch await action() {
        case .success(let message):
            statusMessage = message.isEmpty ? "Ready." : message
            if message.contains("\n") || message.hasPrefix("$") || message.count > 80 {
                output = message
            }
        case .failure(let message):
            statusMessage = message
        }
    }
}

private struct KnownHostsAuditView: View {
    @State private var trustedHosts: [KnownHostTrustedRecordSnapshot] = []
    @State private var auditEvents: [HostKeyTrustAuditEvent] = []
    @State private var pendingForgetHost: KnownHostTrustedRecordSnapshot?
    @State private var errorMessage: String?

    var body: some View {
        ScreenScaffold(
            title: "Known Hosts",
            subtitle: "Review trusted host keys and recent trust decisions.",
            eyebrow: "Security"
        ) {
            trustedHostsSection
            auditEventsSection
            if let errorMessage {
                Card {
                    CardRow(
                        title: "Audit unavailable",
                        subtitle: errorMessage,
                        leadingIcon: "exclamationmark.triangle",
                        leadingIconColor: DS.destructive
                    )
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    loadData()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh known hosts")
            }
        }
        .task {
            loadData()
        }
        .alert(item: $pendingForgetHost) { host in
            Alert(
                title: Text("Remove saved host key?"),
                message: Text("Nodex will ask again before trusting \(host.host):\(host.port)."),
                primaryButton: .destructive(Text("Remove")) {
                    forget(host)
                },
                secondaryButton: .cancel()
            )
        }
    }

    private var trustedHostsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Trusted host keys")
            if trustedHosts.isEmpty {
                EmptyStateCard(
                    icon: "checkmark.shield",
                    title: "No trusted hosts saved",
                    subtitle: "Nodex will prompt before saving a new SSH host key."
                )
            } else {
                Card {
                    VStack(spacing: 0) {
                        ForEach(Array(trustedHosts.enumerated()), id: \.element.id) { index, host in
                            trustedHostRow(host)
                            if index < trustedHosts.count - 1 {
                                CardDivider()
                            }
                        }
                    }
                }
            }
        }
    }

    private var auditEventsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSSectionHeader(title: "Recent trust decisions")
            if auditEvents.isEmpty {
                EmptyStateCard(
                    icon: "clock.arrow.circlepath",
                    title: "No trust events yet",
                    subtitle: "When Nodex asks you to trust or reject a host key, the decision appears here."
                )
            } else {
                Card {
                    VStack(spacing: 0) {
                        ForEach(Array(auditEvents.enumerated()), id: \.element.id) { index, event in
                            auditEventRow(event)
                            if index < auditEvents.count - 1 {
                                CardDivider()
                            }
                        }
                    }
                }
            }
        }
    }

    private func trustedHostRow(_ host: KnownHostTrustedRecordSnapshot) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "server.rack")
                .font(.system(size: DS.leadingIconSize, weight: .semibold))
                .foregroundStyle(DS.textSecondary)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text("\(host.host):\(host.port)")
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.textPrimary)
                Text("\(host.username) • \(host.keyType)")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                Text(host.fingerprint)
                    .font(DS.codeFont)
                    .foregroundStyle(DS.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                Text("Trusted \(timestampText(host.trustedAt)) • Seen \(timestampText(host.lastSeenAt))")
                    .font(.caption)
                    .foregroundStyle(DS.textTertiary)
            }

            Spacer(minLength: 8)

            Button("Remove") {
                pendingForgetHost = host
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(DS.destructive)
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
    }

    private func auditEventRow(_ event: HostKeyTrustAuditEvent) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("\(event.host):\(event.port)")
                        .font(DS.rowTitleFont)
                        .foregroundStyle(DS.textPrimary)
                    DSChip(text: event.action.title, style: chipStyle(for: event.action))
                }
                Text("\(event.username) • \(event.keyType)")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                Text(event.fingerprint)
                    .font(DS.codeFont)
                    .foregroundStyle(DS.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                if let detail = event.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(DS.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            Text(timestampText(event.timestamp))
                .font(.caption)
                .foregroundStyle(DS.textTertiary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, DS.rowHorizontalPadding)
        .padding(.vertical, DS.rowVerticalPadding)
    }

    private func chipStyle(for action: HostKeyTrustAuditAction) -> DSChipStyle {
        switch action {
        case .trusted:
            return .statusSuccess
        case .rejected:
            return .statusNeutral
        case .mismatchDetected:
            return .statusDanger
        case .forgotten:
            return .statusWarning
        }
    }

    private func timestampText(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened))
    }

    private func loadData() {
        do {
            trustedHosts = try KnownHostsStore.shared.trustedHosts()
            auditEvents = try KnownHostsStore.shared.recentAuditEvents(limit: 30)
            errorMessage = nil
        } catch {
            trustedHosts = []
            auditEvents = []
            errorMessage = error.localizedDescription
        }
    }

    private func forget(_ host: KnownHostTrustedRecordSnapshot) {
        do {
            try KnownHostsStore.shared.remove(host: host.host, port: host.port, username: host.username)
            loadData()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
