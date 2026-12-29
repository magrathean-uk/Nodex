import Foundation
import NodexCore
import SwiftUI

struct SnippetsToolView: View {
    let settings: SettingsState
    @State private var snippets = SnippetStorage.load()
    @State private var title = ""
    @State private var command = ""
    @State private var editingSnippetID: UUID?
    @State private var status: ToolStatusMessage?
    @State private var runs = SnippetRuns()
    @State private var pendingSnippet: PendingSnippetRun?

    var body: some View {
        ScreenScaffold(
            title: "Snippets",
            subtitle: "Reusable commands for the app-owned tmux workspace."
        ) {
            formSection
            listSection
        }
        .confirmationDialog(
            pendingSnippet?.confirmation.title ?? "",
            isPresented: Binding(
                get: { pendingSnippet != nil },
                set: { if !$0 { pendingSnippet = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingSnippet
        ) { pending in
            Button(pending.confirmation.confirmLabel) { confirm(pending) }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(pending.confirmation.message)
        }
        .onChange(of: settings.snippetTargetID) { _, activeID in
            if let open = pendingSnippet, !open.isCurrent(shownServerID: activeID) { pendingSnippet = nil }
        }
    }

    private var formSection: some View {
        Card(title: editingSnippetID == nil ? "New Snippet" : "Edit Snippet") {
            TextField("Title", text: $title)
                .dsInputField()
            TextField("Command", text: $command)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .dsInputField()
            HStack(spacing: AppSpacing.s) {
                Button(editingSnippetID == nil ? "Add" : "Save") { saveSnippet() }
                    .buttonStyle(.borderedProminent)
                    .disabled(title.isEmpty || command.isEmpty)
                if editingSnippetID == nil {
                    Button("Add Defaults") { addDefaults() }
                        .buttonStyle(.bordered)
                } else {
                    Button("Cancel") { endEditing() }
                        .buttonStyle(.bordered)
                }
            }
            if let status {
                Text(status.text)
                    .font(.subheadline)
                    .foregroundStyle(status.isFailure ? DS.destructive : DS.success)
            }
        }
    }

    private var listSection: some View {
        Card(footer: snippets.isEmpty ? "No snippets saved." : "Swipe or touch and hold a snippet to edit or delete it.") {
            ForEach(snippets) { snippet in
                CardRow(
                    title: snippet.title,
                    subtitle: snippet.command,
                    value: snippet.mode == .insertOnly ? "Insert" : "Confirm",
                    leadingIcon: "terminal",
                    leadingIconColor: DS.textSecondary,
                    action: { tap(snippet) },
                    accessory: {
                        if runs.isBusy(rowID: snippet.id) {
                            ProgressView().controlSize(.small)
                        }
                    }
                )
                // No full swipe: a deleted snippet cannot be brought back.
                .swipeActions(allowsFullSwipe: false) { rowActions(snippet) }
                .contextMenu { rowActions(snippet) }
            }
        }
    }

    @ViewBuilder
    private func rowActions(_ snippet: QuickCommandSnippet) -> some View {
        Button("Delete", role: .destructive) { delete(snippet) }
        Button("Edit") { beginEditing(snippet) }
    }

    /// Adds the snippet in the form, or puts it in the place of the one being edited, which keeps its mode.
    private func saveSnippet() {
        let edited = snippets.firstIndex { $0.id == editingSnippetID }
        let snippet = QuickCommandSnippetPolicy.normalized(
            QuickCommandSnippet(
                id: edited.map { snippets[$0].id } ?? UUID(),
                title: title,
                command: command,
                mode: edited.map { snippets[$0].mode } ?? .sendWithConfirmation
            )
        )
        if let error = QuickCommandSnippetPolicy.validate(snippet) {
            status = .failure(error)
            return
        }
        if let edited {
            snippets[edited] = snippet
        } else {
            snippets.append(snippet)
        }
        SnippetStorage.save(snippets)
        endEditing()
        status = .success(edited == nil ? "Snippet added." : "Snippet saved.")
    }

    private func beginEditing(_ snippet: QuickCommandSnippet) {
        editingSnippetID = snippet.id
        title = snippet.title
        command = snippet.command
        status = nil
    }

    private func endEditing() {
        editingSnippetID = nil
        title = ""
        command = ""
    }

    private func delete(_ snippet: QuickCommandSnippet) {
        snippets.removeAll { $0.id == snippet.id }
        SnippetStorage.save(snippets)
        if editingSnippetID == snippet.id { endEditing() }
        status = .success("Deleted \(snippet.title).")
    }

    private func addDefaults() {
        let all = QuickCommandSnippetPolicy.addingMissingDefaults(to: snippets)
        let added = all.count - snippets.count
        guard added > 0 else {
            status = .success("The default snippets are already in the list.")
            return
        }
        snippets = all
        SnippetStorage.save(snippets)
        status = .success("Added \(added) default snippet\(added == 1 ? "" : "s").")
    }

    /// A row tap: an insert-only snippet is typed at once; any other waits for the dialog's confirm button.
    private func tap(_ snippet: QuickCommandSnippet) {
        switch snippet.mode {
        case .insertOnly:
            // Taken at the tap: the task can start after a switch.
            let serverID = settings.snippetTargetID
            let serverName = settings.snippetTargetName
            Task {
                await run(snippet, on: serverName) { await settings.runSnippet(snippet, tappedOn: serverID) }
            }
        case .sendWithConfirmation:
            pendingSnippet = PendingSnippetRun(
                snippet: snippet, serverID: settings.snippetTargetID, serverName: settings.snippetTargetName)
        }
    }

    private func confirm(_ pending: PendingSnippetRun) {
        Task {
            await run(pending.snippet, on: pending.serverName) {
                await settings.runSnippet(pending.snippet, confirmedFor: pending.serverID)
            }
        }
    }

    private func run(
        _ snippet: QuickCommandSnippet, on serverName: String, _ send: () async -> QuickActionResult
    ) async {
        let run = runs.begin(snippet, serverName: serverName)
        switch await send() {
        case .success(let message):
            status = runs.end(run, with: .success(message))
        case .failure(let message), .unknown(let message), .sudoRefused(_, let message):
            status = runs.end(run, with: .failure(message))
        }
    }
}

private enum SnippetStorage {
    private static let key = "com.nodex.snippets"

    /// Nothing stored yet means the default snippets; an empty list is one the user emptied.
    static func load() -> [QuickCommandSnippet] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([QuickCommandSnippet].self, from: data)
        else { return QuickCommandSnippetPolicy.defaultSnippets() }
        return decoded
    }

    static func save(_ snippets: [QuickCommandSnippet]) {
        if let data = try? JSONEncoder().encode(snippets) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
