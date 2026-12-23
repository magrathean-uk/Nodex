import Foundation
import NodexCore
import SwiftUI

struct SSHConfigImportToolView: View {
    let settings: SettingsState
    @State private var rawConfig = ""
    @State private var session = SSHConfigImportSession()
    @State private var statusMessage: String?

    /// The preview for the text as it is now; empty once the text was edited after parsing.
    private var candidates: [SSHConfigHostCandidate] { session.currentCandidates(for: rawConfig) }

    private var importableCount: Int { candidates.filter { $0.issue == nil }.count }

    var body: some View {
        ScreenScaffold(
            title: "SSH Config Import",
            subtitle: "Paste host blocks from ssh_config."
        ) {
            Card {
                TextEditor(text: $rawConfig)
                    .font(DS.codeFont)
                    .frame(minHeight: 180)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                HStack {
                    Button("Parse") {
                        parse()
                    }
                    .buttonStyle(.bordered)

                    Button("Import") {
                        let summary = settings.importSSHConfigHosts(candidates)
                        statusMessage = [summary.message, session.notice].compactMap { $0 }.joined(separator: " ")
                        // Spent: parse again to import more.
                        session = SSHConfigImportSession()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(importableCount == 0)
                }

                if session.isStale(for: rawConfig) {
                    Text("The text changed after it was parsed. Parse again to refresh the preview.")
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.warning)
                } else if let statusMessage {
                    Text(statusMessage)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                }
            }

            if !candidates.isEmpty {
                Card {
                    ForEach(candidates) { host in
                        CardRow(
                            title: host.alias,
                            subtitle: host.previewText,
                            leadingIcon: host.issue == nil ? "server.rack" : "exclamationmark.triangle",
                            leadingIconColor: host.issue == nil ? DS.textSecondary : DS.warning
                        )
                    }
                }
            }
        }
    }

    private func parse() {
        session.parse(rawConfig)
        let count = candidates.count
        let found =
            count == 0
            ? "No importable Host blocks found."
            : "Found \(count) host\(count == 1 ? "" : "s"), \(importableCount) can be added."
        statusMessage = [found, session.notice].compactMap { $0 }.joined(separator: " ")
    }
}
