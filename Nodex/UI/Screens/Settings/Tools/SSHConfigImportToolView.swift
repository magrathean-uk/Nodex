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
                        statusMessage = summary.message
                        // Spent: parse again to import more.
                        session = SSHConfigImportSession()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(candidates.isEmpty)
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
                    ForEach(Array(candidates.enumerated()), id: \.element.id) { index, host in
                        CardRow(
                            title: host.alias,
                            subtitle: sshConfigSubtitle(host),
                            value: host.proxyJump == nil ? nil : "Jump",
                            leadingIcon: "server.rack",
                            leadingIconColor: DS.textSecondary
                        )
                    }
                }
            }
        }
    }

    private func parse() {
        session.parse(rawConfig)
        statusMessage = candidates.isEmpty ? "No importable Host blocks found." : "Found \(candidates.count) host\(candidates.count == 1 ? "" : "s")."
    }

    private func sshConfigSubtitle(_ host: SSHConfigHostCandidate) -> String {
        var parts = ["\(host.username ?? "user")@\(host.hostname):\(host.port)"]
        if let identity = host.identityFile { parts.append(identity) }
        if let jump = host.proxyJump { parts.append("ProxyJump \(jump)") }
        if !host.localForwards.isEmpty { parts.append("\(host.localForwards.count) forward\(host.localForwards.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }
}
