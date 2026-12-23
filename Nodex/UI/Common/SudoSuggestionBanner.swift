//
//  SudoSuggestionBanner.swift
//  Nodex

import Foundation
import NodexCore
import SwiftUI

/// A compact inline suggestion shown when sudo access is not configured.
/// Uses the warning palette since unconfigured sudo measurably degrades
/// what the app can read (services, journal, full process stats).
/// "Not for this server" ends it for good there; the tools card on Overview still leads to the settings.
struct SudoSuggestionBanner: View {
    let serverID: UUID
    /// The measurements limited without sudo, when the capability check has confirmed them.
    let limitedMeasurements: [String]
    /// A password was saved, but it is not on this device, as after a restore to a new one.
    let isPasswordMissing: Bool
    let onGoToSettings: () -> Void
    @AppStorage(SudoSuggestionPolicy.declinedKey) private var declined = ""

    init(
        serverID: UUID, limitedMeasurements: [String] = [], isPasswordMissing: Bool = false,
        onGoToSettings: @escaping () -> Void
    ) {
        self.serverID = serverID
        self.limitedMeasurements = limitedMeasurements
        self.isPasswordMissing = isPasswordMissing
        self.onGoToSettings = onGoToSettings
    }

    var body: some View {
        Section {
            LabeledContent {
                Button("Server settings", action: onGoToSettings)
                    .buttonStyle(.borderless)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                        Text(isPasswordMissing ? SudoPasswordPolicy.missingPasswordNotice : "Enable sudo for full stats")
                        if !limitedMeasurements.isEmpty {
                            Text("Limited: " + limitedMeasurements.joined(separator: ", "))
                                .font(.subheadline)
                                .foregroundStyle(DS.textSecondary)
                        }
                    }
                } icon: {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(DS.warning)
                }
            }
            Button("Not for this server") {
                declined = SudoSuggestionPolicy.declining(serverID, in: declined)
            }
        }
    }
}
