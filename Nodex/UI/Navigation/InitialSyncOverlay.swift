import NodexCore
import SwiftUI

/// The first-connection screen. It shows what has been observed so far, reveals the app at the first usable
/// reading of this attempt with no fixed delay, and offers Retry, another server and Settings once the
/// connection stalls or fails, whether or not any sample has arrived (#39).
struct InitialSyncOverlay: View {
    @Environment(AppViewModel.self) private var viewModel
    let startDate: Date
    let onRetry: () -> Void
    let onSettings: () -> Void
    /// Called at most once for this attempt; the owner ignores it if a newer attempt has begun.
    let onComplete: () -> Void

    @State private var elapsedSeconds: TimeInterval = 0
    @State private var didComplete = false

    var body: some View {
        ZStack {
            // Only the background goes edge to edge; the controls stay inside the safe area.
            AppBackground().ignoresSafeArea()
            ScrollView {
                VStack(spacing: AppSpacing.xl) {
                    AppIconView(size: 88, cornerRadius: 20)

                    VStack(spacing: AppSpacing.m) {
                        ProgressView(value: Double(progress.done), total: Double(progress.total))
                            .progressViewStyle(.linear)

                        Text(displayedStatus)
                            .font(DS.titleFont)
                            .foregroundStyle(DS.textPrimary)
                            .multilineTextAlignment(.center)

                        Text(helperMessage)
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.textSecondary)
                            .multilineTextAlignment(.center)

                        VStack(alignment: .leading, spacing: AppSpacing.s + 2) {
                            ForEach(syncSteps) { step in
                                SyncStepRow(step: step)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if offersEscape {
                        escapeControls
                    }
                }
                .padding(.horizontal, AppSpacing.screenPadding)
                .padding(.vertical, AppSpacing.xl)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onAppear { revealIfReady() }
        .onChange(of: viewModel.lastUpdated) { _, _ in revealIfReady() }
        .task(id: startDate) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                elapsedSeconds = Date().timeIntervalSince(startDate)
            }
        }
    }

    @ViewBuilder
    private var escapeControls: some View {
        VStack(spacing: AppSpacing.s) {
            Button("Retry") { onRetry() }
                .primaryActionButton()
            if viewModel.servers.count > 1 {
                Menu("Switch Server") {
                    ForEach(viewModel.serversSortedForSwitcher) { server in
                        Button(viewModel.chooserTitle(for: server)) {
                            Task { await viewModel.switchServerAndReconnect(server.id) }
                        }
                    }
                }
            }
            Button("Open Settings") { onSettings() }
        }
        .frame(maxWidth: 260)
    }

    /// The first usable reading of this attempt reveals the app. Nothing optional is waited for.
    private func revealIfReady() {
        guard !didComplete,
            InitialSyncPolicy.shouldReveal(firstReadingAt: viewModel.lastUpdated, attemptStart: startDate)
        else { return }
        didComplete = true
        onComplete()
    }

    private var hasFailed: Bool { viewModel.offersConnectionRetry }

    private var offersEscape: Bool {
        InitialSyncPolicy.offersEscape(elapsed: elapsedSeconds, hasFailed: hasFailed)
    }

    private var displayedStatus: String {
        if hasFailed { return "Connection failed" }
        switch viewModel.connectionState {
        case .connected: return elapsedSeconds >= InitialSyncPolicy.stallAfter ? "Still syncing" : "Fetching metrics"
        default: return elapsedSeconds >= InitialSyncPolicy.stallAfter ? "Still connecting" : "Connecting to server"
        }
    }

    private var helperMessage: String {
        if hasFailed, case .error(let message) = viewModel.connectionState {
            return message
        }
        if elapsedSeconds >= InitialSyncPolicy.stallAfter {
            return "This is taking longer than usual. You can retry, choose another server or open Settings."
        }
        return "Your first readings appear as soon as they arrive."
    }

    private var progress: (done: Int, total: Int) {
        InitialSyncPolicy.progress(syncSteps.map(\.state))
    }

    private var syncSteps: [SyncStep] {
        let connected = viewModel.connectionState == .connected
        let hasMetrics = viewModel.overview.uptimeSeconds > 0 || viewModel.overview.memTotalBytes > 0
        let hasDisks = !viewModel.overview.volumes.isEmpty
        let hasNetwork = !viewModel.network.isEmpty
        func state(_ done: Bool) -> InitialSyncStepState { done ? .done : .pending }
        var steps: [SyncStep] = [
            SyncStep(title: "Connecting", state: state(connected)),
            SyncStep(title: "CPU & memory", state: state(hasMetrics)),
            SyncStep(title: "Disk & mounts", state: state(hasDisks)),
            SyncStep(title: "Network", state: state(hasNetwork)),
            // Optional checks: only a success observed in this attempt ticks them; an error shows as failed.
            SyncStep(
                title: "Services",
                state: InitialSyncPolicy.optionalStep(
                    succeededAt: viewModel.lastServicesListed, failed: viewModel.servicesError != nil,
                    attemptStart: startDate)),
        ]
        if viewModel.hostConfig.publicIPEnabled {
            steps.append(
                SyncStep(
                    title: "Public IP",
                    state: InitialSyncPolicy.optionalStep(
                        succeededAt: viewModel.publicIPRecord.fetchedAt,
                        failed: viewModel.publicIPRecord.lastAttemptFailed,
                        attemptStart: startDate)))
        }
        return steps
    }
}

private struct SyncStep: Identifiable {
    var id: String { title }
    let title: String
    let state: InitialSyncStepState
}

private struct SyncStepRow: View {
    let step: SyncStep

    var body: some View {
        Label {
            Text(step.title)
                .foregroundStyle(step.state == .pending ? DS.textSecondary : DS.textPrimary)
        } icon: {
            switch step.state {
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.success)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DS.warning)
            case .pending:
                Image(systemName: "circle").foregroundStyle(DS.textTertiary)
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
