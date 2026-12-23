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
    @Environment(AppViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss

    @State private var logs: [String] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var windowMinutes = 120
    @State private var windowEnd: Date?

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
            .hapticRefreshable {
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
            } else if logs.isEmpty {
                EmptyStateCard(
                    icon: "doc.text.magnifyingglass",
                    title: "No recent logs",
                    subtitle: "No journal entries found for this service."
                )
            } else {
                ForEach(logs.indices, id: \.self) { index in
                    JournalLineRow(line: logs[index])
                }
            }
        }
    }

    private var pagingControls: some View {
        HStack(spacing: AppSpacing.s) {
            Button("Older") {
                Task { await loadOlder() }
            }
            .disabled(isLoading)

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
        do {
            logs = try await viewModel.fetchServiceJournal(
                serviceName: service.name,
                lines: 200,
                minutesBack: windowMinutes,
                windowEnd: windowEnd
            )
        } catch {
            logs = []
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private var windowSummary: String {
        let end = effectiveWindowEnd
        let start = end.addingTimeInterval(-Double(windowMinutes * 60))
        return "\(timeLabel(start)) to \(timeLabel(end))"
    }

    private var effectiveWindowEnd: Date {
        windowEnd ?? Date()
    }

    private func timeLabel(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    @MainActor
    private func loadOlder() async {
        windowEnd = effectiveWindowEnd.addingTimeInterval(-Double(windowMinutes * 60))
        await refresh()
    }

    @MainActor
    private func jumpToLatest() async {
        windowEnd = nil
        await refresh()
    }

    @MainActor
    private func loadNewer() async {
        guard let windowEnd else { return }
        let candidate = windowEnd.addingTimeInterval(Double(windowMinutes * 60))
        self.windowEnd = candidate >= Date() ? nil : candidate
        await refresh()
    }
}
