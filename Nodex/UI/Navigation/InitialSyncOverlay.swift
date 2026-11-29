import SwiftUI

struct InitialSyncOverlay: View {
    @Environment(AppViewModel.self) private var viewModel
    let startDate: Date
    let onRetry: () -> Void
    let onComplete: () -> Void
    private let minimumVisibleDuration: TimeInterval = 5

    @State private var progress: Double = 0.12
    @State private var status = "Connecting to server"
    @State private var isStalled = false
    @State private var elapsedSeconds: TimeInterval = 0
    @State private var isFinishing = false

    var body: some View {
        ZStack {
            AppBackground()
            VStack(spacing: AppSpacing.xl) {
                AppIconView(
                    size: 88,
                    cornerRadius: AppCornerRadius.card + 2,
                    shadowRadius: 10,
                    shadowOffset: CGSize(width: 0, height: 6)
                )
                .transition(.scale.combined(with: .opacity))

                VStack(spacing: AppSpacing.m) {
                    FancyProgressBar(style: .determinate(progress))
                        .frame(height: 10)
                        .animation(DS.springResponsive, value: progress)

                    Text(displayedStatus)
                        .font(DS.titleFont)
                        .foregroundStyle(DS.textPrimary)
                        .multilineTextAlignment(.center)
                        .contentTransition(.opacity)
                        .animation(DS.microFade, value: displayedStatus)

                    Text(helperMessage)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                        .multilineTextAlignment(.center)
                        .contentTransition(.opacity)
                        .animation(DS.microFade, value: helperMessage)

                    VStack(alignment: .leading, spacing: AppSpacing.s + 2) {
                        ForEach(syncSteps) { step in
                            SyncStepRow(step: step)
                                .transition(.opacity.combined(with: .move(edge: .leading)))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .animation(DS.springSnappy, value: syncSteps.map(\.isDone))
                }
                .glassCard(padding: AppSpacing.l + 2)

                if hasError {
                    Button("Retry") {
                        resetForRetry()
                        onRetry()
                    }
                    .buttonStyle(DSPrimaryButtonStyle())
                    .frame(maxWidth: 220)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .padding(.horizontal, AppSpacing.screenPadding)
            .animation(DS.springSnappy, value: hasError)
        }
        .ignoresSafeArea()
        .onAppear {
            update(for: viewModel.connectionState)
            updateForLastUpdated(viewModel.lastUpdated)
            updateProgressFromSignals()
        }
        .onChange(of: viewModel.connectionState) { _, newValue in
            update(for: newValue)
        }
        .onChange(of: viewModel.lastUpdated) { _, newValue in
            updateForLastUpdated(newValue)
        }
        .onChange(of: viewModel.lastServicesUpdated) { _, _ in
            updateProgressFromSignals()
        }
        .onChange(of: viewModel.pollingService.lastPublicIPUpdated) { _, _ in
            updateProgressFromSignals()
        }
        .onChange(of: viewModel.overview) { _, _ in
            updateProgressFromSignals()
        }
        .onChange(of: viewModel.network) { _, _ in
            updateProgressFromSignals()
        }
        .task(id: startDate) {
            while !Task.isCancelled && !isFinishing {
                try? await Task.sleep(nanoseconds: 350_000_000)
                elapsedSeconds = Date().timeIntervalSince(startDate)
                if elapsedSeconds > 10, viewModel.lastUpdated == nil, !hasError {
                    isStalled = true
                    status = "Still syncing"
                }
                updateProgressFromSignals()
            }
        }
    }

    private func update(for state: ConnectionState) {
        guard !isFinishing else { return }
        switch state {
        case .connecting:
            setProgress(max(progress, 0.15))
            status = "Connecting to server"
        case .connected:
            setProgress(max(progress, 0.45))
            status = "Fetching metrics"
        case .error:
            status = "Connection failed"
        case .disconnected:
            setProgress(max(progress, 0.1))
            status = "Connecting to server"
        }
    }

    private func updateForLastUpdated(_ date: Date?) {
        guard let date, date >= startDate else { return }
        complete()
    }

    private func complete() {
        guard !isFinishing else { return }
        isFinishing = true
        status = "Ready"
        setProgress(1.0)
        Task {
            let elapsed = Date().timeIntervalSince(startDate)
            let remaining = max(0, minimumVisibleDuration - elapsed)
            if remaining > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            }
            try? await Task.sleep(nanoseconds: 450_000_000)
            onComplete()
        }
    }

    private func resetForRetry() {
        status = "Connecting to server"
        setProgress(0.12)
        isFinishing = false
        isStalled = false
    }

    private func setProgress(_ value: Double) {
        withAnimation(DS.springResponsive) {
            progress = min(1, max(0, value))
        }
    }

    /// Retry and the error follow the selected server's current state, not a change of it (D37): a switch
    /// to a server with an identical message still shows Retry.
    private var hasError: Bool { !isFinishing && viewModel.offersConnectionRetry }

    private var displayedStatus: String { hasError ? "Connection failed" : status }

    private var helperMessage: String {
        if hasError, case .error(let message) = viewModel.connectionState {
            return message
        }
        if isStalled {
            return "This is taking longer than usual. Still syncing."
        }
        return "Pulling your first snapshot."
    }

    private func updateProgressFromSignals() {
        guard !hasError else { return }
        let steps = syncSteps
        let completedCount = steps.filter(\.isDone).count
        let total = max(1, steps.count)
        let ratio = Double(completedCount) / Double(total)
        let target = min(0.92, 0.12 + ratio * 0.78)
        setProgress(max(progress, target))

        if let active = steps.first(where: { !$0.isDone }) {
            status = active.status
        } else if !isFinishing {
            status = "Finalizing"
            complete()
        }

        if shouldCompleteAfterMaxWait {
            complete()
        }
    }

    private var syncSteps: [SyncStep] {
        let connected = viewModel.connectionState == .connected
        let hasMetrics = viewModel.overview.uptimeSeconds > 0 || viewModel.overview.memTotalBytes > 0
        let hasDisks = viewModel.overview.rootTotalBytes > 0 || !viewModel.overview.volumes.isEmpty
        let hasNetwork = !viewModel.network.isEmpty
        let servicesReady = viewModel.lastServicesUpdated.map { $0 >= startDate } ?? false
        let publicIPReady = viewModel.pollingService.lastPublicIPUpdated.map { $0 >= startDate } ?? false
        var steps: [SyncStep] = [
            SyncStep(title: "Connecting", status: "Connecting to server", isDone: connected),
            SyncStep(title: "CPU & memory", status: "Pulling CPU & memory", isDone: hasMetrics),
            SyncStep(title: "Disk & mounts", status: "Loading disks & mounts", isDone: hasDisks),
            SyncStep(title: "Network", status: "Loading network interfaces", isDone: hasNetwork),
            SyncStep(title: "Services", status: "Loading services", isDone: servicesReady)
        ]
        if viewModel.hostConfig.publicIPEnabled {
            steps.insert(
                SyncStep(title: "Public IP", status: "Fetching public IP", isDone: publicIPReady),
                at: 4
            )
        }
        return steps
    }

    private var shouldCompleteAfterMaxWait: Bool {
        guard let last = viewModel.lastUpdated, last >= startDate else { return false }
        return elapsedSeconds >= 10
    }
}

private struct SyncStep: Identifiable {
    var id: String { title }
    let title: String
    let status: String
    let isDone: Bool
}

private struct SyncStepRow: View {
    let step: SyncStep

    var body: some View {
        HStack(spacing: AppSpacing.s + 2) {
            Image(systemName: step.isDone ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(step.isDone ? DS.success : DS.textTertiary)
                .font(.system(size: 14, weight: .semibold))
                .symbolEffect(.bounce, value: step.isDone)
                .animation(DS.springBouncy, value: step.isDone)
            Text(step.title)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(step.isDone ? DS.textPrimary : DS.textSecondary)
            Spacer()
        }
        .animation(DS.springSnappy, value: step.isDone)
    }
}
