import Foundation
import NodexCore
import SwiftUI

struct SupportBundleToolView: View {
    let settings: SettingsState
    let initialAutoRun: Bool
    @State private var includeDocker: Bool
    @State private var bundleURL: URL?
    @State private var statusMessage: String?
    @State private var isWorking = false
    @State private var requests = ShareRequestTracker()

    init(
        settings: SettingsState,
        initialIncludeDocker: Bool = true,
        initialAutoRun: Bool = false
    ) {
        self.settings = settings
        self.initialAutoRun = initialAutoRun
        _includeDocker = State(initialValue: initialIncludeDocker)
    }

    var body: some View {
        ScreenScaffold(
            title: "Support Bundle",
            subtitle: "Bounded remote archive plus local diagnostics and action evidence."
        ) {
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
                    title: "Create Bundle",
                    subtitle: "Downloads a compressed archive over the existing SSH session.",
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
                if let statusMessage {
                    Text(statusMessage)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(statusMessage.lowercased().contains("fail") ? DS.destructive : DS.textSecondary)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .task {
            guard initialAutoRun, bundleURL == nil, !isWorking else { return }
            await createBundle()
        }
    }

    private func createBundle() async {
        // A new attempt retires any earlier share, and only this attempt may publish a result.
        let token = requests.begin(serverID: settings.selectedServerID)
        let serverName = settings.servers.first { $0.id == token.serverID }?.displayName ?? "the selected server"
        bundleURL = nil
        statusMessage = nil
        isWorking = true
        defer { if requests.isCurrent(token) { isWorking = false } }
        do {
            let url = try await settings.createSupportBundle(includeDocker: includeDocker)
            guard requests.isCurrent(token) else { return }
            bundleURL = url
            statusMessage = "Bundle ready for \(serverName)."
        } catch {
            guard requests.isCurrent(token) else { return }
            statusMessage = "Failed: \(error.localizedDescription)"
        }
    }
}
