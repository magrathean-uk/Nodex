import Foundation
import NodexCore
import SwiftUI

struct SupportBundleToolView: View {
    let settings: SettingsState
    /// The server to run on as soon as the screen opens, if it is still the selected one then.
    let autoRunServerID: UUID?
    @State private var didAutoRun = false
    @State private var includeDocker: Bool
    /// Off until the user asks for it: the journal says who signed in and what they ran.
    @State private var includeJournal = false
    @State private var bundleURL: URL?
    @State private var status: ToolStatusMessage?
    @State private var isWorking = false
    @State private var requests = ShareRequestTracker()

    init(
        settings: SettingsState,
        initialIncludeDocker: Bool = true,
        autoRunServerID: UUID? = nil
    ) {
        self.settings = settings
        self.autoRunServerID = autoRunServerID
        _includeDocker = State(initialValue: initialIncludeDocker)
    }

    var body: some View {
        ScreenScaffold(
            title: "Support Bundle",
            subtitle: "Server facts, local diagnostics and recent actions in one folder. It stays on this device until you share it."
        ) {
            contentsCard

            Card {
                CardRow(
                    title: "Include Docker or Podman",
                    subtitle: "Adds container list and one-shot stats when available.",
                    leadingIcon: "shippingbox",
                    leadingIconColor: DS.textSecondary,
                    accessory: {
                        Toggle("", isOn: $includeDocker)
                            .labelsHidden()
                            .accessibilityLabel("Include Docker or Podman")
                    }
                )
                CardRow(
                    title: "Include Server Journal",
                    subtitle: "Adds the newest 800 lines. They can hold login names, client addresses, service output and commands run with sudo.",
                    leadingIcon: "text.alignleft",
                    leadingIconColor: DS.textSecondary,
                    accessory: {
                        Toggle("", isOn: $includeJournal)
                            .labelsHidden()
                            .accessibilityLabel("Include Server Journal")
                    }
                )
                CardRow(
                    title: "Create Bundle",
                    subtitle: "Collects the files over the existing SSH session.",
                    leadingIcon: "arrow.down.doc",
                    leadingIconColor: DS.textSecondary,
                    action: { Task { await createBundle() } },
                    accessory: { if isWorking { ProgressView().controlSize(.small) } }
                )
                if let bundleURL {
                    ShareLink(item: bundleURL) {
                        CardRow(
                            title: "Share Bundle",
                            value: "Bundle",
                            leadingIcon: "square.and.arrow.up",
                            leadingIconColor: DS.textSecondary
                        )
                    }
                }
                if let status {
                    Text(status.text)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(status.isFailure ? DS.destructive : DS.textSecondary)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .task {
            // Used up before it starts: coming back to this screen after a failure must not run it again.
            guard let autoRunServerID, !didAutoRun else { return }
            didAutoRun = true
            guard autoRunServerID == settings.selectedServerID else { return }
            await createBundle()
        }
    }

    private var contentsCard: some View {
        Card(
            title: "What the bundle holds",
            footer: "Nodex masks passwords, tokens and keys that it recognises in the diagnostics, actions and journal. It cannot recognise every secret, and the server archive is not masked. Read the files before you send them."
        ) {
            CardRow(
                title: "Server archive",
                subtitle: "Host name, kernel, uptime, memory, disks and mounts, failed services, and containers if included."
            )
            CardRow(
                title: "Local diagnostics",
                subtitle: "App and iOS version, server name and address, recent command timings and the connection log."
            )
            CardRow(
                title: "Recent actions",
                subtitle: "Commands Nodex ran for you on this server, with their results."
            )
        }
    }

    private func createBundle() async {
        // A new attempt retires any earlier share, and only this attempt may publish a result.
        let token = requests.begin(serverID: settings.selectedServerID)
        let serverName = settings.servers.first { $0.id == token.serverID }?.displayName ?? "the selected server"
        if let bundleURL { ExportFolder.temporary.removeFolder(bundleURL) }
        bundleURL = nil
        status = nil
        isWorking = true
        defer { if requests.isCurrent(token) { isWorking = false } }
        do {
            let url = try await settings.createSupportBundle(
                includeDocker: includeDocker, includeJournal: includeJournal)
            guard requests.isCurrent(token) else {
                ExportFolder.temporary.removeFolder(url)
                return
            }
            bundleURL = url
            status = .success("Bundle ready for \(serverName).")
        } catch {
            guard requests.isCurrent(token) else { return }
            status = .failure("Failed: \(error.localizedDescription)")
        }
    }
}
