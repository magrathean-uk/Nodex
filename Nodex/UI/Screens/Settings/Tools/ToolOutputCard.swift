import Foundation
import NodexCore
import SwiftUI

// MARK: - Long output (#56)

/// A concise result: when it finished, its size and the first lines. The full text is one tap away on a
/// dedicated selectable screen, so long output never sits among the controls.
struct ToolOutputCard: View {
    let title: String
    let output: String
    let completedAt: Date
    var latestAttemptFailed = false

    var body: some View {
        let summary = ToolOutputSummary(output: output)
        let freshness = ToolResultFreshness.resolve(completedAt: completedAt, latestAttemptFailed: latestAttemptFailed)
        Card(title: title) {
            Text(freshness.label { $0.formatted(date: .omitted, time: .shortened) })
                .font(.subheadline)
                .foregroundStyle(latestAttemptFailed ? DS.warning : DS.textSecondary)
            if summary.isTruncated {
                Text(summary.preview)
                    .font(DS.codeFont)
                    .foregroundStyle(DS.textSecondary)
                NavigationLink {
                    ToolFullOutputView(title: title, output: output)
                } label: {
                    LabeledContent {
                        Text(summary.statusLine)
                    } label: {
                        Label("View full output", systemImage: "text.alignleft")
                    }
                }
            } else {
                Text(output)
                    .font(DS.codeFont)
                    .foregroundStyle(DS.textSecondary)
                    .textSelection(.enabled)
            }
        }
    }
}

/// A run that brought no result: when it was tried and what stopped it, never in the style of output.
struct ToolFailureCard: View {
    let title: String
    let message: String
    let failedAt: Date

    var body: some View {
        Card(title: title) {
            Label(
                "The attempt at \(failedAt.formatted(date: .omitted, time: .shortened)) did not complete.",
                systemImage: "exclamationmark.triangle"
            )
            .font(.subheadline)
            .foregroundStyle(DS.warning)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(DS.destructive)
                .textSelection(.enabled)
        }
    }
}

/// The one place the whole output is shown. Back returns to the controls.
private struct ToolFullOutputView: View {
    let title: String
    let output: String

    var body: some View {
        ScreenScaffold(title: title) {
            Card {
                Text(output)
                    .font(DS.codeFont)
                    .foregroundStyle(DS.textSecondary)
                    .textSelection(.enabled)
            }
        }
    }
}
