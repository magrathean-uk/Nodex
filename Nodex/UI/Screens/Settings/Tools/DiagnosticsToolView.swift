import Accessibility
import Foundation
import NodexCore
import SwiftUI

struct DiagnosticsToolView: View {
    let settings: SettingsState
    @State private var report = ""
    @State private var reportAt: Date?
    /// Nil until a report is there.
    @State private var share: ReportShare?
    @State private var isWorking = false
    @State private var requests = ShareRequestTracker()

    var body: some View {
        ScreenScaffold(
            title: "Diagnostics",
            subtitle: "The report stays on this device unless you share it. The app itself sends anonymous usage events and crash reports, never server data."
        ) {
            Card {
                CardRow(
                    title: "Generate Report",
                    subtitle: "Includes app and iOS version, SSH diagnostics, command latency, current state, and redacted logs.",
                    leadingIcon: "doc.text.magnifyingglass",
                    leadingIconColor: DS.textSecondary,
                    action: { Task { await generate() } },
                    accessory: {
                        if isWorking { ProgressView().controlSize(.small) }
                    }
                )
                if let url = share?.url {
                    ShareLink(item: url) {
                        CardRow(
                            title: "Share Diagnostics",
                            value: "TXT",
                            leadingIcon: "square.and.arrow.up",
                            leadingIconColor: DS.textSecondary
                        )
                    }
                }
                if let problem = share?.problem {
                    Text(problem)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.destructive)
                }
            }

            if !report.isEmpty, let reportAt {
                ToolOutputCard(title: "Report", output: report, completedAt: reportAt)
            }
        }
        .onChange(of: settings.selectedServerID) { _, serverID in
            // A report, shown or still on its way, describes the server it was generated for.
            _ = requests.begin(serverID: serverID)
            clearReport()
            isWorking = false
        }
    }

    private func clearReport() {
        report = ""
        reportAt = nil
        share = nil
    }

    private func generate() async {
        let token = requests.begin(serverID: settings.selectedServerID)
        isWorking = true
        // The previous report goes first, so it cannot stand in for this run.
        clearReport()
        let output = await settings.localDiagnosticsReport()
        // Another server was selected meanwhile: this report is not about the one on screen.
        guard requests.isCurrent(token), token.serverID == settings.selectedServerID else { return }
        isWorking = false
        report = output
        reportAt = Date()
        let share = ReportShare(serverID: token.serverID) { id in
            try ExportFolder.temporary.write(
                Data(output.utf8), named: "nodex-diagnostics.txt", serverID: id)
        }
        self.share = share
        if let problem = share.problem {
            // The message appears below the button, where VoiceOver would not notice it.
            AccessibilityNotification.Announcement(problem).post()
        }
    }
}
