import Accessibility
import SwiftUI
import NodexCore

// MARK: - Logs View

/// The window and search one log was read with. A log is labelled with these, never with controls changed since.
struct LogReadScope: Equatable {
    let minutes: Int
    let end: Date
    let search: String?
    /// Where the lines begin, when the line limit cut the window.
    var firstShown: Date? = nil

    var window: String {
        let start = firstShown ?? end.addingTimeInterval(-Double(minutes * 60))
        return "\(Self.time(start)) to \(Self.time(end))"
    }

    var summary: String {
        guard let search else { return window }
        return "\(window), matching “\(search)”"
    }

    private static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

struct DockerLogsView: View {
    @Environment(AppViewModel.self) private var viewModel
    let container: DockerContainer
    @State private var logs: String = ""
    /// Why the newest load brought no log.
    @State private var loadFailure: String?
    /// What the newest load asked for, and where Older and Newer lead from it.
    @State private var pager = ContainerLogPager()
    @State private var search = ""
    /// Why the current search was not saved.
    @State private var saveProblem: String?
    @State private var windowMinutes = 180
    @State private var isLoading = true
    @State private var loadGeneration = 0

    var body: some View {
        // Pushed from the container detail: the navigation bar's Back button returns to the same selection.
        Group {
            ScreenScaffold {
                controlsCard
                savedSearchesCard
                if isLoading {
                    Card {
                        CardRow(
                            title: "Fetching logs…",
                            subtitle: summary,
                            leadingIcon: "arrow.triangle.2.circlepath",
                            leadingIconColor: DS.textSecondary,
                            accessory: { ProgressView() }
                        )
                    }
                } else {
                    logsCard
                }
            }
            .navigationTitle("\(container.name) Logs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await loadLogs() }
                    } label: {
                        Label("Refresh container logs", systemImage: "arrow.clockwise")
                    }
                    .disabled(isLoading)
                }
            }
            .task {
                await loadLogs()
            }
            // A stepped window loads once the stepping stops, unless another load has already covered it.
            .task(id: windowMinutes) {
                guard isWindowUnread else { return }
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled, isWindowUnread else { return }
                // Its own task, so a further step never cancels a load that has started.
                Task { await loadLogs() }
            }
        }
    }

    private var isWindowUnread: Bool {
        guard let read = pager.read else { return false }
        return read.minutes != windowMinutes
    }

    private var summary: String? {
        pager.read.map { LogReadScope(minutes: $0.minutes, end: $0.end, search: $0.search, firstShown: pager.start).summary }
    }

    /// Says what the line limit leaves out of the window.
    private var cutNotice: String? {
        guard loadFailure == nil, let cut = pager.cut else { return nil }
        let what = pager.read?.search == nil ? "lines" : "matches"
        let shown = "Only the newest \(ContainerLogPager.lineLimit.formatted()) \(what) of this window are shown."
        switch cut {
        case .continues: return "\(shown) Older continues before them."
        case .skips: return "\(shown) Older cannot reach all of the others: too many have the same time."
        }
    }

    private func loadLogs() async {
        // Only the newest load may assign logs and end loading; a slower earlier one is dropped (issue #26 item 32).
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        let read = pager.begin(minutes: windowMinutes, search: trimmedSearch, at: Date())
        let loaded = await viewModel.fetchDockerLogExplorer(
            containerID: container.id,
            lines: ContainerLogPager.requestedLines,
            sinceMinutes: read.minutes,
            search: read.search,
            windowEnd: read.windowEnd
        )
        guard generation == loadGeneration else { return }
        switch loaded {
        case .success(let text):
            pager.finish(text, at: Date())
            logs = pager.page?.text ?? text
            loadFailure = nil
        case .failure(let message), .unknown(let message), .sudoRefused(_, let message):
            pager.finish(nil, at: Date())
            logs = ""
            loadFailure = message
        }
        isLoading = false
    }

    private var savedSearches: [SavedLogSearch] {
        // Older versions could also save a search under the container's name.
        viewModel.savedLogSearches(kind: .dockerLogs)
            .filter { [container.id, container.shortID, container.name].contains($0.containerID) }
    }

    private var controlsCard: some View {
        Card {
            TextField("Search", text: $search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .dsInputField()
                .submitLabel(.search)
                .onSubmit { Task { await loadLogs() } }

            Stepper("Window \(windowMinutes) minutes", value: $windowMinutes, in: 30...720, step: 30)
                .contentTransition(.numericText())
                .animation(DS.valueChange, value: windowMinutes)

            HStack(spacing: AppSpacing.s) {
                Button("Older") {
                    pager.showOlder()
                    Task { await loadLogs() }
                }
                .disabled(isLoading)

                Button("Latest") {
                    pager.showLatest()
                    Task { await loadLogs() }
                }
                .disabled(isLoading || pager.isLatest)

                Button("Newer") {
                    pager.showNewer(minutes: windowMinutes, now: Date())
                    Task { await loadLogs() }
                }
                .disabled(isLoading || pager.isLatest)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                Task { await loadLogs() }
            } label: {
                LabeledContent {
                    if isLoading {
                        ProgressView()
                    }
                } label: {
                    Label(isLoading ? "Loading…" : "Refresh", systemImage: "arrow.clockwise")
                }
            }
            .disabled(isLoading)
        }
    }

    private var savedSearchesCard: some View {
        Card(
            title: "Saved Searches",
            footer: savedSearches.isEmpty ? "Save a search you use often for this container and run it again in one tap." : nil
        ) {
            ForEach(savedSearches) { savedSearch in
                Button {
                    apply(savedSearch)
                } label: {
                    Label(savedSearch.name, systemImage: "magnifyingglass")
                }
                .swipeActions {
                    Button("Delete", role: .destructive) {
                        viewModel.deleteLogSearch(savedSearch.id)
                    }
                }
                .contextMenu {
                    Button("Delete", role: .destructive) {
                        viewModel.deleteLogSearch(savedSearch.id)
                    }
                }
            }
            Button {
                saveCurrentSearch()
            } label: {
                Label("Save Current Search", systemImage: "plus.circle")
            }
            if let saveProblem {
                Label(saveProblem, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(DS.destructive)
            }
        }
    }

    private var logsCard: some View {
        Card(title: summary, footer: cutNotice) {
            if let loadFailure {
                CardRow(
                    title: "Logs not loaded",
                    subtitle: loadFailure,
                    leadingIcon: "exclamationmark.triangle",
                    leadingIconColor: DS.warning
                )
            } else if logs.isEmpty {
                CardRow(
                    title: "No logs",
                    subtitle: "No matching lines in this window.",
                    leadingIcon: "doc.text",
                    leadingIconColor: DS.textSecondary
                )
            } else {
                Text(logs)
                    .font(DS.codeFont)
                    .foregroundStyle(DS.textSecondary)
                    .textSelection(.enabled)
            }
        }
        // The header names the search as it was typed.
        .textCase(nil)
    }

    private var trimmedSearch: String? {
        let value = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func saveCurrentSearch() {
        do {
            viewModel.saveLogSearch(
                try SavedLogSearchPolicy.makeDocker(
                    name: nil,
                    minutesBack: windowMinutes,
                    containerID: container.id,
                    search: trimmedSearch
                )
            )
            saveProblem = nil
        } catch {
            let problem = switch error {
            case CommandSafetyError.tooLong("Docker log search", let max):
                String(localized: "Not saved: the search is longer than \(max) characters.")
            default:
                String(localized: "Not saved: \(error.localizedDescription)")
            }
            saveProblem = problem
            // The message appears below the button, where VoiceOver would not notice it.
            AccessibilityNotification.Announcement(problem).post()
        }
    }

    private func apply(_ savedSearch: SavedLogSearch) {
        search = savedSearch.search ?? ""
        windowMinutes = savedSearch.minutesBack
        pager.showLatest()
        saveProblem = nil
        Task { await loadLogs() }
    }
}

/// Identifies one activity read so the task restarts on any selection change.
struct ActivityLoadKey: Hashable {
    let containerID: String
    let selection: ActivitySelection
}
