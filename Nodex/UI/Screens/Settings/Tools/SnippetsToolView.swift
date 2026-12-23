import Foundation
import NodexCore
import SwiftUI

struct SnippetsToolView: View {
    let settings: SettingsState
    @State private var snippets = SnippetStorage.load()
    @State private var title = ""
    @State private var command = ""
    @State private var statusMessage: String?
    @State private var runningSnippetID: UUID?
    @State private var pendingSnippet: PendingSnippetRun?

    var body: some View {
        ScreenScaffold(
            title: "Snippets",
            subtitle: "Reusable commands for the app-owned tmux workspace."
        ) {
            Card(title: "New Snippet") {
                TextField("Title", text: $title)
                    .dsInputField()
                TextField("Command", text: $command)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .dsInputField()
                HStack(spacing: AppSpacing.s) {
                    Button("Add") { addSnippet() }
                        .buttonStyle(.borderedProminent)
                        .disabled(title.isEmpty || command.isEmpty)
                    Button("Defaults") { resetDefaults() }
                        .buttonStyle(.bordered)
                }
                if let statusMessage {
                    Text(statusMessage)
                        .font(.subheadline)
                        .foregroundStyle(statusMessage.lowercased().contains("fail") ? DS.destructive : DS.success)
                }
            }

            Card {
                ForEach(Array(snippets.enumerated()), id: \.element.id) { index, snippet in
                    CardRow(
                        title: snippet.title,
                        subtitle: snippet.command,
                        value: snippet.mode == .insertOnly ? "Insert" : "Confirm",
                        leadingIcon: "terminal",
                        leadingIconColor: DS.textSecondary,
                        action: { tap(snippet) },
                        accessory: {
                            if SnippetProgressPolicy.isBusy(rowID: snippet.id, runningID: runningSnippetID) {
                                ProgressView().controlSize(.small)
                            }
                        }
                    )
                }
            }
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

    private func addSnippet() {
        let snippet = QuickCommandSnippet(
            title: title,
            command: command,
            mode: .sendWithConfirmation
        )
        if let error = QuickCommandSnippetPolicy.validate(snippet) {
            statusMessage = error
            return
        }
        snippets.append(QuickCommandSnippetPolicy.normalized(snippet))
        SnippetStorage.save(snippets)
        title = ""
        command = ""
        statusMessage = "Snippet added."
    }

    private func resetDefaults() {
        snippets = SnippetStorage.defaultSnippets()
        SnippetStorage.save(snippets)
        statusMessage = "Defaults restored."
    }

    /// A row tap: an insert-only snippet is typed at once; any other waits for the dialog's confirm button.
    private func tap(_ snippet: QuickCommandSnippet) {
        switch snippet.mode {
        case .insertOnly:
            Task { await run(snippet.id) { await settings.runSnippet(snippet) } }
        case .sendWithConfirmation:
            pendingSnippet = PendingSnippetRun(
                snippet: snippet, serverID: settings.snippetTargetID, serverName: settings.snippetTargetName)
        }
    }

    private func confirm(_ pending: PendingSnippetRun) {
        Task { await run(pending.snippet.id) { await settings.runSnippet(pending.snippet, confirmedFor: pending.serverID) } }
    }

    private func run(_ snippetID: UUID, _ send: () async -> QuickActionResult) async {
        runningSnippetID = snippetID
        defer { runningSnippetID = nil }
        switch await send() {
        case .success(let message):
            statusMessage = message.isEmpty ? "Sent." : message
        case .failure(let message):
            statusMessage = "Failed: \(message)"
        }
    }
}

private enum SnippetStorage {
    private static let key = "com.nodex.snippets"

    static func defaultSnippets() -> [QuickCommandSnippet] {
        [
            QuickCommandSnippet(title: "Uptime", command: "uptime", mode: .insertOnly),
            QuickCommandSnippet(title: "Disk", command: "df -hPT", mode: .insertOnly),
            QuickCommandSnippet(title: "Failed services", command: "systemctl --failed --type=service", mode: .insertOnly)
        ]
    }

    static func load() -> [QuickCommandSnippet] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([QuickCommandSnippet].self, from: data),
              !decoded.isEmpty
        else { return defaultSnippets() }
        return decoded
    }

    static func save(_ snippets: [QuickCommandSnippet]) {
        if let data = try? JSONEncoder().encode(snippets) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
