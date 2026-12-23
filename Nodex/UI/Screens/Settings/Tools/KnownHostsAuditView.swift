import Foundation
import NodexCore
import SwiftUI

struct KnownHostsAuditView: View {
    @State private var trustedHosts: [KnownHostTrustedRecordSnapshot] = []
    @State private var auditEvents: [HostKeyTrustAuditEvent] = []
    @State private var pendingForgetHost: KnownHostTrustedRecordSnapshot?
    /// False until a read succeeded: only then may an empty list say that nothing is saved.
    @State private var hasLoaded = false
    @State private var loadFailure: String?
    /// Set when removing a saved host key fails, with the host, so Try Again acts on the same one.
    @State private var removalFailure: String?
    @State private var failedRemoval: KnownHostTrustedRecordSnapshot?

    var body: some View {
        ScreenScaffold(
            title: SettingsPlace.knownHostsTitle,
            subtitle: "Review trusted host keys and recent trust decisions."
        ) {
            if let loadFailure {
                loadFailureSection(loadFailure)
            } else if hasLoaded {
                trustedHostsSection
                auditEventsSection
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
        .alert(
            HostKeyConfirmationText.removalFailureTitle(),
            isPresented: Binding(
                get: { removalFailure != nil },
                set: { if !$0 { removalFailure = nil } }
            )
        ) {
            if let failed = failedRemoval {
                Button("Try Again") { forget(failed) }
            }
            Button("OK", role: .cancel) { failedRemoval = nil }
        } message: {
            Text(removalFailure ?? "")
        }
    }

    private func loadFailureSection(_ message: String) -> some View {
        Card {
            CardRow(
                title: "Saved host keys could not be read",
                subtitle: message,
                leadingIcon: "exclamationmark.triangle",
                leadingIconColor: DS.destructive
            )
        }
    }

    private var trustedHostsSection: some View {
        Card(title: "Trusted host keys") {
            if trustedHosts.isEmpty {
                EmptyStateCard(
                    icon: "checkmark.shield",
                    title: "No trusted hosts saved",
                    subtitle: "Nodex will prompt before saving a new SSH host key."
                )
            } else {
                ForEach(trustedHosts) { host in
                    trustedHostRow(host)
                }
            }
        }
    }

    private var auditEventsSection: some View {
        Card(title: "Recent trust decisions") {
            if auditEvents.isEmpty {
                EmptyStateCard(
                    icon: "clock.arrow.circlepath",
                    title: "No trust events yet",
                    subtitle: "When Nodex asks you to trust or reject a host key, the decision appears here."
                )
            } else {
                ForEach(auditEvents) { event in
                    auditEventRow(event)
                }
            }
        }
    }

    private func trustedHostRow(_ host: KnownHostTrustedRecordSnapshot) -> some View {
        HStack(alignment: .top, spacing: AppSpacing.m) {
            Image(systemName: "server.rack")
                .foregroundStyle(DS.accentPrimary)

            VStack(alignment: .leading, spacing: AppSpacing.xs + 2) {
                Text("\(host.host):\(host.port)")
                    .font(DS.rowTitleFont)
                    .foregroundStyle(DS.textPrimary)
                Text("\(host.username) • \(host.keyType)")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                ExpandableValueText(value: host.fingerprint)
                Text("Trusted \(timestampText(host.trustedAt)) • Seen \(timestampText(host.lastSeenAt))")
                    .font(DS.captionWeakFont)
                    .foregroundStyle(DS.textTertiary)
            }

            Spacer(minLength: AppSpacing.s)

            Button("Remove", role: .destructive) {
                pendingForgetHost = host
            }
            .buttonStyle(.borderless)
        }
        .swipeActions {
            Button("Remove", role: .destructive) {
                pendingForgetHost = host
            }
        }
    }

    private func auditEventRow(_ event: HostKeyTrustAuditEvent) -> some View {
        HStack(alignment: .top, spacing: AppSpacing.m) {
            VStack(alignment: .leading, spacing: AppSpacing.xs + 2) {
                HStack(spacing: AppSpacing.s) {
                    Text("\(event.host):\(event.port)")
                        .font(DS.rowTitleFont)
                        .foregroundStyle(DS.textPrimary)
                    DSChip(text: event.action.title, style: chipStyle(for: event.action))
                }
                Text("\(event.username) • \(event.keyType)")
                    .font(DS.rowSubtitleFont)
                    .foregroundStyle(DS.textSecondary)
                ExpandableValueText(value: event.fingerprint)
                if let detail = event.detail, !detail.isEmpty {
                    Text(detail)
                        .font(DS.captionWeakFont)
                        .foregroundStyle(DS.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: AppSpacing.s)

            Text(timestampText(event.timestamp))
                .font(DS.captionWeakFont)
                .foregroundStyle(DS.textTertiary)
                .multilineTextAlignment(.trailing)
        }
    }

    private func chipStyle(for action: HostKeyTrustAuditAction) -> DSChipStyle {
        switch action {
        case .trusted:
            return .statusSuccess
        case .rejected:
            return .statusNeutral
        case .refused:
            return .statusWarning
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
            loadFailure = nil
            hasLoaded = true
        } catch {
            loadFailure = error.localizedDescription
        }
    }

    private func forget(_ host: KnownHostTrustedRecordSnapshot) {
        removalFailure = StorePersistence.attempt("remove the saved host key") {
            try KnownHostsStore.shared.remove(host: host.host, port: host.port, username: host.username)
        }
        failedRemoval = removalFailure == nil ? nil : host
        if removalFailure == nil { loadData() }
    }
}
