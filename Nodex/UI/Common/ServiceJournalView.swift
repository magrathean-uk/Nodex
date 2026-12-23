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

    /// The page on screen; nil until one was read.
    @State private var page: ServiceJournalPage?
    @State private var readAt = Date()
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var windowMinutes = 120
    /// Where the page ends; nil for the latest entries.
    @State private var windowEnd: Date?
    /// The ends of the newer pages passed on the way here, so that Newer goes back over the same ones.
    @State private var newerWindowEnds: [Date?] = []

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
                return errorMessage == nil ? .succeeded : .failed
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
            if isLoading {
                LabeledContent("Loading logs…") {
                    ProgressView()
                }
            } else if let errorMessage {
                EmptyStateCard(
                    icon: "exclamationmark.triangle.fill",
                    title: "Unable to load logs",
                    subtitle: errorMessage
                )
            } else if (page?.lines ?? []).isEmpty {
                EmptyStateCard(
                    icon: "doc.text.magnifyingglass",
                    title: "No recent logs",
                    subtitle: "No journal entries found for this service."
                )
            } else {
                journalLines(page?.lines ?? [])
            }
        }
    }

    @ViewBuilder
    private func journalLines(_ lines: [String]) -> some View {
        if page?.reachedLimit == true {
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
            .disabled(isLoading || page == nil)

            Button("Latest") {
                Task { await jumpToLatest() }
            }
            .disabled(isLoading || windowEnd == nil)

            Button("Newer") {
                Task { await loadNewer() }
            }
            .disabled(isLoading || windowEnd == nil)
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

    @MainActor
    private func refresh() async {
        isLoading = true
        errorMessage = nil
        page = nil
        do {
            readAt = Date()
            page = try await viewModel.fetchServiceJournal(
                serviceName: service.name,
                expectedServerID: serverID,
                lines: Self.lineLimit,
                minutesBack: windowMinutes,
                windowEnd: windowEnd
            )
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private var windowSummary: String {
        let end = windowEnd ?? readAt
        let windowStart = end.addingTimeInterval(-Double(windowMinutes * 60))
        // A full page begins at its oldest entry, not at the start of the period that was asked for.
        let start = page?.reachedLimit == true ? page?.oldest ?? windowStart : windowStart
        return "\(timeLabel(start)) to \(timeLabel(end))"
    }

    private func timeLabel(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    @MainActor
    private func loadOlder() async {
        guard let page else { return }
        newerWindowEnds.append(windowEnd)
        windowEnd = page.olderWindowEnd(windowEnd: windowEnd, readAt: readAt, windowMinutes: windowMinutes)
        await refresh()
    }

    @MainActor
    private func jumpToLatest() async {
        windowEnd = nil
        newerWindowEnds = []
        await refresh()
    }

    @MainActor
    private func loadNewer() async {
        guard windowEnd != nil else { return }
        windowEnd = newerWindowEnds.isEmpty ? nil : newerWindowEnds.removeLast()
        await refresh()
    }
}
