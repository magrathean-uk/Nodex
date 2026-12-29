import NodexCore
import Observation
import SwiftUI

// MARK: - ServiceJournalRow

struct ServiceJournalRow: View {
    let service: ServiceInfo
    let onSelect: () -> Void

    var body: some View {
        CardRow(
            title: service.name,
            subtitle: service.description.isEmpty ? nil : service.description,
            action: onSelect,
            accessory: {
                DSChip(text: statusLabel, style: statusStyle)
            }
        )
    }

    private var statusLabel: String {
        switch service.state {
        case .running: return "Running"
        case .failed: return "Failed"
        case .stopped: return "Stopped"
        case .other(let state): return state.capitalized
        }
    }

    private var statusStyle: DSChipStyle {
        switch service.state {
        case .running: return .statusSuccess
        case .failed: return .statusDanger
        case .stopped: return .statusNeutral
        case .other: return .statusNeutral
        }
    }
}

// MARK: - JournalLineRow

private struct JournalLineRow: View {
    let line: String

    var body: some View {
        Text(line)
            .font(DS.codeFont)
            .foregroundStyle(DS.textSecondary)
            .textSelection(.enabled)
    }
}

// MARK: - ServiceJournalView

struct ServiceJournalView: View {
    let service: ServiceInfo
    /// The server the journal was opened on. Another one can be selected while the sheet is open.
    let serverID: UUID
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss

    private static let lineLimit = 200

    private static let windowMinutes = 120

    @State private var pager = ServiceJournalPager()

    var body: some View {
        NavigationStack {
            ScreenScaffold {
                header
                journalSection
            }
            .navigationTitle(service.name)
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
            .task(id: service.name) {
                await refresh()
            }
            .outcomeRefreshable {
                await refresh()
            }
        }
    }

    private var header: some View {
        Card(footer: service.description.isEmpty ? nil : service.description) {
            LabeledContent {
                DSChip(text: statusLabel, style: statusStyle)
            } label: {
                Text(windowSummary)
                    .monospacedDigit()
            }
        }
    }

    private var journalSection: some View {
        Card(title: "Journal") {
            pagingControls
            if pager.isLoading {
                LabeledContent("Loading logs…") {
                    ProgressView()
                }
            } else if let errorMessage = pager.errorMessage {
                EmptyStateCard(
                    icon: "exclamationmark.triangle.fill",
                    title: "Unable to load logs",
                    subtitle: errorMessage
                )
            } else if (pager.page?.lines ?? []).isEmpty {
                EmptyStateCard(
                    icon: "doc.text.magnifyingglass",
                    title: "No recent logs",
                    subtitle: "No journal entries found for this service."
                )
            } else {
                journalLines(pager.page?.lines ?? [])
            }
        }
    }

    @ViewBuilder
    private func journalLines(_ lines: [String]) -> some View {
        if pager.page?.reachedLimit == true {
            Text("Only the newest \(Self.lineLimit) entries of this period are shown. Older continues before them.")
                .font(.footnote)
                .foregroundStyle(DS.textSecondary)
        }
        ForEach(lines.indices, id: \.self) { index in
            JournalLineRow(line: lines[index])
        }
    }

    private var pagingControls: some View {
        HStack(spacing: AppSpacing.s) {
            Button("Older") {
                Task { await loadOlder() }
            }
            .disabled(pager.isLoading || pager.page == nil)

            Button("Latest") {
                Task { await jumpToLatest() }
            }
            .disabled(pager.isLoading || pager.isLatest)

            Button("Newer") {
                Task { await loadNewer() }
            }
            .disabled(pager.isLoading || pager.isLatest)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var statusLabel: String {
        switch service.state {
        case .running: return "Running"
        case .failed: return "Failed"
        case .stopped: return "Stopped"
        case .other(let state): return state.capitalized
        }
    }

    private var statusStyle: DSChipStyle {
        switch service.state {
        case .running: return .statusSuccess
        case .failed: return .statusDanger
        case .stopped: return .statusNeutral
        case .other: return .statusNeutral
        }
    }

    /// What came of this read, for the feedback of a pull to refresh; a read that a newer one replaced says nothing.
    @MainActor
    @discardableResult
    private func refresh() async -> RefreshFeedback {
        let read = pager.begin(minutes: Self.windowMinutes, at: Date())
        let result: Result<ServiceJournalPage, any Error>
        do {
            result = .success(
                try await viewModel.fetchServiceJournal(
                    serviceName: service.name,
                    expectedServerID: serverID,
                    lines: Self.lineLimit,
                    minutesBack: read.minutes,
                    windowEnd: read.windowEnd
                ))
        } catch {
            result = .failure(error)
        }
        guard pager.finish(read, with: result) else { return .skipped }
        return pager.errorMessage == nil ? .succeeded : .failed
    }

    private var windowSummary: String {
        guard let period = pager.period else { return "" }
        return "\(timeLabel(period.start)) to \(timeLabel(period.end))"
    }

    private func timeLabel(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    @MainActor
    private func loadOlder() async {
        guard pager.showOlder() else { return }
        await refresh()
    }

    @MainActor
    private func jumpToLatest() async {
        pager.showLatest()
        await refresh()
    }

    @MainActor
    private func loadNewer() async {
        guard !pager.isLatest else { return }
        pager.showNewer()
        await refresh()
    }
}
