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
            }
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
